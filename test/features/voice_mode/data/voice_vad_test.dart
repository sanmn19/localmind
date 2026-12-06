import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_vad.dart';
import 'package:localmind/features/voice_mode/data/wav_reader.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

const _modelPath = 'test/fixtures/voice/models/vad/silero_vad.onnx';
const _sampleRate = 16000;
const _chunkSize = 320;

void main() {
  final model = File(_modelPath);
  if (!model.existsSync()) {
    test(
      'detects speech in the hey_localmind fixture',
      () {},
      skip: 'Missing $_modelPath; run tool/fetch_voice_models.sh',
    );
    return;
  }

  setUpAll(() => _initSherpa());

  test('detects speech and emits a segment longer than 0.5 s', () {
    final wav = readWav16kMono(
      File('test/fixtures/voice/hey_localmind.wav').readAsBytesSync(),
    );
    final vad = VoiceVad(modelPath: _modelPath);
    addTearDown(vad.dispose);

    var detected = false;
    for (var start = 0; start < wav.samples.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, wav.samples.length);
      if (vad.accept(Float32List.sublistView(wav.samples, start, end))) {
        detected = true;
      }
    }

    expect(detected, isTrue, reason: 'VAD should report speech in the fixture');

    // A segment is only completed after minSilenceDuration of silence. Append
    // one second of zeros so trailing speech is flushed into the queue.
    final silence = Float32List(_sampleRate);
    for (var start = 0; start < silence.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, silence.length);
      vad.accept(Float32List.sublistView(silence, start, end));
    }

    final segment = vad.takeSegment();
    expect(segment, isNotNull, reason: 'speech should produce one segment');
    expect(segment!.length, greaterThan(_sampleRate ~/ 2));
    expect(vad.takeSegment(), isNull, reason: 'taking a segment clears it');
  });

  test('silence alone emits no segment', () {
    final vad = VoiceVad(modelPath: _modelPath);
    addTearDown(vad.dispose);

    final silence = Float32List(_sampleRate);
    for (var start = 0; start < silence.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, silence.length);
      expect(vad.accept(Float32List.sublistView(silence, start, end)), isFalse);
    }

    expect(vad.takeSegment(), isNull);
  });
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
