import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'voice_engine_config.dart';
import 'voice_transcriber.dart';
import 'voice_vad.dart';
import 'voice_wake_word.dart';

/// Events streamed out of the voice engine isolate.
sealed class VoiceEngineEvent {
  const VoiceEngineEvent();
}

/// The wake phrase was heard and the engine is now capturing speech.
class WakeDetected extends VoiceEngineEvent {
  const WakeDetected();
}

/// Speech started in the captured audio.
class SpeechStarted extends VoiceEngineEvent {
  const SpeechStarted();
}

/// A VAD speech segment ended.
class SpeechEnded extends VoiceEngineEvent {
  const SpeechEnded(this.samples);

  /// The completed segment, 16 kHz mono. Kept for callers that need the audio;
  /// the transcript stays authoritative for text.
  final Float32List samples;
}

/// The running transcript changed while capturing.
class TranscriptPartial extends VoiceEngineEvent {
  const TranscriptPartial(this.text);

  final String text;
}

/// The streaming recognizer finished an utterance.
///
/// [text] is ready to send: the engine strips a leading wake phrase, so
/// `y local mind what is the weather` becomes `what is the weather`. Partial
/// events keep the raw hypothesis.
class TranscriptFinal extends VoiceEngineEvent {
  const TranscriptFinal(this.text);

  final String text;
}

/// The engine could not load a model or decode audio.
class VoiceEngineError extends VoiceEngineEvent {
  const VoiceEngineError(this.message);

  final String message;
}

/// Strips a leading wake-phrase run from [transcript].
///
/// Returns the remainder with the original case and punctuation, an empty
/// string when the whole transcript is a wake run, or `null` when the leading
/// words do not form one. Only runs that are a suffix or a known prefix of a
/// wake phrase are consumed (`local mind`, `hey local`, `y local mind`, ...),
/// so a real command such as "local weather" or "mind the gap" is left alone.
///
/// `find` is not a token: it is only suppressed as the whole wake-segment
/// transcript (the observed pre-roll blip), not as the start of a real command
/// such as "find the weather".
String? stripLeadingWakeTokens(String transcript) {
  final normalized = PhraseWakeWordDetector.normalize(transcript);
  if (normalized.isEmpty) {
    return '';
  }
  final words = normalized.split(' ');
  var runLength = 0;
  while (runLength < words.length && _wakeTokens.contains(words[runLength])) {
    runLength++;
  }
  if (runLength == 0) {
    return null;
  }

  var consumed = 0;
  for (final run in _wakeRuns) {
    if (run.length > consumed &&
        run.length <= runLength &&
        _matchesRun(words, run)) {
      consumed = run.length;
    }
  }
  if (consumed == 0) {
    return null;
  }
  return PhraseWakeWordDetector.remainderAfterWords(transcript, consumed);
}

bool _matchesRun(List<String> words, List<String> run) {
  for (var i = 0; i < run.length; i++) {
    if (words[i] != run[i]) {
      return false;
    }
  }
  return true;
}

/// Whether [transcript] holds only wake tokens, with no command word.
///
/// The keyword spotter fires mid-phrase, so a pause can finalise a segment that
/// contains only a fragment of the wake phrase (`Y LOCAL`, `HAY LOCAL`, `MIND`,
/// `LOCAL`). Such a segment is not a turn, but it must not be consumed as a
/// leading run either: `local weather` and `mind stop` are real commands. The
/// observed pre-roll blip `find` is also wake-only when it is the whole
/// segment. Any other word makes the segment a command.
bool isWakeOnlyFragment(String transcript) {
  final normalized = PhraseWakeWordDetector.normalize(transcript);
  if (normalized.isEmpty) {
    return true;
  }
  if (normalized == 'find') {
    return true;
  }
  return normalized.split(' ').every(_wakeTokens.contains);
}

/// Turns a finalised segment transcript into the text of a chat turn, or
/// `null` when the segment must not produce one.
///
/// The first segment after a wake can hold only wake tokens (`Y LOCAL`), the
/// pre-roll blip `find`, or pre-wake speech before the phrase. A later segment
/// can repeat the wake phrase on its own. A null result means "stay capturing";
/// the caller does not end capture for it.
String? segmentTurnText(
  String transcript, {
  required bool firstSegment,
  required PhraseWakeWordDetector detector,
}) {
  if (PhraseWakeWordDetector.normalize(transcript).isEmpty) {
    return null;
  }
  if (firstSegment) {
    if (isWakeOnlyFragment(transcript)) {
      // The keyword spotter fires mid-phrase, so a pause after "Hey Local" can
      // finalise a segment that holds only wake tokens (`Y LOCAL`, `MIND`). It
      // is not a turn: keep capturing so the command in the next segment is not
      // dropped.
      return null;
    }
    // The segment that produced the wake may also contain pre-wake speech
    // that reached the recognizer before the phrase, or only a fragment of the
    // phrase (the keyword spotter fires mid-phrase). Locate the wake phrase
    // anywhere and keep only what follows it; if there is no full phrase, fall
    // back to the observed phrase tails.
    final afterWake = detector.stripWakePhraseAnywhereText(transcript);
    if (afterWake != null) {
      return afterWake.isEmpty ? null : afterWake;
    }
    final remainder = stripLeadingWakeTokens(transcript);
    if (remainder == null) {
      return transcript.trim();
    }
    return remainder.isEmpty ? null : remainder;
  }

  // A pause can finalise a later segment that holds only wake tokens
  // (`LOCAL MIND`, `MIND`). Like the first segment, it is not a turn: keep
  // capturing so the command in the next segment is not dropped.
  if (isWakeOnlyFragment(transcript)) return null;

  final remainder = detector.stripWakePhraseText(transcript);
  if (remainder != null) {
    // A repeated wake phrase on its own is not a turn.
    return remainder.isEmpty ? null : remainder;
  }
  return transcript.trim();
}

const _wakeTokens = {'hey', 'hay', 'hi', 'y', 'local', 'mind', 'localmind'};

/// Token runs that may be consumed from the wake segment.
///
/// Full wake phrases plus the ASR tails observed with the keyword spotter.
/// Bare `local`, `mind`, `hey` and `y` are deliberately absent: consuming them
/// would turn a real command ("local weather", "mind the gap") into a
/// different one.
const _wakeRuns = <List<String>>[
  ['hey', 'localmind'],
  ['hey', 'local', 'mind'],
  ['hi', 'localmind'],
  ['hi', 'local', 'mind'],
  ['hay', 'localmind'],
  ['hay', 'local', 'mind'],
  ['y', 'local', 'mind'],
  ['local', 'mind'],
  ['hey', 'local'],
];

/// Runs wake detection, voice activity detection and streaming ASR.
///
/// The engine owns wake-phrase stripping: [TranscriptFinal.text] is the
/// text-preserving remainder after a wake phrase (or fragment), or the heard
/// text when none is present, so consumers can send it without editing.
/// [TranscriptPartial] stays the raw running hypothesis. A wake-only utterance
/// never produces a [TranscriptFinal]; the engine keeps listening for the
/// question that follows.
abstract class VoiceEngine {
  /// Ordered events from the engine. Broadcast; subscribe before [start] to
  /// observe model-load failures.
  Stream<VoiceEngineEvent> get events;

  /// Spawns the worker isolate and loads the models.
  Future<void> start();

  /// Feeds 16 kHz mono [samples] to the engine.
  void accept(Float32List samples);

  /// Drops buffered audio and returns to the armed state.
  void reset();

  /// Stops the isolate and releases native resources. Safe to call twice.
  Future<void> dispose();
}

/// Isolate-backed [VoiceEngine].
///
/// The config is captured at construction and handed to the worker, which owns
/// every native model. Frames and control messages travel over a [SendPort];
/// events come back on a broadcast stream. The worker loads the sherpa-onnx
/// bindings itself, once, because Dart statics do not cross isolates.
class SherpaVoiceEngine implements VoiceEngine {
  SherpaVoiceEngine({required VoiceEngineConfig config, this.nativeLibraryPath})
    // ignore: prefer_initializing_formals
    : _config = config;

  final VoiceEngineConfig _config;

  /// Directory with the native sherpa-onnx library.
  ///
  /// Production leaves this null so the plugin resolves its bundled library.
  /// `flutter test` and some desktop hosts pass the directory instead.
  final String? nativeLibraryPath;

  final _events = StreamController<VoiceEngineEvent>.broadcast();
  final _ready = Completer<void>();
  final _closed = Completer<void>();

  ReceivePort? _receivePort;
  ReceivePort? _errorPort;
  SendPort? _commandPort;
  Isolate? _isolate;
  StreamSubscription<dynamic>? _subscription;
  StreamSubscription<dynamic>? _errorSubscription;
  var _started = false;
  var _disposed = false;

  @override
  Stream<VoiceEngineEvent> get events => _events.stream;

  @override
  Future<void> start() async {
    if (_disposed) {
      throw StateError('SherpaVoiceEngine has been disposed');
    }
    if (_started) {
      return;
    }
    _started = true;

    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    _receivePort = receivePort;
    _errorPort = errorPort;
    _subscription = receivePort.listen(_onMessage);
    _errorSubscription = errorPort.listen(_onIsolateError);

    _isolate = await Isolate.spawn(
      _voiceEngineEntry,
      _EngineBootstrap(
        eventPort: receivePort.sendPort,
        config: _config,
        nativeLibraryPath: nativeLibraryPath,
      ),
      onError: errorPort.sendPort,
      debugName: 'voice_engine',
    );

    await _ready.future.timeout(const Duration(minutes: 2));
  }

  @override
  void accept(Float32List samples) {
    if (_disposed) {
      throw StateError('SherpaVoiceEngine has been disposed');
    }
    final commandPort = _commandPort;
    if (commandPort == null) {
      throw StateError('SherpaVoiceEngine.start() must run before accept()');
    }
    if (samples.isEmpty) {
      return;
    }
    commandPort.send(Float32List.fromList(samples));
  }

  @override
  void reset() {
    _commandPort?.send(const _EngineResetCommand());
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;

    final commandPort = _commandPort;
    if (commandPort != null) {
      commandPort.send(const _EngineDisposeCommand());
      try {
        await _closed.future.timeout(const Duration(seconds: 5));
      } catch (_) {
        // The isolate may already be gone; cleanup below still applies.
      }
    }

    await _subscription?.cancel();
    await _errorSubscription?.cancel();
    _receivePort?.close();
    _errorPort?.close();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _commandPort = null;
    if (!_ready.isCompleted) {
      _ready.complete();
    }
    await _events.close();
  }

  void _onMessage(dynamic message) {
    if (message is SendPort) {
      if (_disposed) {
        return;
      }
      _commandPort = message;
      message.send(const _EngineStartCommand());
    } else if (message is VoiceEngineEvent) {
      if (!_events.isClosed) {
        _events.add(message);
      }
    } else if (message is _EngineReadyMessage) {
      if (!_ready.isCompleted) {
        _ready.complete();
      }
    } else if (message is _EngineClosedMessage) {
      if (!_closed.isCompleted) {
        _closed.complete();
      }
    }
  }

  void _onIsolateError(dynamic message) {
    final detail = message is List && message.isNotEmpty
        ? '${message.first}'
        : '$message';
    if (!_events.isClosed) {
      _events.add(VoiceEngineError('Voice engine isolate failed: $detail'));
    }
    if (!_ready.isCompleted) {
      _ready.complete();
    }
  }
}

/// Message sent to a freshly spawned isolate.
class _EngineBootstrap {
  const _EngineBootstrap({
    required this.eventPort,
    required this.config,
    this.nativeLibraryPath,
  });

  final SendPort eventPort;
  final VoiceEngineConfig config;
  final String? nativeLibraryPath;
}

class _EngineStartCommand {
  const _EngineStartCommand();
}

class _EngineResetCommand {
  const _EngineResetCommand();
}

class _EngineDisposeCommand {
  const _EngineDisposeCommand();
}

class _EngineReadyMessage {
  const _EngineReadyMessage();
}

class _EngineClosedMessage {
  const _EngineClosedMessage();
}

/// Worker isolate. Owns the models and turns frames into events.
Future<void> _voiceEngineEntry(_EngineBootstrap bootstrap) async {
  final commandPort = ReceivePort();
  bootstrap.eventPort.send(commandPort.sendPort);

  _EngineRuntime? runtime;
  final done = Completer<void>();

  commandPort.listen((message) {
    if (message is _EngineStartCommand) {
      if (runtime != null) {
        return;
      }
      try {
        runtime = _EngineRuntime(
          config: bootstrap.config,
          eventPort: bootstrap.eventPort,
          nativeLibraryPath: bootstrap.nativeLibraryPath,
        );
      } catch (error) {
        bootstrap.eventPort.send(
          VoiceEngineError('Voice engine failed to load models: $error'),
        );
      }
      bootstrap.eventPort.send(const _EngineReadyMessage());
    } else if (message is Float32List) {
      runtime?.accept(message);
    } else if (message is _EngineResetCommand) {
      runtime?.reset();
    } else if (message is _EngineDisposeCommand) {
      runtime?.dispose();
      bootstrap.eventPort.send(const _EngineClosedMessage());
      commandPort.close();
      if (!done.isCompleted) {
        done.complete();
      }
    }
  });

  await done.future;
}

/// The awake side of the engine: models, state and the frame pipeline.
class _EngineRuntime {
  _EngineRuntime({
    required VoiceEngineConfig config,
    required SendPort eventPort,
    String? nativeLibraryPath,
  }) : _mode = config.wakeMode,
       // ignore: prefer_initializing_formals
       _eventPort = eventPort {
    if (nativeLibraryPath != null) {
      sherpa.initBindings(nativeLibraryPath);
    } else {
      sherpa.initBindings();
    }

    _vad = VoiceVad(modelPath: config.paths.vad);
    _transcriber = VoiceTranscriber(
      encoder: config.paths.asrEncoder,
      decoder: config.paths.asrDecoder,
      joiner: config.paths.asrJoiner,
      tokens: config.paths.asrTokens,
    );
    if (_mode == VoiceWakeMode.keywordSpotter) {
      final keywordsFile = config.effectiveKeywordsFile;
      if (keywordsFile.isEmpty) {
        throw StateError(
          'Keyword-spotter wake mode needs a readable keywords file',
        );
      }
      _kws = KeywordWakeWordDetector(
        paths: config.paths,
        keywordsFile: keywordsFile,
      );
    }
  }

  static const _sampleRate = 16000;

  /// Sliding pre-roll for the wake hand-off.
  ///
  /// The plan's 300 ms floor is too short for the pinned streaming ASR to
  /// decode a command that runs straight into the wake phrase: starting the
  /// stream ~0.7 s into the phrase yields an empty transcript, while starting
  /// at the phrase onset decodes `Y LOCAL MIND STOP`. The ring therefore keeps
  /// 2 s, which covers the wake phrase plus the fixture's ~0.44 s lead-in, and
  /// evicts the oldest samples so a long armed silence can never leave it
  /// stale.
  static const _preRollSamples = _sampleRate * 2000 ~/ 1000;

  final VoiceWakeMode _mode;
  final SendPort _eventPort;
  final _phraseDetector = PhraseWakeWordDetector();

  late final VoiceVad _vad;
  late final VoiceTranscriber _transcriber;
  KeywordWakeWordDetector? _kws;

  final Float32List _preRoll = Float32List(_preRollSamples);
  int _preRollWrite = 0;
  int _preRollCount = 0;

  bool _capturing = false;
  bool _speechStarted = false;
  bool _errorReported = false;
  bool _wakeSegmentPending = false;
  String _lastPartial = '';
  Float32List? _pendingPreRoll;
  bool _disposed = false;

  void accept(Float32List samples) {
    if (_disposed || samples.isEmpty) {
      return;
    }
    try {
      _acceptSamples(samples);
    } catch (error) {
      if (!_errorReported) {
        _errorReported = true;
        _emit(VoiceEngineError('Voice engine decode failed: $error'));
      }
    }
  }

  void _acceptSamples(Float32List samples) {
    final detected = _vad.accept(samples);
    final segment = _vad.takeSegment();

    var fed = false;
    if (!_capturing) {
      if (_mode == VoiceWakeMode.keywordSpotter) {
        _pushPreRoll(samples);
        final woke = _kws!.accept(samples, sampleRate: _sampleRate);
        if (woke) {
          _beginCapture(pendingPreRoll: true);
        } else if (segment != null) {
          // A side conversation ended while armed. Drop it so it is not
          // replayed into the ASR ahead of the next wake phrase.
          _clearPreRoll();
        }
      } else {
        _transcriber.accept(samples, sampleRate: _sampleRate);
        fed = true;
        if (_phraseDetector.acceptTranscript(_transcriber.partial)) {
          _beginCapture();
        } else if (segment != null || _transcriber.isEndpoint) {
          // A non-wake utterance ended; drop it so the next partial starts
          // clean rather than growing across utterances.
          _transcriber.reset();
        }
      }
    }

    if (!_capturing) {
      return;
    }

    final pendingPreRoll = _pendingPreRoll;
    if (pendingPreRoll != null) {
      _pendingPreRoll = null;
      _transcriber.accept(pendingPreRoll, sampleRate: _sampleRate);
      fed = true;
    }
    if (!fed) {
      _transcriber.accept(samples, sampleRate: _sampleRate);
    }

    if (detected && !_speechStarted) {
      _speechStarted = true;
      _emit(const SpeechStarted());
    }

    final partial = _transcriber.partial;
    if (partial.isNotEmpty && partial != _lastPartial) {
      _lastPartial = partial;
      _emit(TranscriptPartial(partial));
    }

    if (segment != null) {
      _finishUtterance(segment);
    } else if (_transcriber.isEndpoint) {
      _finishUtterance(null);
    }
  }

  void _beginCapture({bool pendingPreRoll = false}) {
    _capturing = true;
    _wakeSegmentPending = true;
    _lastPartial = '';
    if (pendingPreRoll) {
      _pendingPreRoll = _readPreRoll();
    }
    _emit(const WakeDetected());
    // The wake phrase proves an utterance started; VAD may already report it,
    // but emit here so a wake that lands on the segment boundary is not lost.
    _speechStarted = true;
    _emit(const SpeechStarted());
  }

  void _finishUtterance(Float32List? segment) {
    final text = _transcriber.finalize();
    _lastPartial = '';
    _speechStarted = false;
    if (segment != null) {
      _emit(SpeechEnded(segment));
    }

    final firstSegment = _wakeSegmentPending;
    _wakeSegmentPending = false;
    final finalText = segmentTurnText(
      text,
      firstSegment: firstSegment,
      detector: _phraseDetector,
    );
    if (finalText == null || finalText.isEmpty) {
      // Nothing decodable or not a turn; stay capturing for the next
      // utterance.
      return;
    }
    _emit(TranscriptFinal(finalText));
    _capturing = false;
    _clearPreRoll();
  }

  void reset() {
    if (_disposed) {
      return;
    }
    _capturing = false;
    _speechStarted = false;
    _errorReported = false;
    _wakeSegmentPending = false;
    _lastPartial = '';
    _pendingPreRoll = null;
    _clearPreRoll();
    _vad.reset();
    _transcriber.reset();
    _kws?.reset();
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _vad.dispose();
    _transcriber.dispose();
    _kws?.dispose();
  }

  void _pushPreRoll(Float32List samples) {
    for (var i = 0; i < samples.length; i++) {
      _preRoll[_preRollWrite] = samples[i];
      _preRollWrite = (_preRollWrite + 1) % _preRoll.length;
      _preRollCount = math.min(_preRollCount + 1, _preRoll.length);
    }
  }

  Float32List _readPreRoll() {
    final length = _preRollCount;
    final out = Float32List(length);
    final start = (_preRollWrite - length) % _preRoll.length;
    for (var i = 0; i < length; i++) {
      out[i] = _preRoll[(start + i) % _preRoll.length];
    }
    return out;
  }

  void _clearPreRoll() {
    _preRollCount = 0;
    _preRollWrite = 0;
  }

  void _emit(VoiceEngineEvent event) {
    _eventPort.send(event);
  }
}
