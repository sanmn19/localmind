import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/wav_reader.dart';

void main() {
  test('reads the hey_localmind fixture as 16 kHz mono PCM16', () {
    final bytes = File(
      'test/fixtures/voice/hey_localmind.wav',
    ).readAsBytesSync();

    final wav = readWav16kMono(bytes);

    expect(wav.sampleRate, 16000);
    expect(wav.samples, isNotEmpty);

    final duration = wav.samples.length / wav.sampleRate;
    expect(duration, greaterThanOrEqualTo(1.0));
    expect(duration, lessThanOrEqualTo(4.0));

    expect(wav.samples.any((sample) => sample.abs() > 0.01), isTrue);
    expect(
      wav.samples.every((sample) => sample >= -1.0 && sample <= 1.0),
      isTrue,
    );
  });

  group('rejects malformed input', () {
    final cases = <(String, Uint8List)>[
      (
        'payload shorter than the RIFF header',
        Uint8List.fromList([0x52, 0x49]),
      ),
      ('non-WAV payload', Uint8List.fromList(List<int>.filled(64, 0))),
      ('truncated chunk body', _wavBytes().sublist(0, 44)),
      ('fmt chunk shorter than 16 bytes', _wavBytes(fmtLength: 14)),
      ('non-PCM audio format', _wavBytes(audioFormat: 3)),
      ('missing fmt chunk', _wavBytes(includeFmt: false)),
      ('missing data chunk', _wavBytes(includeData: false)),
      ('stereo audio', _wavBytes(channels: 2)),
      ('sample rate other than 16 kHz', _wavBytes(sampleRate: 8000)),
      ('bit depth other than 16', _wavBytes(bitsPerSample: 8)),
      ('odd data chunk length', _wavBytes(dataLength: 3)),
    ];

    for (final (description, bytes) in cases) {
      test(description, () {
        expect(() => readWav16kMono(bytes), throwsFormatException);
      });
    }
  });
}

/// Builds a minimal RIFF/WAVE payload with PCM16 defaults. Fields only become
/// part of the payload when `fmtLength` is at least 16 bytes.
Uint8List _wavBytes({
  bool includeFmt = true,
  int fmtLength = 16,
  int audioFormat = 1,
  int channels = 1,
  int sampleRate = 16000,
  int bitsPerSample = 16,
  bool includeData = true,
  int dataLength = 4,
}) {
  final chunks = BytesBuilder();

  if (includeFmt) {
    final fmt = ByteData(fmtLength);
    if (fmtLength >= 16) {
      fmt
        ..setUint16(0, audioFormat, Endian.little)
        ..setUint16(2, channels, Endian.little)
        ..setUint32(4, sampleRate, Endian.little)
        ..setUint32(
          8,
          sampleRate * channels * (bitsPerSample ~/ 8),
          Endian.little,
        )
        ..setUint16(12, channels * (bitsPerSample ~/ 8), Endian.little)
        ..setUint16(14, bitsPerSample, Endian.little);
    }
    chunks
      ..add(ascii.encode('fmt '))
      ..add(_uint32(fmtLength))
      ..add(fmt.buffer.asUint8List());
  }

  if (includeData) {
    chunks
      ..add(ascii.encode('data'))
      ..add(_uint32(dataLength))
      ..add(Uint8List(dataLength));
    if (dataLength.isOdd) {
      chunks.add(Uint8List(1));
    }
  }

  final body = chunks.takeBytes();
  final file = BytesBuilder()
    ..add(ascii.encode('RIFF'))
    ..add(_uint32(4 + body.length))
    ..add(ascii.encode('WAVE'))
    ..add(body);
  return file.takeBytes();
}

Uint8List _uint32(int value) {
  final bytes = ByteData(4)..setUint32(0, value, Endian.little);
  return bytes.buffer.asUint8List();
}
