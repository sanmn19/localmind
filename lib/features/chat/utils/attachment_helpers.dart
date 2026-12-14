import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart';

class AttachmentHelpers {
  AttachmentHelpers._();

  static const _imageExtensions = {'jpg', 'jpeg', 'png', 'gif', 'webp'};
  static const _textExtensions = {
    'txt',
    'md',
    'csv',
    'json',
    'yaml',
    'yml',
    'xml',
    'html',
    'htm',
    'log',
  };

  static const supportedDocumentExtensions = [..._textExtensions, 'pdf'];

  static String extensionOf(String path) {
    final name = path.split(Platform.pathSeparator).last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  static String fileNameOf(String path) =>
      path.split(Platform.pathSeparator).last;

  static bool isImagePath(String path) =>
      _imageExtensions.contains(extensionOf(path));

  static bool isTextPath(String path) =>
      _textExtensions.contains(extensionOf(path));

  static bool isPdfPath(String path) => extensionOf(path) == 'pdf';

  static bool isDocumentPath(String path) =>
      isTextPath(path) || isPdfPath(path);

  static String mimeTypeForImage(String path) {
    return switch (extensionOf(path)) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      _ => 'image/jpeg',
    };
  }

  /// The image MIME type the BYTES are, sniffed from their magic numbers.
  ///
  /// The attach flow writes every picked photo to an `upload_*.png` file even
  /// when compression is off, so the bytes stay JPEG. Vision servers decode by
  /// the declared type and answer `400 invalid PNG: Invalid PNG signature` on
  /// that mismatch, so the wire must trust the bytes over the file name.
  static String? imageMimeTypeForBytes(Uint8List bytes) {
    if (_startsWith(bytes, const [
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ])) {
      return 'image/png';
    }
    if (_startsWith(bytes, const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
    if (_startsWith(bytes, const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
    if (_startsWith(bytes, const [0x42, 0x4D])) return 'image/bmp';
    // RIFF....WEBP
    if (bytes.length >= 12 &&
        _startsWith(bytes, const [0x52, 0x49, 0x46, 0x46]) &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    // ISO-BMFF box: ....ftyp<brand> — HEIC/HEIF brands.
    if (bytes.length >= 12 &&
        bytes[4] == 0x66 && // f
        bytes[5] == 0x74 && // t
        bytes[6] == 0x79 && // y
        bytes[7] == 0x70) {
      final brand = String.fromCharCodes(bytes.sublist(8, 12));
      if (const {
        'heic',
        'heix',
        'hevc',
        'hevx',
        'heim',
        'heis',
        'hevm',
        'hevs',
        'mif1',
        'msf1',
      }.contains(brand)) {
        return 'image/heic';
      }
    }
    return null;
  }

  /// The file extension that matches [bytes] (`.jpg` when unknown).
  static String imageExtensionForBytes(
    Uint8List bytes, {
    String fallback = 'jpg',
  }) {
    return switch (imageMimeTypeForBytes(bytes)) {
      'image/png' => 'png',
      'image/jpeg' => 'jpg',
      'image/webp' => 'webp',
      'image/gif' => 'gif',
      'image/bmp' => 'bmp',
      'image/heic' => 'heic',
      _ => fallback,
    };
  }

  static bool _startsWith(Uint8List bytes, List<int> prefix) {
    if (bytes.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return true;
  }

  static Future<String?> readTextFile(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  static Future<String?> readDocumentFile(String path) {
    if (isPdfPath(path)) return _readPdfText(path);
    if (isTextPath(path)) return readTextFile(path);
    return Future.value(null);
  }

  static Future<String?> _readPdfText(String path) async {
    PdfDocument? document;
    try {
      final file = File(path);
      if (!await file.exists()) return null;

      document = await PdfDocument.openFile(path);
      final text = StringBuffer();
      for (final page in document.pages) {
        final pageText = await page.loadText();
        final content = pageText?.fullText.trim() ?? '';
        if (content.isEmpty) continue;
        if (text.isNotEmpty) text.writeln('\n--- Page ${page.pageNumber} ---');
        text.write(content);
      }
      final extracted = text.toString().trim();
      return extracted.isEmpty ? null : extracted;
    } catch (_) {
      return null;
    } finally {
      await document?.dispose();
    }
  }

  static Future<String?> readImageBase64(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return base64Encode(bytes);
    } catch (_) {
      return null;
    }
  }

  static String appendTextAttachment(
    String content,
    String fileName,
    String text,
  ) {
    final block = '--- $fileName ---\n$text';
    if (content.trim().isEmpty) return block;
    return '$content\n\n$block';
  }

  /// Copies [file] into [directory] under a timestamp-prefixed unique name
  /// and returns the new path, or null if the copy fails (e.g. a locked
  /// file or a permissions error) so callers can skip that one attachment
  /// instead of aborting the whole send.
  static Future<String?> saveAttachment(File file, Directory directory) async {
    try {
      final fileName = fileNameOf(file.path);
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final newPath =
          '${directory.path}${Platform.pathSeparator}${timestamp}_$fileName';
      await file.copy(newPath);
      return newPath;
    } catch (_) {
      return null;
    }
  }
}
