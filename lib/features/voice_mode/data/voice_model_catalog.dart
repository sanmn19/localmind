/// The on-device models that hands-free voice mode depends on.
enum VoiceModelId { vad, keywordSpotter, streamingAsr }

/// A single pinned file, either downloaded directly or extracted from an
/// archive. [sha256] is the lowercase hex digest of the exact bytes.
class VoiceModelFile {
  const VoiceModelFile({
    required this.name,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
  });

  final String name;
  final Uri url;
  final int sizeBytes;
  final String sha256;
}

/// The complete, verified description of one installable model.
class VoiceModelSpec {
  const VoiceModelSpec({
    required this.id,
    required this.displayName,
    required this.files,
    required this.requiredFiles,
    required this.license,
    this.archive,
    this.archiveRoot,
  });

  final VoiceModelId id;
  final String displayName;

  /// Files that make up the installed model. For archive installs these
  /// describe the verified members; their [VoiceModelFile.url] points at the
  /// archive because members are never downloaded on their own.
  final List<VoiceModelFile> files;

  /// When set, the model is shipped as a single archive that is verified and
  /// then extracted.
  final VoiceModelFile? archive;

  /// Directory inside [archive] that contains [requiredFiles], with a trailing
  /// slash. The directory itself is not kept after installation.
  final String? archiveRoot;

  /// Paths, relative to the installed model directory, that must exist (and
  /// match their pinned size and SHA-256) before the model is usable.
  final List<String> requiredFiles;

  final String license;
}

const _asrBaseUrl =
    'https://huggingface.co/'
    'csukuangfj/sherpa-onnx-streaming-zipformer-en-20M-2023-02-17/resolve/main';

Uri _asrUri(String name) => Uri.parse('$_asrBaseUrl/$name');

final _kwsArchiveUrl = Uri.parse(
  'https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/'
  'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2',
);

final _kwsArchive = VoiceModelFile(
  name: 'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2',
  url: _kwsArchiveUrl,
  sizeBytes: 17626723,
  sha256: 'f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a',
);

VoiceModelFile _kwsMember({
  required String name,
  required int sizeBytes,
  required String sha256,
}) => VoiceModelFile(
  name: name,
  url: _kwsArchiveUrl,
  sizeBytes: sizeBytes,
  sha256: sha256,
);

/// Pinned catalog of voice models. Every URL, byte count and digest is
/// verified before a model is marked installed.
///
/// The map is `final` rather than `const` because [Uri] has no const
/// constructor; the specs themselves are immutable.
final Map<VoiceModelId, VoiceModelSpec> voiceModelCatalog = {
  VoiceModelId.vad: VoiceModelSpec(
    id: VoiceModelId.vad,
    displayName: 'Voice activity',
    files: [
      VoiceModelFile(
        name: 'silero_vad.onnx',
        url: Uri.parse(
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/'
          'asr-models/silero_vad.onnx',
        ),
        sizeBytes: 643854,
        sha256:
            '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
      ),
    ],
    requiredFiles: const ['silero_vad.onnx'],
    license: 'Apache-2.0',
  ),
  VoiceModelId.keywordSpotter: VoiceModelSpec(
    id: VoiceModelId.keywordSpotter,
    displayName: 'Wake phrase',
    files: [
      _kwsMember(
        name: 'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
        sizeBytes: 4807159,
        sha256:
            '1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678',
      ),
      _kwsMember(
        name: 'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
        sizeBytes: 277985,
        sha256:
            'e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a',
      ),
      _kwsMember(
        name: 'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
        sizeBytes: 163380,
        sha256:
            'eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c',
      ),
      _kwsMember(
        name: 'tokens.txt',
        sizeBytes: 5006,
        sha256:
            'fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53',
      ),
      _kwsMember(
        name: 'bpe.model',
        sizeBytes: 244837,
        sha256:
            'c8a2a0129c4ab8e463164c142f82d25649661b122c8cd0b7aab5c9e80b90ad24',
      ),
    ],
    archive: _kwsArchive,
    archiveRoot: 'sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01/',
    requiredFiles: const [
      'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      'tokens.txt',
      'bpe.model',
    ],
    license: 'Apache-2.0',
  ),
  VoiceModelId.streamingAsr: VoiceModelSpec(
    id: VoiceModelId.streamingAsr,
    displayName: 'Speech recognition (small English)',
    files: [
      VoiceModelFile(
        name: 'encoder-epoch-99-avg-1.int8.onnx',
        url: _asrUri('encoder-epoch-99-avg-1.int8.onnx'),
        sizeBytes: 42845182,
        sha256:
            '3810755ce7c3ab26b42a8bcf39d191308fa27fb0f53358823ba46141d03b7eb3',
      ),
      VoiceModelFile(
        name: 'decoder-epoch-99-avg-1.int8.onnx',
        url: _asrUri('decoder-epoch-99-avg-1.int8.onnx'),
        sizeBytes: 539499,
        sha256:
            '21e2a2acd961b3ac72f55be2f10f1a285e1b0b0ba010d7c0b6eab141411b163c',
      ),
      VoiceModelFile(
        name: 'joiner-epoch-99-avg-1.int8.onnx',
        url: _asrUri('joiner-epoch-99-avg-1.int8.onnx'),
        sizeBytes: 259572,
        sha256:
            'e085d73b593cf9b0707f370dbd656d58327d3fe36d80d849202ef81df02cb01e',
      ),
      VoiceModelFile(
        name: 'tokens.txt',
        url: _asrUri('tokens.txt'),
        sizeBytes: 5048,
        sha256:
            '49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb',
      ),
    ],
    requiredFiles: const [
      'encoder-epoch-99-avg-1.int8.onnx',
      'decoder-epoch-99-avg-1.int8.onnx',
      'joiner-epoch-99-avg-1.int8.onnx',
      'tokens.txt',
    ],
    license: 'Apache-2.0',
  ),
};
