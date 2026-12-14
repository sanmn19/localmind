import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/data/chat_service.dart';
import 'package:localmind/features/chat/data/models/chat_parameters.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/servers/data/models/server.dart';

/// Streaming requests get a `ResponseBody` for successful responses. Dio's
/// throw path discards that stream, so a rejected request used to surface the
/// generic "server rejected the request" text instead of the provider's own
/// explanation.
class _ErrorBodyInterceptor extends Interceptor {
  _ErrorBodyInterceptor(this.statusCode, this.body);

  final int statusCode;
  final String body;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final controller = StreamController<Uint8List>();
    handler.resolve(
      Response(
        requestOptions: options,
        statusCode: statusCode,
        data: ResponseBody(controller.stream, statusCode),
      ),
    );
    Future.microtask(() async {
      controller.add(Uint8List.fromList(utf8.encode(body)));
      await controller.close();
    });
  }
}

Server _server(ServerType type) => Server(
  id: 'test-${type.name}',
  name: 'Test',
  type: type,
  host: 'localhost',
  port: 8080,
  createdAt: DateTime.utc(2026, 9, 28),
  lastConnectedAt: DateTime.utc(2026, 9, 28),
);

final _messages = [
  Message(
    id: 'm1',
    conversationId: 'c1',
    role: MessageRole.user,
    content: 'hi',
    createdAt: DateTime.utc(2026, 9, 28),
  ),
];

Future<ChatResponse> _errorResponse(
  ChatService Function(Dio dio) build,
  ServerType type,
) async {
  // Exactly what the vLLM rig answers for an empty `messages` array.
  final interceptor = _ErrorBodyInterceptor(
    400,
    jsonEncode({
      'error': {
        'type': 'invalid_request_error',
        'message': 'cannot encode an empty conversation',
        'param': null,
        'code': 'invalid_request_error',
      },
    }),
  );
  final service = build(Dio()..interceptors.add(interceptor));
  final responses = await service
      .sendMessage(
        server: _server(type),
        modelId: 'test-model',
        messages: _messages,
        params: ChatParameters.defaults(),
      )
      .toList();
  return responses.singleWhere(
    (response) => response.type == ChatResponseType.error,
  );
}

void main() {
  for (final (label, build) in [
    ('OpenAI-compatible', OpenAICompatibleChatService.new),
    ('OpenRouter', OpenRouterChatService.new),
  ]) {
    test('$label surfaces the provider error body on HTTP 400', () async {
      final response = await _errorResponse(build, ServerType.openAICompatible);

      final decoded = jsonDecode(response.content!) as Map<String, dynamic>;
      expect(decoded['message'], 'cannot encode an empty conversation');
      expect(decoded['code'], 'invalid_request_error');
      expect(
        response.content,
        isNot(contains('The server rejected the request')),
      );
    });
  }
}
