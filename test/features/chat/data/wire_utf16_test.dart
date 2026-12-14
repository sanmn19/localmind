import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/utils/utf16_safe.dart';
import 'package:localmind/features/chat/data/chat_service.dart';
import 'package:localmind/features/chat/data/models/chat_parameters.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/servers/data/models/server.dart';

/// Captures the request body and answers with an empty SSE stream.
class _CapturingInterceptor extends Interceptor {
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
  createdAt: DateTime.utc(2026, 12, 12),
  lastConnectedAt: DateTime.utc(2026, 12, 12),
);

void main() {
  test('the request wire carries no orphan surrogate', () async {
    // A tool result whose 6000-char truncation cut an emoji in half.
    final text = 'report ${'x' * 10}😀';
    final cutEmoji = text.substring(0, text.length - 1);
    expect(firstUnpairedSurrogate(cutEmoji), isNot(-1));

    final interceptor = _CapturingInterceptor();
    final service = OpenAICompatibleChatService(
      Dio()..interceptors.add(interceptor),
    );

    await service
        .sendMessage(
          server: _server(),
          modelId: 'DeepSeek-V4.1-Flash',
          messages: [
            Message(
              id: 't1',
              conversationId: 'c1',
              role: MessageRole.tool,
              content: cutEmoji,
              toolCallId: 'call_1',
              createdAt: DateTime.utc(2026, 12, 12),
            ),
          ],
          params: ChatParameters.defaults(),
        )
        .toList();

    final encoded = jsonEncode(interceptor.body);
    expect(encoded, isNot(contains(r'\ud83d')));
    expect(encoded, contains('\uFFFD'));
  });
}
