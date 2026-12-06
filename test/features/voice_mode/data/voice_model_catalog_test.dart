import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_model_catalog.dart';

void main() {
  test('VAD model is pinned to the silero release file', () {
    final vad = voiceModelCatalog[VoiceModelId.vad]!;

    expect(vad.id, VoiceModelId.vad);
    expect(vad.displayName, 'Voice activity');
    expect(vad.license, 'Apache-2.0');
    expect(vad.archive, isNull);
    expect(vad.archiveRoot, isNull);
    expect(vad.requiredFiles, ['silero_vad.onnx']);

    final file = vad.files.single;
    expect(file.name, 'silero_vad.onnx');
    expect(file.sizeBytes, 643854);
    expect(
      file.sha256,
      '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
    );
    expect(
      file.url.toString(),
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/'
      'asr-models/silero_vad.onnx',
    );
  });

  test('ASR files are pinned to the int8 20M model', () {
    final asr = voiceModelCatalog[VoiceModelId.streamingAsr]!;

    expect(asr.displayName, 'Speech recognition (small English)');
    expect(asr.license, 'Apache-2.0');
    expect(asr.archive, isNull);
    expect(asr.requiredFiles.toSet(), {
      'encoder-epoch-99-avg-1.int8.onnx',
      'decoder-epoch-99-avg-1.int8.onnx',
      'joiner-epoch-99-avg-1.int8.onnx',
      'tokens.txt',
    });
    expect(asr.files.map((f) => f.name).toSet(), {
      'encoder-epoch-99-avg-1.int8.onnx',
      'decoder-epoch-99-avg-1.int8.onnx',
      'joiner-epoch-99-avg-1.int8.onnx',
      'tokens.txt',
    });
    expect(asr.files.first.name, 'encoder-epoch-99-avg-1.int8.onnx');
    expect(asr.files.first.sha256, startsWith('3810755c'));

    final byName = {for (final file in asr.files) file.name: file};

    expect(byName['encoder-epoch-99-avg-1.int8.onnx']!.sizeBytes, 42845182);
    expect(
      byName['encoder-epoch-99-avg-1.int8.onnx']!.sha256,
      '3810755ce7c3ab26b42a8bcf39d191308fa27fb0f53358823ba46141d03b7eb3',
    );
    expect(byName['decoder-epoch-99-avg-1.int8.onnx']!.sizeBytes, 539499);
    expect(
      byName['decoder-epoch-99-avg-1.int8.onnx']!.sha256,
      '21e2a2acd961b3ac72f55be2f10f1a285e1b0b0ba010d7c0b6eab141411b163c',
    );
    expect(byName['joiner-epoch-99-avg-1.int8.onnx']!.sizeBytes, 259572);
    expect(
      byName['joiner-epoch-99-avg-1.int8.onnx']!.sha256,
      'e085d73b593cf9b0707f370dbd656d58327d3fe36d80d849202ef81df02cb01e',
    );
    expect(byName['tokens.txt']!.sizeBytes, 5048);
    expect(
      byName['tokens.txt']!.sha256,
      '49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb',
    );

    for (final file in asr.files) {
      expect(
        file.url.toString(),
        'https://huggingface.co/'
        'csukuangfj/sherpa-onnx-streaming-zipformer-en-20M-2023-02-17/'
        'resolve/main/${file.name}',
      );
    }
  });

  test('wake phrase archive is pinned to the gigaspeech KWS bundle', () {
    final kws = voiceModelCatalog[VoiceModelId.keywordSpotter]!;

    expect(kws.displayName, 'Wake phrase');
    expect(kws.license, 'Apache-2.0');
    expect(
      kws.archiveRoot,
      'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01/',
    );

    final archive = kws.archive!;
    expect(
      archive.name,
      'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2',
    );
    expect(archive.sizeBytes, 17626723);
    expect(
      archive.sha256,
      'f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a',
    );
    expect(
      archive.url.toString(),
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/'
      'kws-models/'
      'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2',
    );

    const required = {
      'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'tokens.txt',
      'bpe.model',
    };
    expect(kws.requiredFiles.toSet(), required);
    expect(kws.files.map((f) => f.name).toSet(), required);

    final byName = {for (final file in kws.files) file.name: file};

    expect(
      byName['encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx']!.sizeBytes,
      4807159,
    );
    expect(
      byName['encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx']!.sha256,
      '1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678',
    );
    expect(
      byName['decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx']!.sizeBytes,
      277985,
    );
    expect(
      byName['decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx']!.sha256,
      'e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a',
    );
    expect(
      byName['joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx']!.sizeBytes,
      163380,
    );
    expect(
      byName['joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx']!.sha256,
      'eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c',
    );
    expect(byName['tokens.txt']!.sizeBytes, 5006);
    expect(
      byName['tokens.txt']!.sha256,
      'fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53',
    );
    expect(byName['bpe.model']!.sizeBytes, 244837);
    expect(
      byName['bpe.model']!.sha256,
      'c8a2a0129c4ab8e463164c142f82d25649661b122c8cd0b7aab5c9e80b90ad24',
    );
  });
}
