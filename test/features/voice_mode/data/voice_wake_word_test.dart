import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_model_paths.dart';
import 'package:localmind/features/voice_mode/data/voice_wake_word.dart';
import 'package:localmind/features/voice_mode/data/wav_reader.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

const _modelDir = 'test/fixtures/voice/models/keywordSpotter';
const _keywordsFile = 'assets/voice/keywords.txt';
const _heyWav = 'test/fixtures/voice/hey_localmind.wav';
const _weatherWav = 'test/fixtures/voice/weather_question.wav';
const _sampleRate = 16000;
const _chunkSize = 320;
const _gateSamples = 3 * _sampleRate;

const _modelFiles = [
  'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'tokens.txt',
  'bpe.model',
];

void main() {
  group('PhraseWakeWordDetector', () {
    final detector = PhraseWakeWordDetector();

    test('accepts the wake phrase at the start of a transcript', () {
      expect(
        detector.acceptTranscript('Hey LocalMind, what is the weather'),
        isTrue,
      );
      expect(detector.acceptTranscript('hey local mind'), isTrue);
      expect(detector.acceptTranscript('hi localmind'), isTrue);
      expect(detector.acceptTranscript('hi local mind, are you there'), isTrue);
    });

    test('accepts the ASR\'s observed truncated "Y LOCAL MIND" prefix', () {
      // The pinned streaming ASR drops the leading "he" on hey_localmind.wav.
      // This is the observed variant accepted by the phrase-mode engine test.
      expect(detector.acceptTranscript('Y LOCAL MIND'), isTrue);
      expect(
        detector.acceptTranscript('y local mind what is the weather'),
        isTrue,
      );
      // A reused recognizer spells the same sound "HAY LOCAL MIND".
      expect(detector.acceptTranscript('HAY LOCAL MIND'), isTrue);
      expect(detector.acceptTranscript('they local mind'), isFalse);
      expect(detector.acceptTranscript('y local mindx'), isFalse);
    });

    test('stripWakePhrase returns the remainder or null', () {
      expect(detector.stripWakePhrase('y local mind'), '');
      expect(
        detector.stripWakePhrase('Hey LocalMind, what is the weather'),
        'what is the weather',
      );
      expect(detector.stripWakePhrase('what is the weather'), isNull);
    });

    test('stripWakePhraseText keeps the original wording', () {
      expect(
        detector.stripWakePhraseText("Y LOCAL MIND What's the weather?"),
        "What's the weather?",
      );
      expect(
        detector.stripWakePhraseText('Hey, LocalMind! What is the weather?'),
        'What is the weather?',
      );
      expect(detector.stripWakePhraseText('y local mind'), '');
      expect(detector.stripWakePhraseText('what is the weather'), isNull);
    });

    test('stripWakePhraseAnywhereText drops pre-wake speech', () {
      expect(
        detector.stripWakePhraseAnywhereText(
          'CALL JOHN TOMORROW Y LOCAL MIND STOP',
        ),
        'STOP',
      );
      expect(
        detector.stripWakePhraseAnywhereText(
          'Tomorrow hey local mind what is the weather',
        ),
        'what is the weather',
      );
      expect(detector.stripWakePhraseAnywhereText('y local mind stop'), 'stop');
      expect(
        detector.stripWakePhraseAnywhereText('what is the weather'),
        isNull,
      );
    });

    test('ignores transcripts without the wake phrase', () {
      expect(detector.acceptTranscript('what is the weather'), isFalse);
      expect(detector.acceptTranscript('hey there'), isFalse);
      expect(detector.acceptTranscript('well hey localmind'), isFalse);
      expect(detector.acceptTranscript('hey localmindx'), isFalse);
      expect(detector.acceptTranscript(''), isFalse);
    });

    test('normalize lowercases, drops punctuation and collapses spaces', () {
      expect(
        PhraseWakeWordDetector.normalize('  Hey,  LocalMind!! '),
        'hey localmind',
      );
      expect(
        PhraseWakeWordDetector.normalize('Hey,LocalMind?'),
        'hey localmind',
      );
      expect(
        PhraseWakeWordDetector.normalize('HEY   local   mind.'),
        'hey local mind',
      );
    });
  });

  group('VoiceWakeMode', () {
    test('defaults to the low-power keyword spotter', () {
      expect(defaultVoiceWakeMode, VoiceWakeMode.keywordSpotter);
    });
  });

  final ready =
      _modelFiles.every((name) => File('$_modelDir/$name').existsSync()) &&
      File(_keywordsFile).existsSync() &&
      File(_heyWav).existsSync() &&
      File(_weatherWav).existsSync();

  group('KeywordWakeWordDetector', () {
    if (!ready) {
      test(
        'detects the custom wake phrase',
        () {},
        skip:
            'Missing KWS models, keywords or fixtures; '
            'run tool/fetch_voice_models.sh',
      );
      return;
    }

    setUpAll(_initSherpa);

    test('detects the "Hey Local" prefix within the first three seconds', () {
      final detector = _createDetector();
      addTearDown(detector.dispose);

      final wav = readWav16kMono(File(_heyWav).readAsBytesSync());
      final detectedAt = _feedUntilDetection(
        detector,
        wav.samples,
        _gateSamples,
      );

      expect(
        detectedAt,
        isNotNull,
        reason: 'the keyword spotter did not fire on hey_localmind.wav',
      );
      expect(detectedAt, lessThanOrEqualTo(_gateSamples));
    });

    test('does not detect the wake phrase in a weather question', () {
      final detector = _createDetector();
      addTearDown(detector.dispose);

      final wav = readWav16kMono(File(_weatherWav).readAsBytesSync());
      final samples = _padded(wav.samples, wav.samples.length + _sampleRate);
      final detectedAt = _feedUntilDetection(detector, samples, samples.length);

      expect(
        detectedAt,
        isNull,
        reason: 'the keyword spotter fired on a non-wake utterance',
      );
    });

    test('dispose is idempotent', () {
      final detector = _createDetector();
      detector.dispose();
      detector.dispose();
    });
  });
}

KeywordWakeWordDetector _createDetector() {
  return KeywordWakeWordDetector(
    paths: const VoiceModelPaths(
      vad: '',
      asrEncoder: '',
      asrDecoder: '',
      asrJoiner: '',
      asrTokens: '',
      kwsEncoder:
          '$_modelDir/encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsDecoder:
          '$_modelDir/decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsJoiner: '$_modelDir/joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsTokens: '$_modelDir/tokens.txt',
      kwsBpe: '$_modelDir/bpe.model',
    ),
    keywordsFile: _keywordsFile,
  );
}

/// Feeds [samples] in 20 ms chunks and returns the number of samples consumed
/// when the detector fired, or `null` if it never did. Stops at [limit].
int? _feedUntilDetection(
  KeywordWakeWordDetector detector,
  Float32List samples,
  int limit,
) {
  final end = math.min(limit, samples.length);
  for (var start = 0; start < end; start += _chunkSize) {
    final chunkEnd = math.min(start + _chunkSize, end);
    final fired = detector.accept(
      Float32List.sublistView(samples, start, chunkEnd),
      sampleRate: _sampleRate,
    );
    if (fired) {
      return chunkEnd;
    }
  }
  return null;
}

/// Returns [samples] followed by zeros up to [length] samples.
Float32List _padded(Float32List samples, int length) {
  final padded = Float32List(math.max(length, samples.length));
  padded.setAll(0, samples);
  return padded;
}

/// Loads the sherpa-onnx native library. `flutter test` does not build native
/// plugins, so resolve the macOS FFI plugin from the package config.
void _initSherpa() {
  if (!Platform.isMacOS) {
    sherpa.initBindings();
    return;
  }

  final configFile = File('.dart_tool/package_config.json');
  final config =
      jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
  final packages = config['packages'] as List<dynamic>;
  final plugin = packages.cast<Map<String, dynamic>>().firstWhere(
    (package) => package['name'] == 'sherpa_onnx_macos',
  );
  final root = configFile.parent.uri.resolve(plugin['rootUri'] as String);
  final packageRoot = Directory.fromUri(root);
  final libraryDir = Directory.fromUri(packageRoot.uri.resolve('macos/'));
  sherpa.initBindings(libraryDir.path);
}
