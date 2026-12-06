import 'dart:typed_data';

/// Decoded mono audio at a single sample rate.
class WavData {
  const WavData({required this.sampleRate, required this.samples});

  final int sampleRate;

  /// Normalised samples in the range -1.0..1.0.
  final Float32List samples;
}

/// Reads a little-endian PCM16 WAV file that must be 16 kHz mono.
///
/// Only the `fmt ` and `data` chunks are interpreted; any other chunks are
/// skipped. Throws [FormatException] when the payload is not a well-formed
/// PCM16 16 kHz mono WAV file.
WavData readWav16kMono(Uint8List bytes) {
  const expectedSampleRate = 16000;

  if (bytes.length < 12) {
    throw const FormatException('WAV payload is smaller than the RIFF header.');
  }

  final view = ByteData.sublistView(bytes);
  if (_fourCc(bytes, 0) != 'RIFF' || _fourCc(bytes, 8) != 'WAVE') {
    throw const FormatException('Payload is not a RIFF/WAVE file.');
  }

  ({int channels, int sampleRate, int bitsPerSample})? format;
  var offset = 12;
  var dataStart = -1;
  var dataLength = 0;

  while (offset + 8 <= bytes.length) {
    final chunkId = _fourCc(bytes, offset);
    final chunkLength = view.getUint32(offset + 4, Endian.little);
    final bodyStart = offset + 8;

    if (bodyStart + chunkLength > bytes.length) {
      throw FormatException('Chunk "$chunkId" is truncated.');
    }

    if (chunkId == 'fmt ') {
      if (chunkLength < 16) {
        throw const FormatException('"fmt " chunk is shorter than 16 bytes.');
      }
      format = (
        channels: view.getUint16(bodyStart + 2, Endian.little),
        sampleRate: view.getUint32(bodyStart + 4, Endian.little),
        bitsPerSample: view.getUint16(bodyStart + 14, Endian.little),
      );
      final audioFormat = view.getUint16(bodyStart, Endian.little);
      if (audioFormat != 1) {
        throw FormatException(
          'Unsupported WAV audio format $audioFormat; only PCM16 is supported.',
        );
      }
    } else if (chunkId == 'data') {
      dataStart = bodyStart;
      dataLength = chunkLength;
    }

    // Chunks are word-aligned: an odd length is followed by a pad byte.
    offset = bodyStart + chunkLength + (chunkLength.isOdd ? 1 : 0);
  }

  final fmt = format;
  if (fmt == null) {
    throw const FormatException('WAV file has no "fmt " chunk.');
  }
  if (dataStart < 0) {
    throw const FormatException('WAV file has no "data" chunk.');
  }
  if (fmt.channels != 1) {
    throw FormatException(
      'Unsupported WAV channel count ${fmt.channels}; mono is required.',
    );
  }
  if (fmt.sampleRate != expectedSampleRate) {
    throw FormatException(
      'Unsupported WAV sample rate ${fmt.sampleRate}; '
      '$expectedSampleRate Hz is required.',
    );
  }
  if (fmt.bitsPerSample != 16) {
    throw FormatException(
      'Unsupported WAV bit depth ${fmt.bitsPerSample}; 16-bit is required.',
    );
  }
  if (dataLength.isOdd) {
    throw const FormatException('PCM16 data chunk has an odd byte length.');
  }

  final sampleCount = dataLength ~/ 2;
  final samples = Float32List(sampleCount);
  for (var i = 0; i < sampleCount; i++) {
    samples[i] = view.getInt16(dataStart + i * 2, Endian.little) / 32768.0;
  }

  return WavData(sampleRate: fmt.sampleRate, samples: samples);
}

String _fourCc(Uint8List bytes, int offset) =>
    String.fromCharCodes(bytes, offset, offset + 4);
