import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/data/context_window.dart';
import 'package:localmind/features/chat/data/models/message.dart';

/// Regression coverage for the tool-call chain that died with a generic HTTP
/// 400 ("The server rejected the request"): the newest `terminal.run` result
/// was bigger than the whole context budget, so the collector walked past it
/// and returned an EMPTY wire. OpenAI-compatible servers answer that with
/// `400 cannot encode an empty conversation`.
void main() {
  group('truncateToContextWindow', () {
    test('keeps the whole wire when it already fits', () {
      final messages = [_system(), _user('hi'), _assistant('Hello!')];

      final result = truncateToContextWindow(messages, 4096);

      expect(result.map((m) => m.id), messages.map((m) => m.id));
    });

    test('drops the oldest rows first but always keeps the system prompt', () {
      final messages = [_system(), _user('a' * 12000), _assistant('b' * 12000)];

      final result = truncateToContextWindow(messages, 4096);

      expect(result.first.role, MessageRole.system);
      expect(result.map((m) => m.id), isNot(contains('u1')));
      expect(result.any((m) => m.content.startsWith('b')), isTrue);
    });

    test('never returns an empty wire for an oversized newest tool result', () {
      final messages = [
        _system(),
        _user('what is the policy center?'),
        _assistantToolCalls('a1', ['c1']),
        _toolResult('t1', 'c1', 'small search results'),
        _assistantToolCalls('a2', ['c2']),
        _toolResult('t2', 'c2', 'x' * 30000),
        _streamingPlaceholder(),
      ];

      final result = truncateToContextWindow(messages, 4096);

      expect(result, isNotEmpty);
      expect(result.first.role, MessageRole.system);
      // The evidence the model still needs survives — clamped, not dropped.
      expect(
        result.any((m) => m.role == MessageRole.tool && m.content.isNotEmpty),
        isTrue,
      );
    });

    test('keeps the assistant(tool_calls) row that owns a kept tool row', () {
      final messages = [
        _system(),
        _user('go'),
        _assistantToolCalls('a2', ['c2'], content: 'y' * 30000),
        _toolResult('t2', 'c2', 'x' * 2000),
        _streamingPlaceholder(),
      ];

      final result = truncateToContextWindow(messages, 4096);

      // A tool row may never open the wire on its own: the assistant row that
      // carries its `tool_calls[].id` has to travel with it.
      expect(result.first.role, MessageRole.system);
      expect(result[1].role, MessageRole.assistant);
      expect(result[1].toolCalls!.single.id, 'c2');
      expect(result[2].role, MessageRole.tool);
      expect(result[2].toolCallId, 'c2');
    });

    test(
      'keeps the streaming placeholder so continuation prefill survives',
      () {
        final messages = [
          _system(),
          _user('go'),
          _assistantToolCalls('a1', ['c1']),
          _toolResult('t1', 'c1', 'x' * 30000),
          _streamingPlaceholder(),
        ];

        final result = truncateToContextWindow(messages, 4096);

        expect(result.last.id, 'placeholder');
        expect(result.last.content, isEmpty);
      },
    );

    test('leaves the wire untouched for a non-positive budget', () {
      final messages = [_system(), _user('hi'), _assistant('Hello!')];

      expect(
        truncateToContextWindow(messages, 0).map((m) => m.id),
        messages.map((m) => m.id),
      );
    });
  });
}

Message _system() =>
    _message(id: 's1', role: MessageRole.system, content: 'You are LocalMind.');

Message _user(String content) =>
    _message(id: 'u1', role: MessageRole.user, content: content);

Message _assistant(String content) =>
    _message(id: 'a1', role: MessageRole.assistant, content: content);

Message _streamingPlaceholder() =>
    _message(id: 'placeholder', role: MessageRole.assistant, content: '');

Message _assistantToolCalls(
  String id,
  List<String> callIds, {
  String content = '',
}) => _message(
  id: id,
  role: MessageRole.assistant,
  content: content,
  toolCalls: [
    for (final callId in callIds)
      ToolCallData(
        id: callId,
        toolName: 'web.search',
        arguments: const {'query': 'child first policy center'},
      ),
  ],
);

Message _toolResult(String id, String callId, String content) => _message(
  id: id,
  role: MessageRole.tool,
  content: content,
  toolCallId: callId,
);

Message _message({
  required String id,
  required MessageRole role,
  required String content,
  List<ToolCallData>? toolCalls,
  String? toolCallId,
}) => Message(
  id: id,
  conversationId: 'c1',
  role: role,
  content: content,
  createdAt: DateTime.utc(2026, 12, 12),
  toolCalls: toolCalls,
  toolCallId: toolCallId,
);
