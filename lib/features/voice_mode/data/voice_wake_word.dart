import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'voice_model_paths.dart';

/// How hands-free voice mode decides that the wake phrase was spoken.
enum VoiceWakeMode {
  /// Streams audio to the pinned sherpa-onnx keyword spotter.
  keywordSpotter,

  /// Runs the streaming transcriber and matches the phrase in its text.
  phrase,
}

/// Wake mode used when the user has not chosen one.
///
/// The pinned keyword spotter cannot complete the out-of-vocabulary
/// "localmind" token path, but it reliably fires on the distinctive
/// "Hey Local" prefix of "Hey LocalMind". That prefix is the wake trigger, so
/// the low-power spotter stays the default instead of running ASR
/// continuously.
const VoiceWakeMode defaultVoiceWakeMode = VoiceWakeMode.keywordSpotter;

/// A streaming detector for the local "hey localmind" wake phrase.
abstract class WakeWordDetector {
  /// Feeds 16 kHz mono [samples] and returns whether the wake phrase was
  /// heard. A detector resets itself after firing and can fire again without
  /// an explicit [reset].
  bool accept(Float32List samples, {required int sampleRate});

  /// Drops buffered audio and any pending detection.
  void reset();

  /// Releases native resources. Safe to call more than once.
  void dispose();
}

/// Matches the wake phrase in transcripts produced by the streaming ASR.
///
/// This is the fallback for devices where the keyword spotter cannot be
/// loaded. It matches only the four prefixes below, and is **not validated
/// end-to-end**: the pinned streaming ASR can drop the leading "he" and
/// transcribe the canonical `hey_localmind.wav` fixture as "Y LOCAL MIND"
/// (normalised to `y local mind`), which matches none of them. Before enabling
/// [VoiceWakeMode.phrase] on a device, Task 6/11 must test it against real
/// microphone/VAD audio and add the observed ASR variants deliberately.
class PhraseWakeWordDetector {
  static const _prefixes = [
    'hey localmind',
    'hey local mind',
    'hi localmind',
    'hi local mind',
  ];

  /// Whether [transcript] starts with one of the wake phrases.
  bool acceptTranscript(String transcript) {
    final normalized = normalize(transcript);
    for (final prefix in _prefixes) {
      if (normalized == prefix || normalized.startsWith('$prefix ')) {
        return true;
      }
    }
    return false;
  }

  /// Lowercases [text], turns punctuation and other separators into spaces,
  /// and collapses runs of whitespace.
  static String normalize(String text) {
    return text.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), ' ').trim();
  }
}

/// Streaming keyword spotter for the custom wake phrase.
///
/// The bundled keywords file triggers on the "Hey Local" prefix of
/// "Hey LocalMind": the full name is out of vocabulary for the pinned KWS
/// model, while the prefix is reliably recognised. The detector therefore
/// wakes when the user says the first two words of the phrase.
///
/// [keywordsFile] must point at a readable copy of the bundled
/// `assets/voice/keywords.txt`: the native library opens it by path. The file
/// shipped in the Flutter asset bundle is not a real file on device, so the
/// caller is responsible for copying the asset into application support
/// storage and passing that path here.
class KeywordWakeWordDetector implements WakeWordDetector {
  KeywordWakeWordDetector({
    required VoiceModelPaths paths,
    required String keywordsFile,
  }) {
    _ensureBindings();
    _spotter = sherpa.KeywordSpotter(
      sherpa.KeywordSpotterConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: paths.kwsEncoder,
            decoder: paths.kwsDecoder,
            joiner: paths.kwsJoiner,
          ),
          tokens: paths.kwsTokens,
          numThreads: 1,
          provider: 'cpu',
          debug: false,
        ),
        keywordsFile: keywordsFile,
        keywordsScore: 1.0,
        keywordsThreshold: 0.25,
        maxActivePaths: 4,
      ),
    );
    _stream = _spotter.createStream();
  }

  static const _sampleRate = 16000;

  static bool _bindingsReady = false;

  late final sherpa.KeywordSpotter _spotter;
  late final sherpa.OnlineStream _stream;
  bool _disposed = false;

  @override
  bool accept(Float32List samples, {required int sampleRate}) {
    _ensureUsable();
    if (sampleRate != _sampleRate) {
      throw ArgumentError.value(
        sampleRate,
        'sampleRate',
        'KeywordWakeWordDetector only accepts 16 kHz audio',
      );
    }
    if (samples.isEmpty) {
      return false;
    }

    _stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
    var detected = false;
    while (_spotter.isReady(_stream)) {
      _spotter.decode(_stream);
      if (_spotter.getResult(_stream).keyword.isNotEmpty) {
        detected = true;
        break;
      }
    }
    if (detected) {
      _spotter.reset(_stream);
    }
    return detected;
  }

  @override
  void reset() {
    if (_disposed) {
      return;
    }
    _spotter.reset(_stream);
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _stream.free();
    _spotter.free();
  }

  void _ensureUsable() {
    if (_disposed) {
      throw StateError('KeywordWakeWordDetector has been disposed');
    }
  }

  /// Loads the native bindings once per process.
  static void _ensureBindings() {
    if (_bindingsReady) {
      return;
    }
    sherpa.initBindings();
    _bindingsReady = true;
  }
}
