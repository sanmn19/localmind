import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_transcriber.dart';
import 'package:localmind/features/voice_mode/data/wav_reader.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

const _modelDir = 'test/fixtures/voice/models/streamingAsr';
const _weatherWav = 'test/fixtures/voice/weather_question.wav';
const _heyWav = 'test/fixtures/voice/hey_localmind.wav';
const _sampleRate = 16000;
const _chunkSize = 320;

void main() {
  final ready =
      [
        'encoder-epoch-99-avg-1.int8.onnx',
        'decoder-epoch-99-avg-1.int8.onnx',
        'joiner-epoch-99-avg-1.int8.onnx',
        'tokens.txt',
      ].every((name) => File('$_modelDir/$name').existsSync()) &&
      File(_weatherWav).existsSync() &&
      File(_heyWav).existsSync();

  if (!ready) {
    test(
      'transcribes a weather question',
      () {},
      skip: 'Missing ASR models or fixtures; run tool/fetch_voice_models.sh',
    );
    return;
  }

  setUpAll(_initSherpa);

  test('streams a partial transcript and keeps the trailing word', () {
    final wav = readWav16kMono(File(_weatherWav).readAsBytesSync());
    final transcriber = _createTranscriber();
    addTearDown(transcriber.dispose);

    var sawPartial = false;
    for (var start = 0; start < wav.samples.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, wav.samples.length);
      transcriber.accept(
        Float32List.sublistView(wav.samples, start, end),
        sampleRate: wav.sampleRate,
      );
      if (transcriber.partial.isNotEmpty) {
        sawPartial = true;
      }
    }

    expect(sawPartial, isTrue, reason: 'partial should fill while streaming');
    // Observed with the pinned model: the partial ends at
    // "S THE WEATHERINE SAN FRA", while finalize decodes the 0.5 s tail
    // padding into "S THE WEATHERINE SAN FRANCISCO". Without the padding
    // finalize returns the partial unchanged, so require the growth.
    final partial = transcriber.partial;
    expect(partial.toLowerCase(), contains('weather'));

    final finalText = transcriber.finalize();
    expect(finalText.toLowerCase(), contains('weather'));
    expect(
      finalText.length,
      greaterThan(partial.length),
      reason: 'finalize must decode the padded tail, not echo the partial',
    );
    expect(
      finalText.toLowerCase(),
      contains(partial.toLowerCase()),
      reason: 'the tail padding should only extend the hypothesis',
    );
    expect(transcriber.partial, isEmpty, reason: 'finalize resets the stream');
  });

  test('reset clears the transcript', () {
    final wav = readWav16kMono(File(_weatherWav).readAsBytesSync());
    final transcriber = _createTranscriber();
    addTearDown(transcriber.dispose);

    for (var start = 0; start < wav.samples.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, wav.samples.length);
      transcriber.accept(
        Float32List.sublistView(wav.samples, start, end),
        sampleRate: wav.sampleRate,
      );
    }
    expect(transcriber.partial, isNotEmpty);

    transcriber.reset();
    expect(transcriber.partial, isEmpty);
    expect(transcriber.isEndpoint, isFalse);
  });

  test('transcribes the wake phrase fixture', () {
    final wav = readWav16kMono(File(_heyWav).readAsBytesSync());
    final transcriber = _createTranscriber();
    addTearDown(transcriber.dispose);

    for (var start = 0; start < wav.samples.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, wav.samples.length);
      transcriber.accept(
        Float32List.sublistView(wav.samples, start, end),
        sampleRate: wav.sampleRate,
      );
    }

    final text = transcriber.finalize().toLowerCase();
    expect(text, contains('local'));
  });

  test('reports an endpoint after trailing silence', () {
    final wav = readWav16kMono(File(_weatherWav).readAsBytesSync());
    final transcriber = _createTranscriber();
    addTearDown(transcriber.dispose);

    for (var start = 0; start < wav.samples.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, wav.samples.length);
      transcriber.accept(
        Float32List.sublistView(wav.samples, start, end),
        sampleRate: wav.sampleRate,
      );
    }

    // Endpointing needs 2.4 s of trailing silence (rule 1).
    final silence = Float32List(_sampleRate * 3);
    for (var start = 0; start < silence.length; start += _chunkSize) {
      final end = math.min(start + _chunkSize, silence.length);
      transcriber.accept(
        Float32List.sublistView(silence, start, end),
        sampleRate: _sampleRate,
      );
    }

    expect(transcriber.isEndpoint, isTrue);
  });

  test('dispose is idempotent', () {
    final transcriber = _createTranscriber();
    transcriber.dispose();
    transcriber.dispose();
  });
}

VoiceTranscriber _createTranscriber() {
  return VoiceTranscriber(
    encoder: '$_modelDir/encoder-epoch-99-avg-1.int8.onnx',
    decoder: '$_modelDir/decoder-epoch-99-avg-1.int8.onnx',
    joiner: '$_modelDir/joiner-epoch-99-avg-1.int8.onnx',
    tokens: '$_modelDir/tokens.txt',
  );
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
