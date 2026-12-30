import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/storage_providers.dart';
import 'package:localmind/core/storage/entities.dart';
import 'package:localmind/core/storage/objectbox_store.dart';
import 'package:localmind/features/ask_local/data/ask_local_conversation_service.dart'
    show askLocalConversationKind;
import 'package:localmind/features/conversations/providers/conversation_providers.dart';
import 'package:localmind/objectbox.g.dart';

// Regression for the "History Missing" screen when opening an abandoned Ask
// Local handoff: bootstrap creates the conversation row before the user sends
// anything, so a dismissed card leaves a zero-message Ask Local row. It must
// not surface as a recent/history chat, while real Ask Local conversations
// (with persisted messages) still do.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'empty Ask Local handoff conversations are hidden from history',
    () async {
      final createdAt = DateTime.utc(2026, 12, 29, 17, 42);
      final conversations = [
        ConversationEntity(
          id: 'ask-empty',
          title: 'Ask Local',
          createdAt: createdAt,
          updatedAt: createdAt,
          specialKind: askLocalConversationKind,
        ),
        ConversationEntity(
          id: 'ask-with-answer',
          title: 'Ask Local',
          createdAt: createdAt,
          updatedAt: createdAt,
          specialKind: askLocalConversationKind,
        ),
        ConversationEntity(
          id: 'regular',
          title: 'Regular chat',
          createdAt: createdAt,
          updatedAt: createdAt,
        ),
      ];
      final messages = [
        MessageEntity(
          id: 'm-ask',
          conversationUid: 'ask-with-answer',
          roleIndex: MessageRole.user.index,
          content: 'What is on my screen?',
          createdAt: createdAt,
          statusIndex: MessageStatus.complete.index,
        ),
        MessageEntity(
          id: 'm-regular',
          conversationUid: 'regular',
          roleIndex: MessageRole.user.index,
          content: 'Hello',
          createdAt: createdAt,
          statusIndex: MessageStatus.complete.index,
        ),
      ];
      final db = _FakeDb(conversations: conversations, messages: messages);
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      final loaded = await container.read(conversationsProvider.future);
      final ids = loaded.map((c) => c.id).toList();

      expect(ids, containsAll(['ask-with-answer', 'regular']));
      expect(ids, isNot(contains('ask-empty')));
      final ask = loaded.firstWhere((c) => c.id == 'ask-with-answer');
      expect(ask.messageCount, 1);
    },
  );
}

class _FakeDb extends Fake implements ObjectBoxStore {
  _FakeDb({required this.conversations, required this.messages});

  final List<ConversationEntity> conversations;
  final List<MessageEntity> messages;
  final List<ForkAnchorEntity> anchors = [];

  @override
  Store get store => _FakeStore(this);

  @override
  Box<ConversationEntity> get conversationBox =>
      _FakeBox<ConversationEntity>(conversations);

  @override
  Box<MessageEntity> get messageBox => _FakeBox<MessageEntity>(messages);
}

class _FakeStore extends Fake implements Store {
  _FakeStore(this.db);

  final _FakeDb db;

  @override
  Future<R> runInTransactionAsync<R, T>(
    TxMode mode,
    R Function(Store, T) fn,
    T args,
  ) async => fn(this, args);

  @override
  Box<T> box<T>() {
    if (T == ConversationEntity) {
      return _FakeBox<ConversationEntity>(db.conversations) as Box<T>;
    }
    if (T == MessageEntity) {
      return _FakeBox<MessageEntity>(db.messages) as Box<T>;
    }
    if (T == ForkAnchorEntity) {
      return _FakeBox<ForkAnchorEntity>(db.anchors) as Box<T>;
    }
    throw UnimplementedError('unmapped box type $T');
  }
}

class _FakeBox<T> extends Fake implements Box<T> {
  _FakeBox(this.rows);

  final List<T> rows;

  @override
  List<T> getAll() => List<T>.of(rows);
}
