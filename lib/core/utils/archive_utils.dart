import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

/// Extracts a `.tar.bz2` archive into [targetDir].
///
/// Decoding runs on a background isolate so large bundles do not block the UI.
Future<void> extractTarBz2({
  required String archivePath,
  required Directory targetDir,
}) async {
  await Isolate.run(() => _extractTarBz2Sync(archivePath, targetDir.path));
}

void _extractTarBz2Sync(String archivePath, String targetDirPath) {
  final archiveBytes = File(archivePath).readAsBytesSync();
  final tarBytes = BZip2Decoder().decodeBytes(archiveBytes);
  final archive = TarDecoder().decodeBytes(tarBytes);

  final normalizedTargetDir = p.normalize(targetDirPath);

  for (final file in archive) {
    final relativePath = file.name;
    if (relativePath.isEmpty) continue;

    final outputPath = p.normalize(p.join(targetDirPath, relativePath));
    // Reject any entry whose resolved path would land outside the target
    // directory (e.g. a `../` traversal sequence in the archive entry name)
    // rather than trusting the archive's own file names.
    if (outputPath != normalizedTargetDir &&
        !p.isWithin(normalizedTargetDir, outputPath)) {
      continue;
    }

    if (file.isFile) {
      final outputFile = File(outputPath);
      outputFile.createSync(recursive: true);
      outputFile.writeAsBytesSync(file.content as List<int>, flush: true);
    } else {
      Directory(outputPath).createSync(recursive: true);
    }
  }
}
