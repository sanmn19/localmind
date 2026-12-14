import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/data/chat_error_formatter.dart';
import 'package:localmind/features/chat/data/chat_service.dart';
import 'package:localmind/features/chat/data/context_window.dart';
import 'package:localmind/features/chat/data/models/chat_parameters.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/servers/data/models/server.dart';

class _Capture extends Interceptor {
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

Server _server() => Server(
  id: 'rig',
  name: 'Rig',
  type: ServerType.openAICompatible,
  host: 'localhost',
  port: 8080,
  createdAt: DateTime.utc(2026, 12, 13),
  lastConnectedAt: DateTime.utc(2026, 12, 13),
);

void main() {
  group('clampMaxOutputTokens', () {
    test('keeps a request that already fits', () {
      expect(
        clampMaxOutputTokens(
          requested: 2048,
          contextLength: 131072,
          promptTokens: 1000,
        ),
        2048,
      );
    });

    test('caps a Max tokens value near the window', () {
      final clamped = clampMaxOutputTokens(
        requested: 1048576,
        contextLength: 1048576,
        promptTokens: 31,
      );
      expect(clamped, lessThan(1048576));
      expect(clamped, 1048576 - 31 - 64);
    });

    test('leaves the value alone when the context is unknown', () {
      expect(
        clampMaxOutputTokens(
          requested: 1048576,
          contextLength: 0,
          promptTokens: 31,
        ),
        1048576,
      );
    });
  });

  group('estimateApiMessagesTokens', () {
    test('counts images at the server cap instead of their base64 length', () {
      final withImage = estimateApiMessagesTokens([
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'hi'},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,${'A' * 400000}'},
            },
          ],
        },
      ]);
      expect(withImage, lessThan(2000));
      expect(withImage, greaterThanOrEqualTo(imageTokensPerImage));
    });
  });

  test(
    'OpenAI-compatible clamps the output limit in the request body',
    () async {
      final capture = _Capture();
      final service = OpenAICompatibleChatService(
        Dio()..interceptors.add(capture),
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
                content: 'hi',
                createdAt: DateTime.utc(2026, 12, 13),
              ),
            ],
            params: ChatParameters.defaults().copyWith(
              maxTokens: 1048576,
              contextLength: 4096,
            ),
          )
          .toList();

      final maxTokens = capture.body!['max_tokens'] as int;
      expect(maxTokens, lessThan(4096));
      expect(maxTokens, greaterThan(0));
    },
  );

  test('the output-limit rejection explains the real cause', () {
    final content = ChatErrorFormatter.formatBody(
      jsonEncode({
        'error': {
          'type': 'invalid_request_error',
          'code': 'context_length_exceeded',
          'message':
              'prompt of 31 tokens plus an output limit of 1048576 tokens '
              'exceeds this server\'s context of 1048576 tokens; context is '
              'limited by the checkpoint and available cache capacity',
        },
      }),
      statusCode: 400,
    );
    final decoded = jsonDecode(content) as Map<String, dynamic>;
    expect(decoded['message'], contains('Max tokens'));
    expect(decoded['message'], isNot(contains('start a new chat')));
  });
}
