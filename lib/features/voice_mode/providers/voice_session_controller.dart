import 'dart:async';
import 'dart:collection';

import '../data/sentence_chunker.dart';
import '../data/voice_audio_source.dart';
import '../data/voice_chat_gateway.dart';
import '../data/voice_engine.dart';
import '../data/voice_speech_output.dart';

/// The phase of a hands-free voice session.
enum VoiceSessionPhase {
  /// No session; audio and engine are torn down.
  off,

  /// Listening for the wake phrase.
  armed,

  /// The wake phrase was heard; listening for a command.
  capturing,

  /// The command is with the chat and the reply has not started.
  thinking,

  /// The reply is being spoken.
  speaking,

  /// Something failed; [VoiceSessionSnapshot.error] explains what.
  error,
}

/// One immutable view of the voice session for the UI.
class VoiceSessionSnapshot {
  const VoiceSessionSnapshot({
    required this.phase,
    this.transcript = '',
    this.reply = '',
    this.error,
    this.isMuted = false,
  });

  final VoiceSessionPhase phase;
  final String transcript;
  final String reply;
  final String? error;
  final bool isMuted;
}

/// Drives the hands-free conversation loop.
///
/// [start] arms the engine and audio source. A wake phrase moves the session to
/// [VoiceSessionPhase.capturing], an engine [TranscriptFinal] sends exactly one
/// chat turn, and the streamed reply is spoken sentence by sentence before the
/// session re-arms. Mistakes move to [VoiceSessionPhase.error]; [interrupt]
/// returns to listening without rebuilding the session.
///
/// The controller owns neither the audio source nor the engine: the caller owns
/// their disposal. It does cancel the chat turn and speech output whenever a
/// turn ends or is interrupted.
class VoiceSessionController {
  VoiceSessionController({
    required this.audio,
    required this.engine,
    required this.chat,
    required this.speech,
    this.wakeTimeout = const Duration(seconds: 8),
  });

  static const _wakeRetryMessage = "I didn't catch that. Please try again.";

  final VoiceAudioSource audio;
  final VoiceEngine engine;
  final VoiceChatGateway chat;
  final VoiceSpeechOutput speech;
  final Duration wakeTimeout;

  final _snapshots = StreamController<VoiceSessionSnapshot>.broadcast(
    sync: true,
  );
  final _chunker = SentenceChunker();

  StreamSubscription<VoiceAudioFrame>? _audioSubscription;
  StreamSubscription<VoiceEngineEvent>? _engineSubscription;
  StreamSubscription<String>? _chatSubscription;

  VoiceSessionPhase _phase = VoiceSessionPhase.off;
  String _transcript = '';
  String _reply = '';
  String? _error;
  bool _isMuted = false;
  bool _started = false;
  bool _engineReady = false;
  bool _turnInFlight = false;
  bool _chatDone = false;
  Timer? _wakeTimer;

  /// Bumped on every turn, interrupt, stop and failure. Async callbacks from an
  /// older generation are ignored so late chat deltas never speak or send.
  var _turnGeneration = 0;

  /// Sentences waiting to be spoken for the current turn.
  Queue<String> _speechQueue = Queue<String>();

  /// The generation whose speech queue is currently draining, if any. A new
  /// turn starts a second drain immediately instead of waiting for a stale
  /// `speakAndWait` to return after an interrupt.
  int? _drainingTurn;

  /// Stream of state changes. Broadcast and synchronous; subscribe before
  /// [start] to observe every phase.
  Stream<VoiceSessionSnapshot> get snapshots => _snapshots.stream;

  /// The most recent state, for consumers that only need the current view.
  VoiceSessionSnapshot get snapshot => VoiceSessionSnapshot(
    phase: _phase,
    transcript: _transcript,
    reply: _reply,
    error: _error,
    isMuted: _isMuted,
  );

  /// Starts the engine and audio source and begins listening for the wake word.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _speechQueue = Queue<String>();
    _chunker.reset();

    _audioSubscription = audio.frames.listen(_onAudioFrame);
    _engineSubscription = engine.events.listen(_onEngineEvent);

    try {
      await engine.start();
    } catch (error) {
      if (_started) await _fail('$error');
      return;
    }
    if (!_started || _phase == VoiceSessionPhase.error) return;

    _engineReady = true;
    // Arm before audio starts so a source that emits immediately is accepted.
    _setPhase(VoiceSessionPhase.armed, clearError: true);
    try {
      await audio.start();
    } catch (error) {
      if (_started) await _fail('$error');
    }
  }

  /// Ends the session and returns to [VoiceSessionPhase.off].
  ///
  /// The injected audio source and engine stay alive; the caller disposes them.
  Future<void> stop() async {
    _started = false;
    _engineReady = false;
    _phase = VoiceSessionPhase.off;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _cancelWakeTimer();
    _chunker.reset();
    _speechQueue = Queue<String>();

    await _audioSubscription?.cancel();
    _audioSubscription = null;
    await _engineSubscription?.cancel();
    _engineSubscription = null;
    await _cancelChat();
    await _stopSpeech();
    engine.reset();
    try {
      await audio.stop();
    } catch (_) {
      // The source may already be gone; teardown still reaches off.
    }
    _setPhase(
      VoiceSessionPhase.off,
      clearError: true,
      transcript: '',
      reply: '',
    );
  }

  /// Abandons the current turn, if any, and returns to listening.
  ///
  /// Used for the user's cancel gesture and to clear a wake timeout error.
  Future<void> interrupt() async {
    if (_phase == VoiceSessionPhase.off) return;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _cancelWakeTimer();
    _chunker.reset();
    _speechQueue = Queue<String>();
    await _cancelChat();
    await _stopSpeech();
    engine.reset();
    // A wake timeout always leaves a loaded engine behind; a start failure
    // does not, so retrying with the same engine would only time out again.
    if (!_engineReady) return;
    _setPhase(
      VoiceSessionPhase.armed,
      clearError: true,
      transcript: '',
      reply: '',
    );
  }

  /// Drops captured frames without leaving listening.
  ///
  /// Muting while a turn is in flight does not stop that turn; it only silences
  /// the microphone for the next one.
  void setMuted(bool muted) {
    if (_isMuted == muted) return;
    _isMuted = muted;
    _emit();
  }

  void _onAudioFrame(VoiceAudioFrame frame) {
    if (_isMuted) return;
    // Half duplex: the engine only hears the user while it is listening.
    if (_phase != VoiceSessionPhase.armed &&
        _phase != VoiceSessionPhase.capturing) {
      return;
    }
    engine.accept(frame.samples);
  }

  void _onEngineEvent(VoiceEngineEvent event) {
    switch (event) {
      case WakeDetected():
        _onWakeDetected();
      case TranscriptPartial(:final text):
        _onTranscriptPartial(text);
      case TranscriptFinal(:final text):
        _onTranscriptFinal(text);
      case SpeechStarted():
        break;
      case SpeechEnded():
        // A VAD segment ending is not a turn boundary; the final transcript is.
        break;
      case VoiceEngineError(:final message):
        unawaited(_fail(message));
    }
  }

  void _onWakeDetected() {
    if (_phase != VoiceSessionPhase.armed) return;
    _transcript = '';
    _reply = '';
    _chunker.reset();
    _speechQueue = Queue<String>();
    _cancelWakeTimer();
    _wakeTimer = Timer(wakeTimeout, () {
      _wakeTimer = null;
      unawaited(_fail(_wakeRetryMessage));
    });
    _setPhase(VoiceSessionPhase.capturing);
  }

  void _onTranscriptPartial(String text) {
    if (_phase != VoiceSessionPhase.capturing) return;
    _transcript = text;
    _emit();
  }

  void _onTranscriptFinal(String text) {
    if (_phase != VoiceSessionPhase.capturing) return;
    _cancelWakeTimer();
    // The engine already stripped the wake phrase; trimming is all that is left.
    final transcript = text.trim();
    _transcript = transcript;

    if (transcript.isEmpty) {
      engine.reset();
      _setPhase(VoiceSessionPhase.armed);
      return;
    }
    if (_turnInFlight) return;

    _turnInFlight = true;
    _reply = '';
    _chatDone = false;
    _chunker.reset();
    _speechQueue = Queue<String>();
    _setPhase(VoiceSessionPhase.thinking);
    unawaited(_startTurn(transcript));
  }

  Future<void> _startTurn(String text) async {
    final turn = ++_turnGeneration;
    try {
      final stream = chat.send(text);
      _chatSubscription = stream.listen(
        (delta) => _onChatDelta(turn, delta),
        onError: (Object error, StackTrace stackTrace) {
          unawaited(_failTurn(turn, error));
        },
        onDone: () => _onChatDone(turn),
        cancelOnError: true,
      );
    } catch (error) {
      await _failTurn(turn, error);
    }
  }

  void _onChatDelta(int turn, String delta) {
    if (turn != _turnGeneration || delta.isEmpty) return;
    _reply += delta;
    _emit();

    final sentences = _chunker.add(delta);
    if (sentences.isEmpty) return;
    _speechQueue.addAll(sentences);
    unawaited(_drainSpeech(turn));
  }

  void _onChatDone(int turn) {
    if (turn != _turnGeneration) return;
    _chatDone = true;
    _speechQueue.addAll(_chunker.flush());
    unawaited(_drainSpeech(turn));
  }

  Future<void> _drainSpeech(int turn) async {
    if (_drainingTurn == turn) return;
    final queue = _speechQueue;
    _drainingTurn = turn;
    try {
      while (queue.isNotEmpty) {
        if (turn != _turnGeneration) return;
        final sentence = queue.removeFirst();
        if (sentence.isEmpty) continue;
        _setPhase(VoiceSessionPhase.speaking);
        await speech.speakAndWait(sentence);
        if (turn != _turnGeneration) return;
      }
    } catch (error) {
      if (turn == _turnGeneration) await _failTurn(turn, error);
      return;
    } finally {
      if (_drainingTurn == turn) _drainingTurn = null;
    }

    if (turn == _turnGeneration && _chatDone) {
      _finishTurn();
    }
  }

  void _finishTurn() {
    _turnInFlight = false;
    _chatSubscription = null;
    _chatDone = false;
    _chunker.reset();
    engine.reset();
    _setPhase(VoiceSessionPhase.armed);
  }

  Future<void> _failTurn(int turn, Object error) async {
    if (turn != _turnGeneration) return;
    await _fail('$error');
  }

  Future<void> _fail(String message) async {
    if (!_started) return;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _cancelWakeTimer();
    _chunker.reset();
    _speechQueue = Queue<String>();
    await _cancelChat();
    await _stopSpeech();
    engine.reset();
    _setPhase(VoiceSessionPhase.error, error: message);
  }

  Future<void> _cancelChat() async {
    final subscription = _chatSubscription;
    _chatSubscription = null;
    await subscription?.cancel();
    try {
      await chat.cancel();
    } catch (_) {
      // Cancelling is best-effort; the session still resets.
    }
  }

  Future<void> _stopSpeech() async {
    try {
      await speech.stop();
    } catch (_) {
      // Stopping output is best-effort; the session still resets.
    }
  }

  void _cancelWakeTimer() {
    _wakeTimer?.cancel();
    _wakeTimer = null;
  }

  void _setPhase(
    VoiceSessionPhase phase, {
    String? error,
    bool clearError = false,
    String? transcript,
    String? reply,
  }) {
    _phase = phase;
    if (clearError) _error = null;
    if (error != null) _error = error;
    if (transcript != null) _transcript = transcript;
    if (reply != null) _reply = reply;
    _emit();
  }

  void _emit() {
    if (_snapshots.isClosed) return;
    _snapshots.add(
      VoiceSessionSnapshot(
        phase: _phase,
        transcript: _transcript,
        reply: _reply,
        error: _error,
        isMuted: _isMuted,
      ),
    );
  }
}
