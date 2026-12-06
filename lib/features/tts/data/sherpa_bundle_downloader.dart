import 'dart:io';

Future<int> directorySize(Directory dir) async {
  var total = 0;
  if (!await dir.exists()) {
    return total;
  }

  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is File) {
      total += await entity.length();
    }
  }
  return total;
}

Future<void> deleteDirectoryIfExists(Directory dir) async {
  if (await dir.exists()) {
    await dir.delete(recursive: true);
  }
}
