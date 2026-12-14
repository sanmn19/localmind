import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/features/chat/data/context_compactor.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Claude/opencode-style compaction: summarize the older turns once, keep the
/// recent ones verbatim, and never split a tool-call chain.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Message m(
    String id,
    MessageRole role,
    String content, {
    List<ToolCallData>? toolCalls,
    String? toolCallId,
  }) => Message(
    id: id,
    conversationId: 'c1',
    role: role,
    content: content,
    createdAt: DateTime.utc(2026, 12, 13),
    toolCalls: toolCalls,
    toolCallId: toolCallId,
  );

  Message user(String id, [int chars = 40]) =>
      m('u$id', MessageRole.user, 'u$id ${'x' * chars}');
  Message assistant(String id, [int chars = 40]) =>
      m('a$id', MessageRole.assistant, 'a$id ${'y' * chars}');

  List<Message> longChat() => [
    m('s1', MessageRole.system, 'system prompt'),
    user('1', 3000),
    assistant('1', 3000),
    user('2', 3000),
    assistant('2', 3000),
    user('3', 3000),
    assistant('3', 3000),
  ];

  test(
    'under the threshold the wire is untouched and not summarized',
    () async {
      var calls = 0;
      final result = await const ContextCompactor().compact(
        timeline: [
          m('s1', MessageRole.system, 'sys'),
          user('1'),
          assistant('1'),
        ],
        existing: null,
        contextLength: 100000,
        summarize: (_) async {
          calls++;
          return 'summary';
        },
      );

      expect(calls, 0);
      expect(result.compacted, isFalse);
      expect(result.messages.map((e) => e.id), ['s1', 'u1', 'a1']);
    },
  );

  test('summarizes the head and keeps a user-turn tail', () async {
    final captured = <String>[];
    final result = await const ContextCompactor().compact(
      timeline: longChat(),
      existing: null,
      contextLength: 4096,
      summarize: (transcript) async {
        captured.add(transcript);
        return 'the user wants a meal plan';
      },
    );

    expect(captured, hasLength(1));
    expect(captured.single, contains('User:'));
    expect(result.compacted, isTrue);
    expect(result.compaction!.summary, 'the user wants a meal plan');
    // System first, then the summary row, then the retained tail.
    expect(result.messages.first.id, 's1');
    expect(result.messages[1].id, 'compaction-summary');
    expect(result.messages[1].content, contains('meal plan'));
    final tail = result.messages.sublist(2);
    expect(tail, isNotEmpty);
    expect(tail.first.role, MessageRole.user);
    // The summary covers everything before the tail.
    final tailIds = tail.map((e) => e.id).toSet();
    expect(tailIds.contains(result.compaction!.throughMessageId), isFalse);
  });

  test('reuses a stored summary instead of re-summarizing', () async {
    var calls = 0;
    final timeline = longChat();
    final stored = ChatCompaction(
      summary: 'earlier summary',
      throughMessageId: timeline[2].id, // covers system + first user turn
      updatedAt: DateTime.utc(2026, 12, 13),
    );

    final result = await const ContextCompactor().compact(
      timeline: timeline,
      existing: stored,
      contextLength: 100000,
      summarize: (_) async {
        calls++;
        return 'new summary';
      },
    );

    expect(calls, 0);
    expect(result.compacted, isFalse);
    expect(result.messages[1].content, contains('earlier summary'));
    expect(result.messages.map((e) => e.id), isNot(contains('u1')));
    expect(result.messages.map((e) => e.id), contains('u2'));
  });

  test(
    'folds the previous summary into the new one when growing again',
    () async {
      String? seen;
      final timeline = longChat();
      final stored = ChatCompaction(
        summary: 'OLDER FACTS',
        throughMessageId: timeline[2].id,
        updatedAt: DateTime.utc(2026, 12, 13),
      );

      final result = await const ContextCompactor().compact(
        timeline: timeline,
        existing: stored,
        contextLength: 2048,
        summarize: (transcript) async {
          seen = transcript;
          return 'folded summary';
        },
      );

      expect(result.compacted, isTrue);
      expect(seen, contains('OLDER FACTS'));
      expect(result.compaction!.summary, 'folded summary');
    },
  );

  test('a failed summarization leaves the wire usable', () async {
    final result = await const ContextCompactor().compact(
      timeline: longChat(),
      existing: null,
      contextLength: 4096,
      summarize: (_) async => null,
    );

    expect(result.compacted, isFalse);
    expect(result.compaction, isNull);
    expect(result.messages, hasLength(7));
  });

  test('never leaves a tool row at the start of the tail', () async {
    final timeline = <Message>[
      m('s1', MessageRole.system, 'sys'),
      user('1', 2000),
      m(
        'a1',
        MessageRole.assistant,
        '',
        toolCalls: [
          ToolCallData(
            id: 'call_1',
            toolName: 'web.search',
            arguments: const {},
          ),
        ],
      ),
      m('t1', MessageRole.tool, 'r${'x' * 2000}', toolCallId: 'call_1'),
      user('2', 2000),
      assistant('2', 2000),
    ];

    final result = await const ContextCompactor().compact(
      timeline: timeline,
      existing: null,
      contextLength: 2048,
      summarize: (_) async => 'summary',
    );

    final tail = result.messages.sublist(2);
    expect(tail.first.role, MessageRole.user);
  });

  test('shouldCompact mirrors the trigger without calling the model', () {
    final small = [
      m('s', MessageRole.system, 'sys'),
      user('1'),
      assistant('1'),
    ];
    expect(
      ContextCompactor.shouldCompact(
        timeline: small,
        existing: null,
        contextLength: 4096,
      ),
      isFalse,
    );
    expect(
      ContextCompactor.shouldCompact(
        timeline: longChat(),
        existing: null,
        contextLength: 4096,
      ),
      isTrue,
    );
    // A stored summary removes its covered rows from the estimate.
    final stored = ChatCompaction(
      summary: 's',
      throughMessageId: 'a3',
      updatedAt: DateTime.utc(2026, 12, 13),
    );
    expect(
      ContextCompactor.shouldCompact(
        timeline: longChat(),
        existing: stored,
        contextLength: 100000,
      ),
      isFalse,
    );
  });

  test('store round-trips a compaction per conversation', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = ChatCompactionStore(prefs);

    await store.write(
      'conv-1',
      ChatCompaction(
        summary: 'summary text',
        throughMessageId: 'm42',
        updatedAt: DateTime.utc(2026, 12, 13, 10),
      ),
    );

    final restored = store.read('conv-1');
    expect(restored!.summary, 'summary text');
    expect(restored.throughMessageId, 'm42');
    expect(store.read('other'), isNull);

    await store.clear('conv-1');
    expect(store.read('conv-1'), isNull);
  });
}
