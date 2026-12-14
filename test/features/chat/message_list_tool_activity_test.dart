import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/chat/providers/chat_notifier.dart';
import 'package:localmind/features/chat/views/components/chat_bubble.dart';
import 'package:localmind/features/chat/views/components/chat_bubble/tool_bubble/tool_bubble.dart';
import 'package:localmind/features/chat/views/components/message_list/components/tool_activity_block.dart';
import 'package:localmind/features/chat/views/components/message_list/message_list.dart';
import 'package:localmind/features/settings/data/models/app_settings.dart';
import 'package:localmind/l10n/app_localizations.dart';

Message _message(
  String id,
  MessageRole role, {
  String? group,
  int index = 0,
  bool active = true,
  int threadOrder = 0,
  String content = '',
  List<ToolCallData>? toolCalls,
  String? toolCallId,
  String? parent,
}) {
  return Message(
    id: id,
    conversationId: 'c',
    role: role,
    content: content,
    createdAt: DateTime.utc(2026, 10, 5, 0, 0, threadOrder),
    toolCalls: toolCalls,
    toolCallId: toolCallId,
    variantGroupId: group,
    variantIndex: index,
    threadOrder: threadOrder,
    isActiveVariant: active,
    parentMessageId: parent,
  );
}

const _chainTailContent = 'The final answer of the chain.';

Widget _listHarness({
  required List<Message> messages,
  required List<Message> allMessages,
  String? conversationId,
  ScrollController? controller,
}) {
  return ProviderScope(
    overrides: [
      chatProvider.overrideWith(_NoopChatNotifier.new),
      settingsProvider.overrideWith(_NoopSettingsNotifier.new),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: MessageList(
          scrollController: controller ?? ScrollController(),
          conversationId: conversationId,
          messages: messages,
          allMessages: allMessages,
          isStreaming: false,
          onRetry: (_) {},
          onDelete: (_) {},
          onEdit: (_, _) {},
          onEditAssistant: (_, _) {},
          onBranch: (_) {},
          onContinue: (_) {},
          onCycleVariant: (_, _) {},
          onModelPicker: () {},
        ),
      ),
    ),
  );
}

List<Message> _longChat() => [
  for (var i = 0; i < 24; i++) ...[
    _message('u$i', MessageRole.user, threadOrder: i, content: 'Question $i'),
    _message(
      'a$i',
      MessageRole.assistant,
      threadOrder: i,
      content: 'Answer $i that is long enough to take real vertical space.',
    ),
  ],
];

void main() {
  testWidgets('opening a chat from history scrolls to the newest message', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final messages = _longChat();

    await tester.pumpWidget(
      _listHarness(
        messages: messages,
        allMessages: messages,
        conversationId: 'c',
        controller: controller,
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, greaterThan(0));
    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('a new message in the same chat keeps the reader position', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final messages = _longChat();

    await tester.pumpWidget(
      _listHarness(
        messages: messages,
        allMessages: messages,
        conversationId: 'c',
        controller: controller,
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));

    // Past the open window, the reader scrolls up and sends another message.
    await tester.pump(const Duration(seconds: 3));
    controller.jumpTo(0);
    await tester.pump();
    final extended = [
      ...messages,
      _message('u-new', MessageRole.user, threadOrder: 99, content: 'New one'),
      _message(
        'a-new',
        MessageRole.assistant,
        threadOrder: 99,
        content: 'New reply',
      ),
    ];
    await tester.pumpWidget(
      _listHarness(
        messages: extended,
        allMessages: extended,
        conversationId: 'c',
        controller: controller,
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, 0);
  });

  testWidgets('late content growth while opening re-anchors to the bottom', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final messages = _longChat();

    await tester.pumpWidget(
      _listHarness(
        messages: messages,
        allMessages: messages,
        conversationId: 'c',
        controller: controller,
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));

    // Still inside the open window (e.g. an image finishing layout): the
    // list grows and must stay pinned to the newest message.
    await tester.pump(const Duration(milliseconds: 100));
    final grown = [...messages, ..._longChat()];
    await tester.pumpWidget(
      _listHarness(
        messages: grown,
        allMessages: grown,
        conversationId: 'c',
        controller: controller,
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.offset, closeTo(controller.position.maxScrollExtent, 1));
  });

  testWidgets('tool rows resolved into a chain block are not rendered', (
    tester,
  ) async {
    final user = _message(
      'user',
      MessageRole.user,
      group: 'U',
      content: 'question',
    );
    final round = _message(
      'round',
      MessageRole.assistant,
      group: 'A',
      threadOrder: 1,
      toolCalls: [
        ToolCallData(
          id: 'call_1',
          toolName: 'web.search',
          arguments: {'query': 'flutter'},
        ),
      ],
    );
    final boundToolRow = _message(
      'tool-1',
      MessageRole.tool,
      toolCallId: 'call_1',
      parent: 'round',
      group: 'A',
    );
    final tail = _message(
      'tail',
      MessageRole.assistant,
      group: 'A',
      threadOrder: 2,
      content: _chainTailContent,
    );

    final allMessages = [user, round, boundToolRow, tail];
    // A timeline that still carries the chain's tool row (legacy shape):
    // the renderer must consume it into the block above the tail.
    final messages = [user, boundToolRow, tail];

    await tester.pumpWidget(
      _listHarness(messages: messages, allMessages: allMessages),
    );
    await tester.pumpAndSettle();

    // The consolidated card renders above the final answer...
    expect(find.text('Tool calls'), findsOneWidget);
    expect(find.text(_chainTailContent), findsOneWidget);
    // ...and the per-round tool-result bubble is gone.
    expect(find.byType(ToolBubble), findsNothing);
    expect(find.text('tool result text'), findsNothing);

    // The block sits above the answer bubble (earlier in the list order).
    final order = tester
        .widgetList(
          find.byWidgetPredicate(
            (w) =>
                w is ToolActivityBlock ||
                (w is ChatBubble && w.message.role == MessageRole.assistant),
          ),
        )
        .toList();
    expect(order, hasLength(2));
    expect(order.first, isA<ToolActivityBlock>());
    expect(order.last, isA<ChatBubble>());
  });

  testWidgets('orphan tool rows keep their own bubble', (tester) async {
    final user = _message(
      'user',
      MessageRole.user,
      group: 'U',
      content: 'question',
    );
    final orphan = _message(
      'orphan',
      MessageRole.tool,
      parent: 'ghost',
      content: 'orphan result text',
    );
    final plainTail = _message(
      'tail',
      MessageRole.assistant,
      threadOrder: 2,
      content: 'a plain answer',
    );

    await tester.pumpWidget(
      _listHarness(
        messages: [user, orphan, plainTail],
        allMessages: [user, orphan, plainTail],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Tool calls'), findsNothing);
    expect(find.byType(ToolBubble), findsOneWidget);
    expect(find.text('orphan result text'), findsOneWidget);
    expect(find.text('a plain answer'), findsOneWidget);
  });
}

class _NoopChatNotifier extends ChatNotifier {
  @override
  ChatState build() => const ChatState();
}

class _NoopSettingsNotifier extends SettingsNotifier {
  @override
  AppSettings build() => AppSettings();
}
