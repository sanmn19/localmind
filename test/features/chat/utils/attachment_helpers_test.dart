import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/chat/utils/attachment_helpers.dart';

void main() {
  group('AttachmentHelpers path handling', () {
    test('reads the file name from POSIX and Windows paths', () {
      expect(AttachmentHelpers.fileNameOf('/tmp/notes.txt'), 'notes.txt');
      expect(AttachmentHelpers.fileNameOf(r'C:\Users\me\notes.txt'), 'notes.txt');
      // Mixed separators show up in restored backups and picker output.
      expect(AttachmentHelpers.fileNameOf(r'C:\Users\me/docs/notes.txt'), 'notes.txt');
    });

    test('reads the extension from either separator', () {
      expect(AttachmentHelpers.extensionOf('/tmp/notes.txt'), 'txt');
      expect(AttachmentHelpers.extensionOf(r'C:\Users\me\report.pdf'), 'pdf');
      expect(AttachmentHelpers.extensionOf(r'C:\Users\me/report.PDF'), 'pdf');
    });

    test('classifies attachments regardless of separator style', () {
      expect(AttachmentHelpers.isDocumentPath(r'C:\tmp\notes.md'), isTrue);
      expect(AttachmentHelpers.isDocumentPath(r'C:\tmp\photo.png'), isFalse);
      expect(AttachmentHelpers.isImagePath(r'C:\tmp\photo.png'), isTrue);
      expect(AttachmentHelpers.mimeTypeForImage(r'C:\tmp\photo.png'), 'image/png');
    });

    test('a path with no separator stays whole', () {
      expect(AttachmentHelpers.fileNameOf('notes.txt'), 'notes.txt');
      expect(AttachmentHelpers.extensionOf('notes.txt'), 'txt');
    });
  });
}
