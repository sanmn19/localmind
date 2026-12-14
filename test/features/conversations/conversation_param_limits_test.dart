import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/conversations/data/models/conversation.dart';

/// Chats can carry per-chat sampling parameters. An output limit at or above
/// the input budget makes every request unsatisfiable before the prompt is
/// even read, so a chat like that must be detectable and healed on open.
void main() {
  Conversation chat({int? maxTokens, int? contextLength}) => Conversation(
    id: 'c1',
    title: 'Chat',
    createdAt: DateTime.utc(2026, 12, 13),
    updatedAt: DateTime.utc(2026, 12, 13),
    maxTokens: maxTokens,
    contextLength: contextLength,
  );

  test('flags an output limit at the window size', () {
    expect(
      chat(maxTokens: 1000000, contextLength: 1000000).hasInvalidOutputLimit,
      isTrue,
    );
    expect(
      chat(maxTokens: 4096, contextLength: 4096).hasInvalidOutputLimit,
      isTrue,
    );
  });

  test('accepts a sane output limit', () {
    expect(
      chat(maxTokens: 2048, contextLength: 4096).hasInvalidOutputLimit,
      isFalse,
    );
  });

  test('needs both values to judge', () {
    expect(chat(maxTokens: 1000000).hasInvalidOutputLimit, isFalse);
    expect(chat(contextLength: 4096).hasInvalidOutputLimit, isFalse);
  });
}
