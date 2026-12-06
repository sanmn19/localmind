import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/fixture_voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/wav_reader.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('voice_fixture_source_');
  });

  tearDown(() {
    tempDir.deleteSync(recursive: true);
  });

  test('emits 20 ms frames without real time and completes', () async {
    final samples = _ramp(1600);
    final source = FixtureVoiceAudioSource([_writeWav(tempDir, samples)]);

    final framesFuture = source.frames.toList();
    await source.start();
    final frames = await framesFuture;

    expect(frames, hasLength(5));
    for (final frame in frames) {
      expect(frame.samples, hasLength(320));
      expect(frame.sampleRate, 16000);
    }
    _expectSamplesClose(frames.first.samples, samples.sublist(0, 320));
    _expectSamplesClose(frames.last.samples, samples.sublist(1280));
  });

  test('start is idempotent', () async {
    final source = FixtureVoiceAudioSource([_writeWav(tempDir, _ramp(1600))]);

    final framesFuture = source.frames.toList();
    await source.start();
    await source.start();
    final frames = await framesFuture;

    expect(frames, hasLength(5));
  });

  test(
    'realTime mode spaces frames out instead of emitting synchronously',
    () async {
      final source = FixtureVoiceAudioSource([
        _writeWav(tempDir, _ramp(1600)),
      ], realTime: true);

      final received = <List<double>>[];
      final done = Completer<void>();
      source.frames.listen(
        (frame) => received.add(frame.samples),
        onDone: done.complete,
      );

      await source.start();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(received, isEmpty);

      await done.future.timeout(const Duration(seconds: 2));
      expect(received, hasLength(5));
      expect(received.every((frame) => frame.length == 320), isTrue);
    },
  );

  test('stop cancels the timer and closes the stream', () async {
    final source = FixtureVoiceAudioSource([
      _writeWav(tempDir, _ramp(16000)),
    ], realTime: true);

    final received = <List<double>>[];
    final done = Completer<void>();
    source.frames.listen(
      (frame) => received.add(frame.samples),
      onDone: done.complete,
    );

    await source.start();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await source.stop();

    await done.future.timeout(const Duration(seconds: 1));
    expect(received.length, lessThan(50));
  });

  test('stop completes when the stream was never listened to', () async {
    final source = FixtureVoiceAudioSource([
      _writeWav(tempDir, _ramp(1600)),
    ], realTime: true);

    await source.start();
    await source.stop().timeout(const Duration(seconds: 1));
  });

  test('inserts 300 ms of silence between files', () async {
    final source = FixtureVoiceAudioSource([
      _writeWav(tempDir, _ramp(1600), name: 'a.wav'),
      _writeWav(tempDir, _ramp(1600), name: 'b.wav'),
    ]);

    final framesFuture = source.frames.toList();
    await source.start();
    final frames = await framesFuture;

    // 100 ms + 300 ms silence + 100 ms = 500 ms = 25 frames.
    expect(frames, hasLength(25));
    expect(
      frames.sublist(5, 20).every((f) => f.samples.every((s) => s == 0)),
      isTrue,
    );
  });

  test('appends opt-in tail silence after the last file', () async {
    final source = FixtureVoiceAudioSource([
      _writeWav(tempDir, _ramp(1600)),
    ], tailSilence: const Duration(milliseconds: 300));

    final framesFuture = source.frames.toList();
    await source.start();
    final frames = await framesFuture;

    // 100 ms audio + 300 ms tail = 400 ms = 20 frames.
    expect(frames, hasLength(20));
    expect(
      frames.sublist(5).every((f) => f.samples.every((s) => s == 0)),
      isTrue,
    );
  });

  test('defaults to no tail silence', () async {
    final source = FixtureVoiceAudioSource([_writeWav(tempDir, _ramp(1600))]);

    final framesFuture = source.frames.toList();
    await source.start();
    final frames = await framesFuture;

    expect(frames, hasLength(5));
  });

  test('rejects a negative tail silence', () {
    expect(
      () => FixtureVoiceAudioSource([
        _writeWav(tempDir, _ramp(1600)),
      ], tailSilence: const Duration(milliseconds: -1)),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('replays the committed fixtures', () async {
    const firstPath = 'test/fixtures/voice/hey_localmind.wav';
    final source = FixtureVoiceAudioSource([
      firstPath,
      'test/fixtures/voice/weather_question.wav',
    ]);

    final framesFuture = source.frames.toList();
    await source.start();
    final frames = await framesFuture;

    expect(frames, isNotEmpty);
    expect(frames.every((frame) => frame.samples.length == 320), isTrue);
    expect(frames.every((frame) => frame.sampleRate == 16000), isTrue);

    final firstWav = readWav16kMono(File(firstPath).readAsBytesSync());
    _expectSamplesClose(frames.first.samples, firstWav.samples.sublist(0, 320));
  });
}

void _expectSamplesClose(List<double> actual, List<double> expected) {
  expect(actual, hasLength(expected.length));
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i], closeTo(expected[i], 1e-4));
  }
}

Float32List _ramp(int length) {
  final samples = Float32List(length);
  for (var i = 0; i < length; i++) {
    samples[i] = ((i % 1000) - 500) / 1000.0;
  }
  return samples;
}

String _writeWav(
  Directory directory,
  List<double> samples, {
  String name = 'fixture.wav',
}) {
  final data = Int16List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    data[i] = (samples[i] * 32767).round();
  }
  final dataLength = data.lengthInBytes;

  final bytes = BytesBuilder();
  final header = ByteData(44)
    ..setUint32(0, 0x52494646, Endian.big) // RIFF
    ..setUint32(4, 36 + dataLength, Endian.little)
    ..setUint32(8, 0x57415645, Endian.big) // WAVE
    ..setUint32(12, 0x666d7420, Endian.big) // "fmt "
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 16000, Endian.little)
    ..setUint32(28, 32000, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461, Endian.big) // data
    ..setUint32(40, dataLength, Endian.little);
  bytes.add(header.buffer.asUint8List());
  bytes.add(data.buffer.asUint8List());

  final file = File('${directory.path}/$name')
    ..writeAsBytesSync(bytes.takeBytes());
  return file.path;
}
