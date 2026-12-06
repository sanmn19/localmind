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
///
/// A failed [start] is terminal for this controller: the session stays in
/// [VoiceSessionPhase.error], releases its frame/event subscriptions and refuses
/// further [start] calls. The provider must [dispose] it and build a fresh
/// controller with a new engine. Engine, audio and chat failures stop audio and
/// also require recreation; a speech failure does not: it closes the turn,
/// keeps the reply on screen and re-arms the session. A wake timeout is also
/// recoverable with [interrupt], because the microphone keeps running and the
/// same source can be re-armed. A terminal error arriving during a wake-timeout
/// error upgrades it: audio stops, the message is replaced, and both [interrupt]
/// and [start] refuse until the controller is disposed and rebuilt. [dispose] is
/// final: it stops the session and closes [snapshots].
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
  bool _disposed = false;
  bool _terminal = false;
  bool _restartableError = false;
  bool _engineReady = false;
  bool _audioReady = false;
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

  /// Serialises failure teardown so a terminal error that arrives during a
  /// restartable wake-timeout failure still runs the stronger teardown last.
  Future<void> _failChain = Future<void>.value();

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

  /// Whether the current error is a wake timeout that [interrupt] can clear.
  ///
  /// Engine, audio and chat failures are terminal and need a new controller;
  /// calling [interrupt] on those is a no-op. Speech failures are not terminal:
  /// they close the turn, keep the reply and re-arm on their own.
  bool get isRestartableError => _restartableError && !_terminal;

  /// Starts the engine and audio source and begins listening for the wake word.
  ///
  /// A failed start is terminal: the controller stays in
  /// [VoiceSessionPhase.error] and later calls throw. [dispose] it and create a
  /// new controller with a fresh engine instead.
  Future<void> start() async {
    if (_disposed) {
      throw StateError('VoiceSessionController has been disposed');
    }
    if (_terminal) {
      throw StateError(
        'VoiceSessionController is terminal after a failure; dispose it and '
        'create a new controller',
      );
    }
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
      await _abortStart(failed: _started);
      return;
    }
    if (!_started) {
      await _abortStart(failed: false);
      return;
    }
    if (_phase == VoiceSessionPhase.error) {
      await _abortStart(failed: true);
      await _failChain;
      return;
    }

    _engineReady = true;
    // Arm before audio starts so a source that emits immediately is accepted.
    _setPhase(VoiceSessionPhase.armed, clearError: true);
    try {
      await audio.start();
      if (!_started) {
        await _stopAudio();
        return;
      }
      if (_terminal || _phase == VoiceSessionPhase.error) {
        await _stopAudio();
        await _abortStart(failed: true);
        return;
      }
      _audioReady = true;
    } catch (error) {
      if (_started) await _fail('$error');
      await _abortStart(failed: _started);
    }
  }

  /// Ends the session and returns to [VoiceSessionPhase.off].
  ///
  /// The injected audio source and engine stay alive; the caller disposes them.
  /// After a successful start and stop the controller can be started again.
  Future<void> stop() async {
    if (_disposed) return;
    await _stopSession();
  }

  /// Stops the session and closes [snapshots].
  ///
  /// Final: the controller cannot be started again. The injected audio source
  /// and engine are stopped but not disposed; the provider owns their lifetime.
  Future<void> dispose() async {
    if (_disposed) return;
    // Mark first so a concurrent start cannot resubscribe after teardown.
    _disposed = true;
    await _stopSession();
    await _snapshots.close();
  }

  /// Abandons the current turn, if any, and returns to listening.
  ///
  /// Used for the user's cancel gesture and to clear a wake timeout error. Only
  /// a wake timeout is recoverable: it leaves the microphone running, so the
  /// existing source is re-armed without a restart. Other failures stop audio
  /// and stay in [VoiceSessionPhase.error] until the provider recreates the
  /// controller, so a stop-only source is never started again.
  Future<void> interrupt() async {
    if (_disposed || _terminal || _phase == VoiceSessionPhase.off) return;
    if (_phase == VoiceSessionPhase.error && !_restartableError) return;
    if (!_engineReady || !_audioReady) return;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _cancelWakeTimer();
    _chunker.reset();
    _speechQueue = Queue<String>();
    await _cancelChat();
    await _stopSpeech();
    engine.reset();
    _restartableError = false;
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
    if (_disposed) return;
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
        _onSpeechStarted();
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
    _armWakeTimer();
    _setPhase(VoiceSessionPhase.capturing);
  }

  void _onSpeechStarted() {
    // The engine reports the wake phrase itself as started speech. Re-arm
    // rather than cancel so a wake followed by silence still expires, while
    // continuing partials keep resetting the clock below.
    if (_phase != VoiceSessionPhase.capturing) return;
    _armWakeTimer();
  }

  void _onTranscriptPartial(String text) {
    if (_phase != VoiceSessionPhase.capturing) return;
    _transcript = text;
    if (text.trim().isNotEmpty) _armWakeTimer();
    _emit();
  }

  void _onTranscriptFinal(String text) {
    if (_phase != VoiceSessionPhase.capturing) return;
    // The engine already stripped the wake phrase; trimming is all that is left.
    final transcript = text.trim();
    _transcript = transcript;

    if (transcript.isEmpty) {
      // No turn: the no-speech timer keeps running so a wake-only segment
      // finalised without a command still expires instead of hanging.
      engine.reset();
      _setPhase(VoiceSessionPhase.armed);
      return;
    }
    _cancelWakeTimer();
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
      if (turn == _turnGeneration) await _recoverSpeechFailure(turn);
      return;
    } finally {
      if (_drainingTurn == turn) _drainingTurn = null;
    }

    if (turn == _turnGeneration && _chatDone) {
      _finishTurn();
    }
  }

  /// A speech failure is not fatal: keep the reply, drop the current turn and
  /// re-arm so the user can ask again without rebuilding the session.
  ///
  /// The controller has no UI to report this as an error, and the microphone is
  /// still healthy. Keeping the turn alive would leave a stale queue draining
  /// behind a stuck speaker, so the turn is closed instead.
  Future<void> _recoverSpeechFailure(int turn) async {
    if (turn != _turnGeneration) return;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _cancelWakeTimer();
    _chunker.reset();
    _speechQueue = Queue<String>();
    try {
      await _cancelChat();
      await _stopSpeech();
      engine.reset();
    } catch (_) {
      // Recovery is best-effort; re-arming still beats a terminal session.
    }
    if (_disposed || _terminal || _phase == VoiceSessionPhase.off) return;
    _setPhase(VoiceSessionPhase.armed, clearError: true);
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

  Future<void> _fail(String message, {bool terminal = true}) {
    if (_disposed || _terminal) return Future<void>.value();
    if (!terminal && _phase == VoiceSessionPhase.error) {
      // A restartable wake timeout already owns the error state.
      return Future<void>.value();
    }
    if (terminal) {
      // Terminal immediately: the next start/interrupt must see it even while
      // the teardown below is still queueing behind an in-flight failure.
      _terminal = true;
      _restartableError = false;
    } else {
      _restartableError = true;
    }
    _phase = VoiceSessionPhase.error;
    final failure = _failChain.then(
      (_) => _runFail(message, terminal: terminal),
    );
    _failChain = failure.catchError((Object _) {});
    return failure;
  }

  Future<void> _runFail(String message, {required bool terminal}) async {
    if (_disposed) return;
    if (!terminal && _terminal) return; // A terminal error superseded this one.
    _phase = VoiceSessionPhase.error;
    _turnGeneration++;
    _turnInFlight = false;
    _chatDone = false;
    _cancelWakeTimer();
    _chunker.reset();
    _speechQueue = Queue<String>();
    try {
      await _cancelChat();
      await _stopSpeech();
      engine.reset();
      if (terminal) {
        // Engine/audio/chat/speech failures are terminal: stop the microphone
        // so the source is not left hot and the session cannot be re-armed.
        await _stopAudio();
        _audioReady = false;
        _engineReady = false;
      }
    } catch (_) {
      // Teardown is best-effort; the error snapshot still explains the failure.
    }
    if (_disposed || _phase == VoiceSessionPhase.off) return;
    if (!terminal && _terminal) return;
    _setPhase(VoiceSessionPhase.error, error: message);
  }

  /// Releases the frame/event subscriptions after a failed [start].
  ///
  /// The session stays in [VoiceSessionPhase.error] and [start] is refused; the
  /// provider must dispose this controller and build a new one. Nothing remains
  /// attached to the injected engine or audio source.
  Future<void> _abortStart({required bool failed}) async {
    final audioSubscription = _audioSubscription;
    final engineSubscription = _engineSubscription;
    _audioSubscription = null;
    _engineSubscription = null;
    _audioReady = false;
    _engineReady = false;
    _started = false;
    if (failed) {
      _terminal = true;
      _restartableError = false;
    }
    await audioSubscription?.cancel();
    await engineSubscription?.cancel();
  }

  Future<void> _stopSession() async {
    _started = false;
    _engineReady = false;
    _audioReady = false;
    _restartableError = false;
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
    await _stopAudio();
    _setPhase(
      VoiceSessionPhase.off,
      clearError: true,
      transcript: '',
      reply: '',
    );
  }

  Future<void> _stopAudio() async {
    try {
      await audio.stop();
    } catch (_) {
      // The source may already be gone; teardown still proceeds.
    }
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

  /// (Re)starts the post-wake no-speech timer.
  ///
  /// Every speech event resets the clock, so a long continuous utterance is not
  /// cut off, while a wake followed by silence still expires and re-arms the
  /// controller through the restartable failure path.
  void _armWakeTimer() {
    _cancelWakeTimer();
    _wakeTimer = Timer(wakeTimeout, () {
      _wakeTimer = null;
      // Keep the microphone running: a wake timeout is restartable, recovered
      // by [interrupt] re-arming the same source, which need not restart.
      unawaited(_fail(_wakeRetryMessage, terminal: false));
    });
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
