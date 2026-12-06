import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/utils/archive_utils.dart';
import 'voice_model_catalog.dart';

/// Downloads one pinned file at a time. Kept abstract so tests and future
/// resumable downloaders can substitute their own transport.
abstract class VoiceModelFetcher {
  Future<void> download(
    Uri url,
    File destination, {
    void Function(int received, int total)? onProgress,
  });
}

/// Plain streaming HTTP downloader used on device.
class HttpVoiceModelFetcher implements VoiceModelFetcher {
  @override
  Future<void> download(
    Uri url,
    File destination, {
    void Function(int received, int total)? onProgress,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(url);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Failed to download $url: HTTP ${response.statusCode}',
          uri: url,
        );
      }

      final total = response.contentLength;
      final sink = destination.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
      } finally {
        await sink.close();
      }
    } finally {
      client.close(force: true);
    }
  }
}

/// Installs the pinned voice models and deletes anything that fails
/// verification. A model only becomes visible under its final directory after
/// every one of its bytes has matched the catalog's size and SHA-256.
class VoiceModelDownloader {
  VoiceModelDownloader({
    VoiceModelFetcher? fetcher,
    Directory? supportDir,
    Map<VoiceModelId, VoiceModelSpec>? catalog,
  }) : _fetcher = fetcher ?? HttpVoiceModelFetcher(),
       _supportDir = supportDir, // ignore: prefer_initializing_formals
       _catalog = catalog ?? voiceModelCatalog;

  final VoiceModelFetcher _fetcher;
  final Directory? _supportDir;
  final Map<VoiceModelId, VoiceModelSpec> _catalog;

  Future<Directory> modelDir(VoiceModelId id) async {
    final support = _supportDir ?? await getApplicationSupportDirectory();
    return Directory(p.join(support.path, 'voice_models', id.name));
  }

  Future<bool> isInstalled(VoiceModelId id) async {
    final spec = _catalog[id];
    if (spec == null) {
      return false;
    }
    final dir = await modelDir(id);
    if (!await dir.exists()) {
      return false;
    }
    for (final name in spec.requiredFiles) {
      final file = File(p.join(dir.path, name));
      if (!await file.exists()) {
        return false;
      }
      final pinned = _pinnedFile(spec, name);
      if (pinned != null) {
        final length = await file.length();
        if (length != pinned.sizeBytes) {
          return false;
        }
      }
    }
    return true;
  }

  Future<void> install(
    VoiceModelId id, {
    void Function(double progress)? onProgress,
  }) async {
    final spec = _catalog[id];
    if (spec == null) {
      throw ArgumentError.value(id, 'id', 'Unknown voice model');
    }

    final target = await modelDir(id);
    final work = Directory('${target.path}.installing');
    final bytesTotal =
        spec.archive?.sizeBytes ??
        spec.files.fold<int>(0, (sum, file) => sum + file.sizeBytes);

    await _deleteDirectory(target);
    await _deleteDirectory(work);
    await work.create(recursive: true);
    onProgress?.call(0);

    try {
      final archive = spec.archive;
      if (archive != null) {
        await _installArchive(
          spec: spec,
          archive: archive,
          work: work,
          target: target,
          bytesTotal: bytesTotal,
          onProgress: onProgress,
        );
      } else {
        await _installFiles(
          spec: spec,
          work: work,
          target: target,
          bytesTotal: bytesTotal,
          onProgress: onProgress,
        );
      }
      onProgress?.call(1);
    } catch (_) {
      await _deleteDirectory(target);
      rethrow;
    } finally {
      await _deleteDirectory(work);
    }
  }

  Future<void> delete(VoiceModelId id) async {
    final target = await modelDir(id);
    await _deleteDirectory(target);
    await _deleteDirectory(Directory('${target.path}.installing'));
  }

  Future<void> _installFiles({
    required VoiceModelSpec spec,
    required Directory work,
    required Directory target,
    required int bytesTotal,
    required void Function(double progress)? onProgress,
  }) async {
    var completed = 0;
    for (final file in spec.files) {
      final part = File(p.join(work.path, '${file.name}.part'));
      await part.parent.create(recursive: true);
      await _fetcher.download(
        file.url,
        part,
        onProgress: (received, _) {
          if (bytesTotal > 0) {
            onProgress?.call((completed + received) / bytesTotal);
          }
        },
      );
      await _verifyFile(part, file);
      await part.rename(p.join(work.path, file.name));
      completed += file.sizeBytes;
      if (bytesTotal > 0) {
        onProgress?.call(completed / bytesTotal);
      }
    }

    for (final name in spec.requiredFiles) {
      if (!await File(p.join(work.path, name)).exists()) {
        throw StateError('${spec.id.name} is missing required file $name');
      }
    }

    await work.rename(target.path);
  }

  Future<void> _installArchive({
    required VoiceModelSpec spec,
    required VoiceModelFile archive,
    required Directory work,
    required Directory target,
    required int bytesTotal,
    required void Function(double progress)? onProgress,
  }) async {
    final archiveFile = File(p.join(work.path, archive.name));
    await archiveFile.parent.create(recursive: true);
    await _fetcher.download(
      archive.url,
      archiveFile,
      onProgress: (received, _) {
        if (bytesTotal > 0) {
          onProgress?.call(received / bytesTotal);
        }
      },
    );
    await _verifyFile(archiveFile, archive);

    final extractDir = Directory(p.join(work.path, '_extract'));
    await extractDir.create(recursive: true);
    await extractTarBz2(archivePath: archiveFile.path, targetDir: extractDir);

    final rootName = spec.archiveRoot;
    final root = Directory(
      rootName == null ? extractDir.path : p.join(extractDir.path, rootName),
    );
    if (!await root.exists()) {
      throw StateError('${spec.id.name} archive is missing root $rootName');
    }

    for (final name in spec.requiredFiles) {
      final file = File(p.join(root.path, name));
      if (!await file.exists()) {
        throw StateError('${spec.id.name} archive is missing $name');
      }
      final pinned = _pinnedFile(spec, name);
      if (pinned == null) {
        throw StateError('${spec.id.name} has no pinned digest for $name');
      }
      await _verifyFile(file, pinned);
    }

    await root.rename(target.path);
  }

  VoiceModelFile? _pinnedFile(VoiceModelSpec spec, String name) {
    for (final file in spec.files) {
      if (file.name == name) {
        return file;
      }
    }
    return null;
  }

  Future<void> _verifyFile(File file, VoiceModelFile pinned) async {
    final length = await file.length();
    if (length != pinned.sizeBytes) {
      throw StateError(
        '${pinned.name} is $length bytes, expected ${pinned.sizeBytes}',
      );
    }
    final digest = await _sha256Hex(file);
    if (digest != pinned.sha256.toLowerCase()) {
      throw StateError(
        '${pinned.name} SHA-256 is $digest, expected ${pinned.sha256}',
      );
    }
  }

  Future<String> _sha256Hex(File file) async {
    final sink = Sha256().newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final digest = await sink.hash();
    return digest.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  Future<void> _deleteDirectory(Directory dir) async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
