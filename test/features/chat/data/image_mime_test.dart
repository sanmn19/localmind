import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/data/chat_service.dart';
import 'package:localmind/features/chat/data/models/chat_parameters.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/chat/utils/attachment_helpers.dart';
import 'package:localmind/features/chat/utils/image_upload_utils.dart';
import 'package:localmind/features/servers/data/models/server.dart';

/// Gallery photos arrive as JPEG bytes but the attach flow writes them to a
/// `upload_*.png` file. The OpenAI-compatible builder trusted the extension, so
/// the request declared `data:image/png` over JPEG bytes and the server
/// answered `400 invalid PNG: Invalid PNG signature`.
class _CaptureInterceptor extends Interceptor {
  Map<String, dynamic>? body;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final data = options.data;
    body = data is String
        ? jsonDecode(data) as Map<String, dynamic>
        : Map<String, dynamic>.from(data as Map);
    final controller = StreamController<Uint8List>();
    handler.resolve(
      Response(
        requestOptions: options,
        statusCode: 200,
        data: ResponseBody(controller.stream, 200),
      ),
    );
    Future.microtask(() async {
      controller.add(Uint8List.fromList(utf8.encode('data: [DONE]\n')));
      await controller.close();
    });
  }
}

const _jpegHeader = [
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  0x00,
  0x10,
  0x4A,
  0x46,
  0x49,
  0x46,
];
const _pngHeader = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

Uint8List _bytes(List<int> header) =>
    Uint8List.fromList([...header, ...List<int>.filled(64, 0x20)]);

Server _server() => Server(
  id: 'rig',
  name: 'Rig',
  type: ServerType.openAICompatible,
  host: 'localhost',
  port: 8080,
  createdAt: DateTime.utc(2026, 12, 13),
  lastConnectedAt: DateTime.utc(2026, 12, 13),
);

Future<String> _imageUrlSentFor(
  Uint8List bytes, {
  required String fileName,
}) async {
  final dir = await Directory.systemTemp.createTemp('localmind_image_test');
  addTearDown(() => dir.delete(recursive: true));
  final file = File('${dir.path}/$fileName');
  await file.writeAsBytes(bytes);

  final interceptor = _CaptureInterceptor();
  final service = OpenAICompatibleChatService(
    Dio()..interceptors.add(interceptor),
    imageCompressionEnabled: false,
  );
  await service
      .sendMessage(
        server: _server(),
        modelId: 'model',
        messages: [
          Message(
            id: 'u1',
            conversationId: 'c1',
            role: MessageRole.user,
            content: 'What is this?',
            attachmentPaths: [file.path],
            createdAt: DateTime.utc(2026, 12, 13),
          ),
        ],
        params: ChatParameters.defaults(),
      )
      .toList();

  final messages = interceptor.body!['messages'] as List;
  final content = (messages.first as Map)['content'] as List;
  final imagePart = content.firstWhere((part) => part['type'] == 'image_url');
  return imagePart['image_url']['url'] as String;
}

void main() {
  group('attachment MIME matches the bytes, not the file name', () {
    test('JPEG bytes behind a .png name are declared as image/jpeg', () async {
      final url = await _imageUrlSentFor(
        _bytes(_jpegHeader),
        fileName: 'a.png',
      );
      expect(url, startsWith('data:image/jpeg;base64,'));
    });

    test('PNG bytes behind a .jpg name are declared as image/png', () async {
      final url = await _imageUrlSentFor(_bytes(_pngHeader), fileName: 'a.jpg');
      expect(url, startsWith('data:image/png;base64,'));
    });
  });

  group('AttachmentHelpers.imageMimeTypeForBytes', () {
    test('sniffs the formats vision servers accept', () {
      expect(
        AttachmentHelpers.imageMimeTypeForBytes(_bytes(_jpegHeader)),
        'image/jpeg',
      );
      expect(
        AttachmentHelpers.imageMimeTypeForBytes(_bytes(_pngHeader)),
        'image/png',
      );
      expect(
        AttachmentHelpers.imageMimeTypeForBytes(
          Uint8List.fromList(utf8.encode('GIF89a....')),
        ),
        'image/gif',
      );
      expect(
        AttachmentHelpers.imageMimeTypeForBytes(
          Uint8List.fromList([
            0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, //
            0x57, 0x45, 0x42, 0x50,
          ]),
        ),
        'image/webp',
      );
    });
  });

  group('prepareImageFile keeps the real format in the name', () {
    test('uncompressed JPEG keeps a .jpg name and its bytes', () async {
      final dir = await Directory.systemTemp.createTemp('localmind_upload');
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/photo.jpg');
      final bytes = _bytes(_jpegHeader);
      await source.writeAsBytes(bytes);

      final out = await ImageUploadUtils.prepareImageFile(
        source,
        enabled: false,
      );

      expect(out.path, endsWith('.jpg'));
      expect(await out.readAsBytes(), bytes);
    });
  });
}
