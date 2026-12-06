import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/fixture_voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_engine.dart';
import 'package:localmind/features/voice_mode/data/voice_engine_config.dart';
import 'package:localmind/features/voice_mode/data/voice_model_paths.dart';
import 'package:localmind/features/voice_mode/data/voice_wake_word.dart';

const _modelRoot = 'test/fixtures/voice/models';
const _vadModel = '$_modelRoot/vad/silero_vad.onnx';
const _asrDir = '$_modelRoot/streamingAsr';
const _kwsDir = '$_modelRoot/keywordSpotter';
const _keywordsFile = 'assets/voice/keywords.txt';
const _heyWav = 'test/fixtures/voice/hey_localmind.wav';
const _weatherWav = 'test/fixtures/voice/weather_question.wav';
const _frameSamples = 320;

const _asrFiles = [
  'encoder-epoch-99-avg-1.int8.onnx',
  'decoder-epoch-99-avg-1.int8.onnx',
  'joiner-epoch-99-avg-1.int8.onnx',
  'tokens.txt',
];

const _kwsFiles = [
  'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'tokens.txt',
  'bpe.model',
];

final _modelsReady =
    File(_vadModel).existsSync() &&
    _asrFiles.every((name) => File('$_asrDir/$name').existsSync()) &&
    _kwsFiles.every((name) => File('$_kwsDir/$name').existsSync()) &&
    File(_keywordsFile).existsSync() &&
    File(_heyWav).existsSync() &&
    File(_weatherWav).existsSync();

void main() {
  if (!_modelsReady) {
    test(
      'voice engine wakes and transcribes',
      () {},
      skip: 'Missing voice models or fixtures; run tool/fetch_voice_models.sh',
    );
    return;
  }

  for (final mode in VoiceWakeMode.values) {
    test(
      'wakes, transcribes and re-arms in ${mode.name} mode',
      () => _runEngineScenario(mode),
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

Future<void> _runEngineScenario(VoiceWakeMode mode) async {
  final engine = SherpaVoiceEngine(
    config: _config(mode),
    nativeLibraryPath: _nativeLibraryDir(),
  );
  addTearDown(engine.dispose);

  final events = <VoiceEngineEvent>[];
  final errors = <String>[];
  final finalTexts = <String>[];
  final firstFinal = Completer<String>();
  final secondFinal = Completer<String>();

  final subscription = engine.events.listen((event) {
    events.add(event);
    switch (event) {
      case VoiceEngineError(:final message):
        errors.add(message);
      case TranscriptFinal(:final text):
        finalTexts.add(text);
        if (finalTexts.length == 1 && !firstFinal.isCompleted) {
          firstFinal.complete(text);
        } else if (finalTexts.length == 2 && !secondFinal.isCompleted) {
          secondFinal.complete(text);
        }
      default:
        break;
    }
  });
  addTearDown(subscription.cancel);

  await engine.start();
  await _replay(engine);

  final firstText = await firstFinal.future.timeout(
    const Duration(seconds: 90),
  );
  expect(errors, isEmpty, reason: 'the engine reported an error');
  expect(firstText.toLowerCase(), contains('weather'));

  final wakeIndex = events.indexWhere((event) => event is WakeDetected);
  final speechIndex = events.indexWhere((event) => event is SpeechStarted);
  final finalIndex = events.indexWhere(
    (event) =>
        event is TranscriptFinal &&
        event.text.toLowerCase().contains('weather'),
  );
  expect(wakeIndex, greaterThanOrEqualTo(0), reason: 'no wake was detected');
  expect(
    speechIndex,
    greaterThan(wakeIndex),
    reason: 'SpeechStarted must follow WakeDetected',
  );
  expect(
    finalIndex,
    greaterThan(speechIndex),
    reason: 'the weather transcript must follow SpeechStarted',
  );

  engine.reset();
  await _replay(engine);

  final secondText = await secondFinal.future.timeout(
    const Duration(seconds: 90),
  );
  expect(secondText.toLowerCase(), contains('weather'));
  expect(
    events.whereType<WakeDetected>().length,
    greaterThanOrEqualTo(2),
    reason: 'reset() must re-arm wake detection for a second replay',
  );
  expect(errors, isEmpty);
}

/// Replays both fixtures and appends 2 s of silence so the final segment ends.
Future<void> _replay(SherpaVoiceEngine engine) async {
  final source = FixtureVoiceAudioSource([_heyWav, _weatherWav]);
  final done = Completer<void>();
  final subscription = source.frames.listen(
    (frame) => engine.accept(frame.samples),
    onDone: done.complete,
  );
  await source.start();
  await done.future;
  await subscription.cancel();

  final silence = Float32List(_frameSamples);
  for (var i = 0; i < 100; i++) {
    engine.accept(silence);
  }
}

VoiceEngineConfig _config(VoiceWakeMode mode) {
  return VoiceEngineConfig(
    paths: const VoiceModelPaths(
      vad: _vadModel,
      asrEncoder: '$_asrDir/encoder-epoch-99-avg-1.int8.onnx',
      asrDecoder: '$_asrDir/decoder-epoch-99-avg-1.int8.onnx',
      asrJoiner: '$_asrDir/joiner-epoch-99-avg-1.int8.onnx',
      asrTokens: '$_asrDir/tokens.txt',
      kwsEncoder: '$_kwsDir/encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsDecoder: '$_kwsDir/decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsJoiner: '$_kwsDir/joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsTokens: '$_kwsDir/tokens.txt',
      kwsBpe: '$_kwsDir/bpe.model',
      keywords: _keywordsFile,
    ),
    wakeMode: mode,
    keywordsFile: _keywordsFile,
  );
}

/// The directory with the macOS sherpa-onnx library, or null elsewhere.
///
/// `flutter test` does not build native plugins, so the engine isolate cannot
/// resolve the library from the default plugin path.
String? _nativeLibraryDir() {
  if (!Platform.isMacOS) {
    return null;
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
  return libraryDir.path;
}
