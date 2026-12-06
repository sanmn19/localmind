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

/// Strips leading wake-phrase tokens from [transcript].
///
/// Returns the remaining normalized text, an empty string when the whole
/// transcript is a wake fragment (`local mind`, `hey local`, `y local`), or
/// `null` when it does not start with a wake token. The engine uses this to
/// keep a wake fragment from becoming a turn, while a one-word command such as
/// `stop` survives because it does not start with a wake token.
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
  var index = 0;
  while (index < words.length && _wakeTokens.contains(words[index])) {
    index++;
  }
  if (index == 0) {
    return null;
  }
  return words.sublist(index).join(' ');
}

const _wakeTokens = {'hey', 'hay', 'hi', 'y', 'local', 'mind', 'localmind'};

/// Runs wake detection, voice activity detection and streaming ASR.
///
/// The engine owns wake-phrase stripping: [TranscriptFinal.text] is the
/// normalized remainder after a leading wake phrase (or fragment), or the
/// heard text when none is present, so consumers can send it without editing.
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
  static const _preRollSamples = _sampleRate * 300 ~/ 1000;

  final VoiceWakeMode _mode;
  final SendPort _eventPort;
  final _phraseDetector = PhraseWakeWordDetector();

  late final VoiceVad _vad;
  late final VoiceTranscriber _transcriber;
  KeywordWakeWordDetector? _kws;

  /// Last 300 ms of armed audio, the guaranteed pre-roll floor.
  ///
  /// The wake hand-off itself uses the longer [_armedSpeech] context below,
  /// because the ASR cannot decode a one-word command from the phrase tail.
  final Float32List _preRoll = Float32List(_preRollSamples);
  int _preRollWrite = 0;
  int _preRollCount = 0;

  /// Armed audio since the last segment ended, capped at three seconds.
  ///
  /// Replayed into the ASR on wake. The 300 ms ring is not enough: the
  /// streaming model needs the onset of the wake phrase to decode a command
  /// that runs straight into it ("Hey LocalMind, stop"). VAD detection can
  /// lag the first word by hundreds of milliseconds, so this buffer starts at
  /// the segment boundary instead of at VAD detection.
  static const _maxArmedSpeechSamples = _sampleRate * 3;
  final List<Float32List> _armedSpeech = [];
  int _armedSpeechSamples = 0;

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
        _trackArmedSpeech(samples, segmentEnded: segment != null);
        final woke = _kws!.accept(samples, sampleRate: _sampleRate);
        if (woke) {
          _beginCapture(pendingPreRoll: true);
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
      _pendingPreRoll = _readArmedSpeech() ?? _readPreRoll();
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
    final normalized = PhraseWakeWordDetector.normalize(text);
    if (normalized.isEmpty) {
      // Nothing decodable; stay capturing for the next utterance.
      return;
    }

    final String finalText;
    if (firstSegment) {
      // The segment that produced the wake may only contain the wake phrase
      // or a fragment of it (the keyword spotter fires mid-phrase and its
      // pre-roll starts at the tail). Suppress that fragment instead of
      // turning it into a turn, but keep any real content in the same
      // segment, including a single-word command.
      final remainder = stripLeadingWakeTokens(text);
      if (remainder == null) {
        if (normalized == 'find') {
          // Observed ASR blip for the keyword-spotter pre-roll.
          return;
        }
        finalText = text.trim();
      } else if (remainder.isEmpty) {
        return;
      } else {
        finalText = remainder;
      }
    } else {
      final remainder = _phraseDetector.stripWakePhrase(text);
      if (remainder != null) {
        if (remainder.isEmpty) {
          // A repeated wake phrase on its own is not a turn.
          return;
        }
        finalText = remainder;
      } else {
        finalText = text.trim();
      }
    }

    if (finalText.isEmpty) {
      return;
    }
    _emit(TranscriptFinal(finalText));
    _capturing = false;
    _clearPreRoll();
    _clearArmedSpeech();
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
    _clearArmedSpeech();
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

  /// Accumulates armed audio since the last segment boundary for the wake
  /// hand-off. The cap keeps memory bounded while covering the wake phrase and
  /// a short lead-in.
  void _trackArmedSpeech(Float32List samples, {required bool segmentEnded}) {
    if (segmentEnded) {
      _clearArmedSpeech();
    }
    final room = _maxArmedSpeechSamples - _armedSpeechSamples;
    if (room <= 0) {
      return;
    }
    final frame = samples.length <= room
        ? Float32List.fromList(samples)
        : Float32List.fromList(samples.sublist(0, room));
    _armedSpeech.add(frame);
    _armedSpeechSamples += frame.length;
  }

  Float32List? _readArmedSpeech() {
    if (_armedSpeechSamples == 0) {
      return null;
    }
    final out = Float32List(_armedSpeechSamples);
    var offset = 0;
    for (final frame in _armedSpeech) {
      out.setRange(offset, offset + frame.length, frame);
      offset += frame.length;
    }
    return out;
  }

  void _clearArmedSpeech() {
    _armedSpeech.clear();
    _armedSpeechSamples = 0;
  }

  void _emit(VoiceEngineEvent event) {
    _eventPort.send(event);
  }
}
