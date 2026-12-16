import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_model_catalog.dart';
import 'package:localmind/features/voice_mode/data/voice_model_downloader.dart';
import 'package:path/path.dart' as p;

/// Writes canned bytes for each URL so tests never touch the network.
class _FakeFetcher implements VoiceModelFetcher {
  _FakeFetcher(this.bytesByUrl);

  final Map<Uri, List<int>> bytesByUrl;
  final List<Uri> requested = [];

  @override
  Future<void> download(
    Uri url,
    File destination, {
    void Function(int received, int total)? onProgress,
  }) async {
    final bytes = bytesByUrl[url];
    if (bytes == null) {
      throw StateError('Unexpected download: $url');
    }
    requested.add(url);
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(bytes, flush: true);
    onProgress?.call(0, bytes.length);
    onProgress?.call(bytes.length, bytes.length);
  }
}

Future<String> _sha256Hex(List<int> bytes) async {
  final digest = await Sha256().hash(bytes);
  return digest.bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}

List<int> _buildTarBz2(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return BZip2Encoder().encode(TarEncoder().encode(archive));
}

Future<Directory> _tempRoot() async {
  final dir = await Directory.systemTemp.createTemp('voice_models_test');
  addTearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });
  return dir;
}

Future<VoiceModelFile> _file(
  String name,
  List<int> bytes, {
  Uri? url,
  String? sha256,
}) async {
  return VoiceModelFile(
    name: name,
    url: url ?? Uri.parse('https://example.test/$name'),
    sizeBytes: bytes.length,
    sha256: sha256 ?? await _sha256Hex(bytes),
  );
}

void main() {
  test('installs every ASR file and reports it installed', () async {
    final root = await _tempRoot();
    final contents = <String, List<int>>{
      'encoder-epoch-99-avg-1.int8.onnx': List.generate(4096, (i) => i % 251),
      'decoder-epoch-99-avg-1.int8.onnx': List.generate(512, (i) => i % 13),
      'joiner-epoch-99-avg-1.int8.onnx': List.generate(256, (i) => i % 7),
      'tokens.txt': 'a b c d'.codeUnits,
    };
    final files = <VoiceModelFile>[
      for (final entry in contents.entries) await _file(entry.key, entry.value),
    ];
    final spec = VoiceModelSpec(
      id: VoiceModelId.streamingAsr,
      displayName: 'Speech recognition (small English)',
      files: files,
      requiredFiles: contents.keys.toList(),
      license: 'Apache-2.0',
    );
    final fetcher = _FakeFetcher({
      for (final file in files) file.url: contents[file.name]!,
    });
    final downloader = VoiceModelDownloader(
      fetcher: fetcher,
      supportDir: root,
      catalog: {VoiceModelId.streamingAsr: spec},
    );

    final progress = <double>[];
    await downloader.install(
      VoiceModelId.streamingAsr,
      onProgress: progress.add,
    );

    final dir = await downloader.modelDir(VoiceModelId.streamingAsr);
    expect(dir.path, p.join(root.path, 'voice_models', 'streamingAsr'));
    expect(
      dir.listSync().whereType<File>().map((file) => p.basename(file.path)),
      unorderedEquals(contents.keys),
    );
    for (final entry in contents.entries) {
      expect(
        await File(p.join(dir.path, entry.key)).readAsBytes(),
        entry.value,
      );
    }
    expect(await downloader.isInstalled(VoiceModelId.streamingAsr), isTrue);
    expect(fetcher.requested, unorderedEquals(files.map((file) => file.url)));
    expect(progress, isNotEmpty);
    expect(progress.last, 1.0);
    expect(progress.every((value) => value >= 0 && value <= 1), isTrue);
    expect(
      await Directory(
        p.join(root.path, 'voice_models', 'streamingAsr.installing'),
      ).exists(),
      isFalse,
    );

    await downloader.delete(VoiceModelId.streamingAsr);
    expect(await dir.exists(), isFalse);
    expect(await downloader.isInstalled(VoiceModelId.streamingAsr), isFalse);
  });

  test('a file with the wrong SHA deletes the model and reports not '
      'installed', () async {
    final root = await _tempRoot();
    final bytes = List.generate(128, (i) => i);
    final spec = VoiceModelSpec(
      id: VoiceModelId.vad,
      displayName: 'Voice activity',
      files: [
        await _file('silero_vad.onnx', bytes, sha256: '0'.padRight(64, '0')),
      ],
      requiredFiles: const ['silero_vad.onnx'],
      license: 'Apache-2.0',
    );
    final url = spec.files.single.url;
    final downloader = VoiceModelDownloader(
      fetcher: _FakeFetcher({url: bytes}),
      supportDir: root,
      catalog: {VoiceModelId.vad: spec},
    );

    await expectLater(
      downloader.install(VoiceModelId.vad),
      throwsA(isA<StateError>()),
    );

    final dir = await downloader.modelDir(VoiceModelId.vad);
    expect(await dir.exists(), isFalse);
    expect(await downloader.isInstalled(VoiceModelId.vad), isFalse);
    expect(
      await Directory(
        p.join(root.path, 'voice_models', 'vad.installing'),
      ).exists(),
      isFalse,
    );
  });

  test('verifies and extracts a KWS archive', () async {
    final root = await _tempRoot();
    const archiveRoot = 'tiny-kws/';
    final members = <String, List<int>>{
      'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx': List.generate(
        3072,
        (i) => i % 97,
      ),
      'tokens.txt': 'hello world'.codeUnits,
    };
    final archiveBytes = _buildTarBz2({
      for (final entry in members.entries)
        '$archiveRoot${entry.key}': entry.value,
    });
    final archiveUrl = Uri.parse('https://example.test/tiny-kws.tar.bz2');
    final spec = VoiceModelSpec(
      id: VoiceModelId.keywordSpotter,
      displayName: 'Wake phrase',
      files: [
        for (final entry in members.entries)
          await _file(entry.key, entry.value, url: archiveUrl),
      ],
      archive: VoiceModelFile(
        name: 'tiny-kws.tar.bz2',
        url: archiveUrl,
        sizeBytes: archiveBytes.length,
        sha256: await _sha256Hex(archiveBytes),
      ),
      archiveRoot: archiveRoot,
      requiredFiles: members.keys.toList(),
      license: 'Apache-2.0',
    );
    final downloader = VoiceModelDownloader(
      fetcher: _FakeFetcher({archiveUrl: archiveBytes}),
      supportDir: root,
      catalog: {VoiceModelId.keywordSpotter: spec},
    );

    await downloader.install(VoiceModelId.keywordSpotter);

    final dir = await downloader.modelDir(VoiceModelId.keywordSpotter);
    expect(
      dir.listSync().whereType<File>().map((file) => p.basename(file.path)),
      unorderedEquals(members.keys),
    );
    for (final entry in members.entries) {
      expect(
        await File(p.join(dir.path, entry.key)).readAsBytes(),
        entry.value,
      );
    }
    expect(await downloader.isInstalled(VoiceModelId.keywordSpotter), isTrue);
    expect(
      await Directory(
        p.join(root.path, 'voice_models', 'keywordSpotter.installing'),
      ).exists(),
      isFalse,
    );
  });
}
