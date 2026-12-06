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
/// loaded. Besides the spoken variants ("hey/hi localmind", "hey/hi local
/// mind") it accepts the observed ASR spellings `y local mind` and
/// `hay local mind`: a fresh recognizer drops the leading "he" on the
/// canonical `hey_localmind.wav` fixture, while a reused one spells the
/// homophone "HEY" as "HAY". Those aliases were added deliberately after an
/// end-to-end run and keep [VoiceWakeMode.phrase] testable across turns; they
/// do not widen the keyword-spotter trigger, which still fires on the
/// "Hey Local" prefix.
class PhraseWakeWordDetector {
  static const _prefixes = [
    'hey localmind',
    'hey local mind',
    'hi localmind',
    'hi local mind',
    'hay localmind',
    'hay local mind',
    'y local mind',
  ];

  /// Whether [transcript] starts with one of the wake phrases.
  bool acceptTranscript(String transcript) {
    return stripWakePhrase(transcript) != null;
  }

  /// Returns the text after the wake phrase, or `null` when [transcript] does
  /// not start with one.
  ///
  /// The wake phrase itself yields an empty string, which lets callers tell a
  /// wake-only utterance apart from one that also carries a question. The
  /// returned remainder is normalized like [normalize]; use
  /// [stripWakePhraseText] when the original wording must survive.
  String? stripWakePhrase(String transcript) {
    final normalized = normalize(transcript);
    final prefix = _matchPrefix(normalized);
    if (prefix == null) {
      return null;
    }
    if (normalized == prefix) {
      return '';
    }
    return normalized.substring(prefix.length + 1).trim();
  }

  /// Like [stripWakePhrase], but keeps the original case and punctuation.
  ///
  /// The normalized text locates the wake prefix; the same number of words is
  /// then removed from [transcript] itself, so `Y LOCAL MIND What's the
  /// weather?` yields `What's the weather?`.
  String? stripWakePhraseText(String transcript) {
    final prefix = _matchPrefix(normalize(transcript));
    if (prefix == null) {
      return null;
    }
    return remainderAfterWords(transcript, prefix.split(' ').length);
  }

  /// Finds the first full wake phrase anywhere in [transcript] and returns the
  /// original text after it, or `null` when there is none.
  ///
  /// This drops pre-wake speech that reached the recognizer ahead of the
  /// phrase, e.g. `CALL JOHN TOMORROW Y LOCAL MIND STOP` → `STOP`. The
  /// remainder keeps the original case and punctuation.
  String? stripWakePhraseAnywhereText(String transcript) {
    final words = normalize(transcript).split(' ');
    for (var start = 0; start < words.length; start++) {
      for (final prefix in _prefixes) {
        final phrase = prefix.split(' ');
        if (_matchesAt(words, phrase, start)) {
          return remainderAfterWords(transcript, start + phrase.length);
        }
      }
    }
    return null;
  }

  /// Returns [text] after its first [wordCount] words, with any separator
  /// before the remainder removed, or `null` when there are fewer words.
  ///
  /// Words are runs of `[A-Za-z0-9]`, matching [normalize]'s separator rules.
  static String? remainderAfterWords(String text, int wordCount) {
    final end = _endOfWords(text, wordCount);
    if (end == null) {
      return null;
    }
    return text
        .substring(end)
        .replaceFirst(RegExp(r'^[^A-Za-z0-9]+'), '')
        .trimRight();
  }

  static String? _matchPrefix(String normalized) {
    for (final prefix in _prefixes) {
      if (normalized == prefix || normalized.startsWith('$prefix ')) {
        return prefix;
      }
    }
    return null;
  }

  static bool _matchesAt(List<String> words, List<String> phrase, int start) {
    if (start + phrase.length > words.length) {
      return false;
    }
    for (var i = 0; i < phrase.length; i++) {
      if (words[start + i] != phrase[i]) {
        return false;
      }
    }
    return true;
  }

  static int? _endOfWords(String text, int wordCount) {
    var found = 0;
    var inWord = false;
    for (var i = 0; i < text.length; i++) {
      if (_isWordCode(text.codeUnitAt(i))) {
        if (!inWord) {
          found++;
          inWord = true;
          if (found == wordCount) {
            var end = i + 1;
            while (end < text.length && _isWordCode(text.codeUnitAt(end))) {
              end++;
            }
            return end;
          }
        }
      } else {
        inWord = false;
      }
    }
    return null;
  }

  static bool _isWordCode(int code) {
    return (code >= 0x30 && code <= 0x39) ||
        (code >= 0x41 && code <= 0x5a) ||
        (code >= 0x61 && code <= 0x7a);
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
