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

  test('throws FormatException for a truncated header', () {
    expect(
      () => readWav16kMono(Uint8List.fromList([0x52, 0x49, 0x46, 0x46])),
      throwsFormatException,
    );
  });

  test('throws FormatException for a non-WAV payload', () {
    expect(
      () => readWav16kMono(Uint8List.fromList(List<int>.filled(64, 0))),
      throwsFormatException,
    );
  });
}
