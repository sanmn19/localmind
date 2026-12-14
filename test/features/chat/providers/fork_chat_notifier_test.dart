import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/logger/app_logger.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/core/providers/chat_background_service_provider.dart';
import 'package:localmind/core/providers/storage_providers.dart';
import 'package:localmind/core/services/chat_background_service.dart';
import 'package:localmind/features/chat/data/chat_service.dart' hide ToolCallData;
import 'package:localmind/features/chat/data/chat_service.dart' as cs
    show ToolCallData;
import 'package:localmind/features/chat/data/models/chat_parameters.dart';
import 'package:localmind/features/chat/data/models/message.dart';
import 'package:localmind/features/chat/data/tools/tool_definition.dart';
import 'package:localmind/features/chat/data/tools/tool_registry.dart';
import 'package:localmind/features/chat/providers/chat_mcp_providers.dart';
import 'package:localmind/features/chat/providers/chat_notifier.dart';
import 'package:localmind/features/chat/providers/chat_params_providers.dart';
import 'package:localmind/features/chat/providers/chat_service_providers.dart';
import 'package:localmind/features/chat/providers/fork_chat_notifier.dart';
import 'package:localmind/features/chat/providers/model_selection_providers.dart';
import 'package:localmind/features/chat/providers/tooling_providers.dart';
import 'package:localmind/features/conversations/data/models/conversation.dart';
import 'package:localmind/features/conversations/providers/conversation_providers.dart'
    as conv;
import 'package:localmind/features/on_device/providers/on_device_providers.dart';
import 'package:localmind/features/servers/data/models/server.dart';
import 'package:localmind/features/settings/data/models/app_settings.dart';
import 'package:localmind/features/voice_mode/providers/voice_mode_provider.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Task 3 of the selection-fork-chats feature: ForkChatNotifier streams the
// fork's replies into a per-fork transcript and persists every exchange as a
// user + assistant pair inside the hidden fork conversation.
//
// The duplex ChatService contract is faked per repo convention; the
// persistence boundary (loadForkMessages/persistMessage) is faked the same
// way ChatNotifier tests fake loadConversationMessages/persistMessage, since
// the host toolchain cannot load libobjectbox.so.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('submit streams into transcript and persists both turns', () async {
    final chatService = _StreamingChatService(const ['Hel', 'lo, how']);
    final saved = <Message>[];
    final container = await _forkTestContainer(
      chatService: chatService,
      onPersist: saved.add,
    );
    addTearDown(container.dispose);

    await container
        .read(chatProvider.notifier)
        .loadConversation(_mainConversation);
    final notifier = container.read(
      forkChatNotifierProvider('forkC1').notifier,
    );

    await notifier.submit(
      'forkC1',
      'who wrote it?',
      selectedText: 'Ada Lovelace wrote it',
      anchorMessageId: 'a-1',
    );

    final state = container.read(forkChatNotifierProvider('forkC1'));
    expect(state.isStreaming, isFalse);
    expect(state.failure, isNull);
    expect(state.transcript, hasLength(2));
    expect(state.transcript.first.role, MessageRole.user);
    expect(
      state.transcript.first.content,
      'Selected: "Ada Lovelace wrote it"\n\nwho wrote it?',
    );
    expect(state.transcript.last.role, MessageRole.assistant);
    expect(state.transcript.last.content, 'Hello, how');

    // Both turns persisted into the fork conversation with the fork id.
    expect(saved, hasLength(2));
    for (final row in saved) {
      expect(row.conversationId, 'forkC1');
    }
    expect(saved.first.role, MessageRole.user);
    expect(saved.last.role, MessageRole.assistant);
    expect(saved.last.status, MessageStatus.complete);
    expect(saved.last.modelId, 'model');

    // Wire request: composed system first, anchored main history, then the
    // quoted first fork turn last.
    expect(chatService.requests, hasLength(1));
    final wire = chatService.requests.single;
    expect(wire.first.role, MessageRole.system);
    expect(wire.last.role, MessageRole.user);
    expect(
      wire.last.content,
      contains('Selected: "Ada Lovelace wrote it"\n\nwho wrote it?'),
    );
    expect(wire.where((m) => m.role != MessageRole.system).length, 3);

    // The main thread is untouched by fork activity.
    final main = container.read(chatProvider);
    expect(main.isStreaming, isFalse);
    expect(main.messages, hasLength(2));

    // Follow-up turn: no re-quote, plain question on the wire, four rows
    // persisted in total.
    await notifier.submit(
      'forkC1',
      'and why?',
      selectedText: 'Ada Lovelace wrote it',
      anchorMessageId: 'a-1',
    );
    expect(chatService.requests, hasLength(2));
    expect(chatService.requests.last.last.content, 'and why?');
    expect(saved, hasLength(4));
    expect(
      container.read(forkChatNotifierProvider('forkC1')).transcript,
      hasLength(4),
    );
  });

  test(
    'rejects with a surfaced failure and zero writes when the anchor is in an inactive variant',
    () async {
      final chatService = _StreamingChatService(const ['reply']);
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        mainTimeline: [
          Message(
            id: 'u-1',
            conversationId: 'c-main',
            role: MessageRole.user,
            content: 'who?',
            createdAt: DateTime.utc(2026, 10, 8, 10, 1),
            status: MessageStatus.complete,
            variantGroupId: 'g-1',
            variantIndex: 0,
            threadOrder: 0,
            isActiveVariant: true,
          ),
          Message(
            id: 'a-1-0',
            conversationId: 'c-main',
            role: MessageRole.assistant,
            content: 'the active reply',
            createdAt: DateTime.utc(2026, 10, 8, 10, 2),
            status: MessageStatus.complete,
            variantGroupId: 'g-2',
            variantIndex: 0,
            threadOrder: 1,
            isActiveVariant: true,
            parentMessageId: 'u-1',
          ),
          Message(
            id: 'a-1-1',
            conversationId: 'c-main',
            role: MessageRole.assistant,
            content: 'the inactive variant reply',
            createdAt: DateTime.utc(2026, 10, 8, 10, 3),
            status: MessageStatus.complete,
            variantGroupId: 'g-2',
            variantIndex: 1,
            threadOrder: 1,
            isActiveVariant: false,
            parentMessageId: 'u-1',
          ),
          Message(
            id: 'u-2',
            conversationId: 'c-main',
            role: MessageRole.user,
            content: 'post-anchor question',
            createdAt: DateTime.utc(2026, 10, 8, 10, 4),
            status: MessageStatus.complete,
            variantGroupId: 'g-3',
            variantIndex: 0,
            threadOrder: 2,
            isActiveVariant: true,
            parentMessageId: 'a-1-1',
          ),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      await notifier.submit(
        'forkC1',
        'who wrote it?',
        selectedText: 'Ada Lovelace wrote it',
        // messageById can see the superset (inactive variants included) but
        // mainTimelineUpTo only resolves the active timeline — submit must
        // surface the mismatch instead of silently mis-slicing.
        anchorMessageId: 'a-1-1',
      );

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.failure, isNotNull);
      expect(state.isStreaming, isFalse);
      expect(state.transcript, isEmpty);
      expect(chatService.requests, isEmpty);
      expect(saved, isEmpty);
    },
  );

  test(
    'sanitizes a dangling legacy tool-chain tail before building the fork request',
    () async {
      final chatService = _StreamingChatService(const ['fork reply']);
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        mainTimeline: [
          Message(
            id: 'lg-user-1',
            conversationId: 'c-main',
            role: MessageRole.user,
            content: 'search the web',
            createdAt: DateTime.utc(2026, 10, 8, 10, 1),
            status: MessageStatus.complete,
            variantGroupId: 'lg-turn',
            variantIndex: 0,
            threadOrder: 0,
            isActiveVariant: true,
          ),
          Message(
            id: 'lg-round-1',
            conversationId: 'c-main',
            role: MessageRole.assistant,
            content: '',
            createdAt: DateTime.utc(2026, 10, 8, 10, 2),
            status: MessageStatus.complete,
            toolCalls: [
              ToolCallData(
                id: 'call_legacy',
                toolName: 'web_search',
                arguments: {'query': 'legacy'},
                result: 'legacy result',
              ),
            ],
            variantGroupId: 'lg-turn',
            variantIndex: 0,
            threadOrder: 1,
            isActiveVariant: true,
            parentMessageId: 'lg-user-1',
          ),
          Message(
            id: 'lg-tool-1',
            conversationId: 'c-main',
            role: MessageRole.tool,
            content: 'legacy result',
            createdAt: DateTime.utc(2026, 10, 8, 10, 3),
            status: MessageStatus.complete,
            toolCallId: 'call_legacy',
            variantGroupId: 'lg-turn',
            variantIndex: 0,
            threadOrder: 1,
            isActiveVariant: true,
            parentMessageId: 'lg-round-1',
          ),
          Message(
            id: 'lg-answer',
            conversationId: 'c-main',
            role: MessageRole.assistant,
            content: 'the legacy final answer',
            createdAt: DateTime.utc(2026, 10, 8, 10, 4),
            status: MessageStatus.complete,
            variantGroupId: 'lg-turn',
            variantIndex: 1,
            threadOrder: 2,
            isActiveVariant: true,
            parentMessageId: 'lg-tool-1',
          ),
          Message(
            id: 'lg-user-2',
            conversationId: 'c-main',
            role: MessageRole.user,
            content: 'and one more thing',
            createdAt: DateTime.utc(2026, 10, 8, 10, 5),
            status: MessageStatus.complete,
            variantGroupId: 'lg-user-2',
            variantIndex: 0,
            threadOrder: 3,
            isActiveVariant: true,
            parentMessageId: 'lg-answer',
          ),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      // Anchoring on the legacy tool-chain round row: the sliced context
      // would otherwise end on assistant(tool_calls) + tool(result) with no
      // matching pair on the fork wire.
      await notifier.submit(
        'forkC1',
        'who wrote it?',
        selectedText: 'legacy result',
        anchorMessageId: 'lg-tool-1',
      );

      expect(chatService.requests, hasLength(1));
      final wire = chatService.requests.single;
      final nonSystem = wire.where((m) => m.role != MessageRole.system);
      // Trailing assistant(tool_calls) + tool rows are trimmed until the
      // main tail ends on the plain user row; the quoted fork turn follows.
      expect(
        nonSystem.map((m) => m.id).toList(),
        ['lg-user-1', wire.last.id],
      );
      expect(
        wire.any((m) => m.role == MessageRole.tool),
        isFalse,
        reason: 'a dangling tool(result) row breaks the OpenAI protocol',
      );
      expect(
        wire.any((m) => m.role == MessageRole.assistant && m.toolCalls != null),
        isFalse,
        reason: 'a dangling assistant(tool_calls) row has no tool result '
            'in the fork request',
      );

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.failure, isNull);
      expect(state.transcript, hasLength(2));
    },
  );

  test(
    'error turn is not re-finalized as complete when the stream closes after the error',
    () async {
      final chatService = _ErrorAfterPartialContentChatService();
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      await notifier.submit(
        'forkC1',
        'who wrote it?',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.isStreaming, isFalse);
      // The failed turn stays failed: status/error surfaced and the
      // failure field keeps the typed stream error.
      expect(state.failure, 'The model failed mid-stream.');
      expect(state.transcript, hasLength(2));
      expect(state.transcript.last.status, MessageStatus.error);
      expect(
        state.transcript.last.errorMessage,
        'The model failed mid-stream.',
      );
      // Partial content received before the failure is preserved instead
      // of being re-cast as a `complete` reply by onDone.
      expect(state.transcript.last.content, 'Hel');
      expect(state.transcript.last.stopReason, isNot('complete'));

      // Exactly two upserts (user + the one error row): onDone must not
      // bounce the same row through a second "complete" finalize.
      expect(saved, hasLength(2));
      expect(
        saved.where((m) => m.role == MessageRole.assistant),
        hasLength(1),
      );
      expect(saved.last.status, MessageStatus.error);
      expect(
        saved
            .where(
              (m) =>
                  m.role == MessageRole.assistant &&
                  m.status == MessageStatus.complete,
            )
            .toList(),
        isEmpty,
      );
    },
  );

  test(
    'the empty-reply failure branch emits the forensic Log bundle',
    () async {
    final chatService = _StreamingChatService(const []);
    final saved = <Message>[];
    final capture = _CapturingLogOutput();
    Log.attachOutput(capture);
    addTearDown(() => Log.attachOutput(_DiscardingLogOutput()));
    final container = await _forkTestContainer(
      chatService: chatService,
      onPersist: saved.add,
    );
    addTearDown(container.dispose);

    await container
        .read(chatProvider.notifier)
        .loadConversation(_mainConversation);
    final notifier = container.read(
      forkChatNotifierProvider('forkC1').notifier,
    );

    await notifier.submit(
      'forkC1',
      'who wrote it?',
      selectedText: 'Ada Lovelace wrote it',
      anchorMessageId: 'a-1',
    );

    // User-facing copy unchanged — the forensic trail is log-only.
    final state = container.read(forkChatNotifierProvider('forkC1'));
    expect(
      state.failure,
      'The model returned an empty reply for this fork.',
    );
    expect(state.transcript.last.status, MessageStatus.error);

    final bundle = capture.text();
    expect(bundle, contains('Fork empty reply'));
    expect(bundle, contains('fork: forkC1'));
    expect(bundle, contains('round: 0'));
    expect(bundle, contains('wireRoles: 4'));
    expect(bundle, contains('toolsSent: 0'));
    expect(bundle, contains('hadApproval: false'));
    expect(bundle, contains('elapsedMs:'));
  });

  test(
    'empty reply surfaces the failure and persists the error turn',
    () async {
    final chatService = _StreamingChatService(const []);
    final saved = <Message>[];
    final container = await _forkTestContainer(
      chatService: chatService,
      onPersist: saved.add,
    );
    addTearDown(container.dispose);

    await container
        .read(chatProvider.notifier)
        .loadConversation(_mainConversation);
    final notifier = container.read(
      forkChatNotifierProvider('forkC1').notifier,
    );

    await notifier.submit(
      'forkC1',
      'who wrote it?',
      selectedText: 'Ada Lovelace wrote it',
      anchorMessageId: 'a-1',
    );

    final state = container.read(forkChatNotifierProvider('forkC1'));
    expect(state.failure, isNotNull);
    expect(state.isStreaming, isFalse);
    expect(state.transcript.last.status, MessageStatus.error);
    expect(saved, hasLength(2));
    expect(saved.last.status, MessageStatus.error);
  });

  test('cancel() forwards to the active ChatService', () async {
    final chatService = _HangingChatService();
    final saved = <Message>[];
    final container = await _forkTestContainer(
      chatService: chatService,
      onPersist: saved.add,
    );
    addTearDown(container.dispose);

    await container
        .read(chatProvider.notifier)
        .loadConversation(_mainConversation);
    final notifier = container.read(
      forkChatNotifierProvider('forkC1').notifier,
    );

    final submitting = notifier.submit(
      'forkC1',
      'who wrote it?',
      selectedText: 'Ada Lovelace wrote it',
      anchorMessageId: 'a-1',
    );
    // Let the first delta land.
    await _drain();
    expect(
      container.read(forkChatNotifierProvider('forkC1')).isStreaming,
      isTrue,
    );

    notifier.cancel();
    await submitting;

    expect(chatService.cancelCalls, hasLength(1));
    final state = container.read(forkChatNotifierProvider('forkC1'));
    expect(state.isStreaming, isFalse);
    // Partially received content is kept in the transcript.
    expect(state.transcript.last.role, MessageRole.assistant);
    expect(state.transcript.last.content, 'Hel');
  });

  test('submit refuses ids from outside its own family slot', () async {
    final container = await _forkTestContainer(
      chatService: _StreamingChatService(const []),
      onPersist: (m) {},
    );
    addTearDown(container.dispose);

    final notifier = container.read(
      forkChatNotifierProvider('forkC1').notifier,
    );

    expect(
      () => notifier.submit(
        'other-fork',
        'why?',
        selectedText: 'text',
        anchorMessageId: 'a-1',
      ),
      throwsArgumentError,
    );
  });

  test(
    'a fresh slot seeds the persisted fork transcript without submit '
    '(restart-reopen, fix 1)',
    () async {
      final chatService = _StreamingChatService(const []);
      final saved = <Message>[];
      final forkSeed = _seededForkTurns();
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        forkSeed: forkSeed,
      );
      addTearDown(container.dispose);

      // Restart simulation: a brand-new container/slot. Reopening the fork
      // panel only runs the open hook (seeding + anchor validation) — no
      // submit.
      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.transcript, isEmpty, reason: 'seeding is async');
      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      await container
          .read(forkChatNotifierProvider('forkC1').notifier)
          .prepareForPanelOpen('a-1');

      final seeded = container.read(forkChatNotifierProvider('forkC1'));
      expect(seeded.isStreaming, isFalse);
      expect(seeded.failure, isNull);
      expect(seeded.transcript, hasLength(2));
      // Row identity is preserved: the persisted rows are shown as-is.
      expect(identical(seeded.transcript[0], forkSeed[0]), isTrue);
      expect(identical(seeded.transcript[1], forkSeed[1]), isTrue);
      expect(seeded.transcript.last.content, 'First fork reply');

      // Nothing submitted, nothing persisted again.
      expect(chatService.requests, isEmpty);
      expect(saved, isEmpty);
    },
  );

  test('seeding does not duplicate rows on the next submit (fix 1b)', () async {
    final chatService = _StreamingChatService(const ['Fork answer']);
    final saved = <Message>[];
    final forkSeed = _seededForkTurns();
    final container = await _forkTestContainer(
      chatService: chatService,
      onPersist: saved.add,
      forkSeed: forkSeed,
    );
    addTearDown(container.dispose);

    await container
        .read(chatProvider.notifier)
        .loadConversation(_mainConversation);
    // Panel-open seeding lands first; the follow-up then works on it.
    await container
        .read(forkChatNotifierProvider('forkC1').notifier)
        .prepareForPanelOpen('a-1');
    await container
        .read(forkChatNotifierProvider('forkC1').notifier)
        .submit(
      'forkC1',
      'why?',
      selectedText: 'Ada Lovelace wrote it',
      anchorMessageId: 'a-1',
    );

    final state = container.read(forkChatNotifierProvider('forkC1'));
    expect(state.transcript, hasLength(4));
    // The seeded turns keep their ids and identities — no re-load/re-put.
    expect(identical(state.transcript[0], forkSeed[0]), isTrue);
    expect(identical(state.transcript[1], forkSeed[1]), isTrue);
    expect(state.transcript[2].content, 'why?');
    expect(state.transcript[3].content, 'Fork answer');

    // Follow-up semantics: the fork transcript is non-empty, so the new
    // question passes plain (no re-quote) and rides AFTER the seeded turns.
    final wire = chatService.requests.single;
    expect(wire.last.content, 'why?');
    final nonSystem = wire.where((m) => m.role != MessageRole.system);
    expect(nonSystem.map((m) => m.id).toList(), [
      'u-1',
      'a-1',
      'fk-u-1',
      'fk-a-1',
      wire.last.id,
    ]);

    expect(saved, hasLength(2), reason: 'only the new exchange persists');
    expect(state.failure, isNull);
  });

  test(
    'a window-pressure truncation keeps the fork anchor on the wire (fix 9)',
    () async {
      final chatService = _StreamingChatService(const ['answer']);
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        mainTimeline: [
          Message(
            id: 'u-big',
            conversationId: 'c-main',
            role: MessageRole.user,
            content: 'x' * 4000,
            createdAt: DateTime.utc(2026, 10, 8, 10, 1),
            status: MessageStatus.complete,
            variantGroupId: 'g-1',
            variantIndex: 0,
            threadOrder: 0,
            isActiveVariant: true,
          ),
          Message(
            id: 'a-anchor',
            conversationId: 'c-main',
            role: MessageRole.assistant,
            // The anchor row alone busts the tiny window: newest-first
            // truncation returns an empty slice and would drop the row the
            // whole fork is anchored on.
            content: 'y' * 4000,
            createdAt: DateTime.utc(2026, 10, 8, 10, 2),
            status: MessageStatus.complete,
            variantGroupId: 'g-2',
            variantIndex: 0,
            threadOrder: 1,
            isActiveVariant: true,
            parentMessageId: 'u-big',
          ),
        ],
        params: ChatParameters.defaults().copyWith(contextLength: 100),
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );
      await notifier.submit(
        'forkC1',
        'summary please',
        selectedText: 'y',
        anchorMessageId: 'a-anchor',
      );

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.failure, isNull);
      final wire = chatService.requests.single;
      // The keep-anchor guard re-pinned the evicted anchor to the tail.
      expect(wire.any((m) => m.id == 'a-anchor'), isTrue);
      expect(wire.last.role, MessageRole.user);
      expect(wire.last.content, contains('summary please'));
    },
  );

  test(
    'a seeded empty-content assistant error row stays visible but OFF the '
    'fork wire (fix 2)',
    () async {
      final chatService = _StreamingChatService(const ['Fork answer']);
      final saved = <Message>[];
      final forkSeed = [
        _forkTurn(
          'fk-u-0',
          MessageRole.user,
          'who wrote it?',
        ),
        _forkTurn(
          'fk-a-0',
          MessageRole.assistant,
          '',
          status: MessageStatus.error,
          errorMessage: 'boom',
        ),
      ];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        forkSeed: forkSeed,
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );
      // Seeding parity: reopening through the panel hook first (there is no
      // restart here, but the hook is the only seeding path now).
      await notifier.prepareForPanelOpen('a-1');
      expect(
        container.read(forkChatNotifierProvider('forkC1')).transcript,
        hasLength(2),
      );
      await notifier.submit(
        'forkC1',
        'why?',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );

      final state = container.read(forkChatNotifierProvider('forkC1'));
      // Still visible in the panel transcript.
      expect(state.transcript, hasLength(4));
      expect(
        state.transcript.indexWhere((m) => m.id == 'fk-a-0'),
        greaterThanOrEqualTo(0),
      );
      expect(state.transcript[1].status, MessageStatus.error);

      // OFF the wire: the empty assistant error row never rides the request.
      final wire = chatService.requests.single;
      expect(wire.any((m) => m.id == 'fk-a-0'), isFalse);
      expect(wire.last.content, 'why?');
      final nonSystem = wire.where((m) => m.role != MessageRole.system);
      expect(
        nonSystem.map((m) => m.id).toList(),
        ['u-1', 'a-1', 'fk-u-0', wire.last.id],
      );
    },
  );

  test(
    'an approved fork tool round executes in-panel and the final answer lands',
    () async {
      final chatService = _ForkToolChatService([
        [
          const ChatResponse(type: ChatResponseType.message,
              content: 'Let me look that up for you.'),
          ChatResponse(
            type: ChatResponseType.toolCall,
            toolCall: cs.ToolCallData(
              tool: 'mail.send',
              arguments: {'to': 'x@example.com'},
            ),
          ),
        ],
        [const ChatResponse(type: ChatResponseType.message, content: 'ran-ok answer')],
      ]);
      final saved = <Message>[];
      final executed = <String, Map<String, dynamic>>{};
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        forkToolset: const [
          ToolDefinition(
            name: 'mail.send',
            description: 'send',
            inputSchema: {},
            providerType: ToolProviderType.mcp,
          ),
        ],
        toolRegistry: ToolRegistry(providers: [
          _FakeToolProvider(defs: const [
            ToolDefinition(
              name: 'mail.send',
              description: 'send',
              inputSchema: {},
              providerType: ToolProviderType.mcp,
            ),
          ], onExecute: (name, args) async {
            executed[name] = args;
            return const ToolExecutionResult.success('ran-ok');
          }),
        ]),
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      final submitting = notifier.submit(
        'forkC1',
        'please run it',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );
      await _drain();
      // A dialog-worthy tool surfaces as an in-panel approval chip.
      final pending =
          container.read(forkChatNotifierProvider('forkC1')).pendingApproval;
      expect(pending, isNotNull);
      expect(pending!.toolName, 'mail.send');
      expect(executed, isEmpty, reason: 'nothing runs before approval');
      unawaited(pending.approve());
      await submitting;

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.isStreaming, isFalse);
      expect(state.failure, isNull);
      expect(state.pendingApproval, isNull);
      // The approved executor ran exactly once.
      expect(executed.keys.single, 'mail.send');

      // The SECOND wire carries the round row + tool feedback row.
      expect(chatService.requests, hasLength(2));
      final secondWire = chatService.requests.last;
      final roundRow = secondWire
          .where(
            (m) => m.role == MessageRole.assistant && m.toolCalls != null,
          )
          .single;
      final feedbackRow =
          secondWire.where((m) => m.role == MessageRole.tool).single;
      expect(feedbackRow.content, 'ran-ok');
      expect(feedbackRow.toolCallId, roundRow.toolCalls!.single.id);
      expect(roundRow.toolCalls!.single.result, 'ran-ok');
      // At CALL time the second wire ends on the tool feedback row; the
      // final answer arrives by STREAMING after it.
      expect(secondWire.last.role, MessageRole.tool);
      expect(secondWire.last.content, 'ran-ok');

      // Turn rows persist into the fork conversation: user, round
      // assistant(tool_calls), tool feedback, final assistant.
      expect(saved, hasLength(4));
      expect(saved[1].role, MessageRole.assistant);
      expect(saved[1].toolCalls!.single.toolName, 'mail.send');
      expect(saved[2].role, MessageRole.tool);
      expect(saved[2].content, 'ran-ok');
      expect(saved.last.content, 'ran-ok answer');

      // The fork toolset rode the FIRST request too (the model can call).
      expect(chatService.toolsSent.first, isNotEmpty);
      expect(
        chatService.toolsSent.first!.map((d) => d.name),
        contains('mail.send'),
      );
    },
  );

  test(
    'a DENIED approval reports "denied by the user" to the model and never executes',
    () async {
      final chatService = _ForkToolChatService([
        [
          const ChatResponse(type: ChatResponseType.message, content: 'Sending…'),
          ChatResponse(
            type: ChatResponseType.toolCall,
            toolCall: cs.ToolCallData(
              tool: 'mail.send',
              arguments: {'to': 'x@example.com'},
            ),
          ),
        ],
        [const ChatResponse(type: ChatResponseType.message, content: 'moving on')],
      ]);
      final saved = <Message>[];
      var executed = 0;
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        forkToolset: const [
          ToolDefinition(
            name: 'mail.send',
            description: 'send',
            inputSchema: {},
            providerType: ToolProviderType.mcp,
          ),
        ],
        toolRegistry: ToolRegistry(providers: [
          _FakeToolProvider(defs: const [
            ToolDefinition(
              name: 'mail.send',
              description: 'send',
              inputSchema: {},
              providerType: ToolProviderType.mcp,
            ),
          ], onExecute: (_, _) async {
            executed++;
            return const ToolExecutionResult.success('ran');
          }),
        ]),
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      final submitting = notifier.submit(
        'forkC1',
        'please run it',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );
      await _drain();
      final pending =
          container.read(forkChatNotifierProvider('forkC1')).pendingApproval;
      expect(pending, isNotNull);
      unawaited(pending!.deny());
      await submitting;

      expect(executed, 0, reason: 'deny must never execute');
      final secondWire = chatService.requests.last;
      final feedbackRow =
          secondWire.where((m) => m.role == MessageRole.tool).single;
      expect(feedbackRow.content, contains('denied by the user'));
      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.failure, isNull);
      expect(state.transcript.last.content, 'moving on');
    },
  );

  test(
    'a bg.*-style call inside a fork gets the approval-dialog skip string',
    () async {
      // Fork toolsets exclude bg.*/notifications.* STRUCTURALLY, so a model
      // still emitting bg.spawn receives the not-allowed skip string rather
      // than an execution.
      final chatService = _ForkToolChatService([
        [
          ChatResponse(
            type: ChatResponseType.toolCall,
            toolCall: cs.ToolCallData(tool: 'bg.spawn', arguments: {}),
          ),
        ],
        [const ChatResponse(type: ChatResponseType.message, content: 'no spawn')],
      ]);
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        forkToolset: const [
          ToolDefinition(
            name: 'mail.send',
            description: 'send',
            inputSchema: {},
            providerType: ToolProviderType.mcp,
          ),
        ],
        toolRegistry: ToolRegistry(providers: [
          _FakeToolProvider(onExecute: (_, _) async {
            fail('bg.spawn must never execute inside a fork');
          }),
        ]),
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );
      await notifier.submit(
        'forkC1',
        'spawn something',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );

      final secondWire = chatService.requests.last;
      final feedbackRow =
          secondWire.where((m) => m.role == MessageRole.tool).single;
      expect(feedbackRow.content, contains('ERROR:'));
      expect(feedbackRow.content, contains('approval'));
      // The executor seam stayed idle and the fork ended with the answer.
      expect(
        container.read(forkChatNotifierProvider('forkC1')).transcript.last.content,
        'no spawn',
      );
    },
  );

  test('forkChatToolset drops the bg.*/notifications.* families', () {
    ToolDefinition def(String name) => ToolDefinition(
          name: name,
          description: 'test $name',
          inputSchema: const {},
          providerType: ToolProviderType.mcp,
        );
    final forkSet = forkChatToolset([
      def('bg.spawn'),
      def('bg.status'),
      def('bg.cancel'),
      def('notifications.read_recent'),
      def('mail.send'),
      def('web.search'),
      def('calc.add'),
    ]);
    expect(
      forkSet.map((d) => d.name),
      unorderedEquals(['mail.send', 'web.search', 'calc.add']),
    );
  });

  test('forkChatToolsetProvider resolves through the live registry', () async {
    ToolDefinition def(String name) => ToolDefinition(
          name: name,
          description: 'test $name',
          inputSchema: const {},
          providerType: ToolProviderType.mcp,
        );
    final container = ProviderContainer(
      overrides: [
        chatMcpConfigProvider.overrideWith(_EnabledMcpNotifier.new),
        toolRegistryProvider.overrideWith(
          (ref) => ToolRegistry(providers: [
            _FakeToolProvider(defs: [
              def('bg.spawn'),
              def('mail.send'),
            ]),
          ]),
        ),
      ],
    );
    addTearDown(container.dispose);

    final defs = await container.read(forkChatToolsetProvider.future);
    expect(defs.map((d) => d.name), ['mail.send']);
  });

  test(
    'forkChatToolsetProvider honors the MCP master switch exactly like the '
    'main chat (fix round 1)',
    () async {
      ToolDefinition def(String name) => ToolDefinition(
            name: name,
            description: 'test $name',
            inputSchema: const {},
            providerType: ToolProviderType.mcp,
          );
      final familyDefs = [
        def('web.search'),
        def('terminal.run'),
        def('mail.send'),
      ];
      ToolRegistry fakeRegistry() => ToolRegistry(providers: [
            _FakeToolProvider(defs: familyDefs),
          ]);

      // Master OFF: EMPTY toolset even with every per-family toggle on —
      // parity with the main send path (`mcpConfig.enabled ? list : const []`).
      final masterOff = ProviderContainer(
        overrides: [
          chatMcpConfigProvider.overrideWith(_DisabledMcpNotifier.new),
          settingsProvider.overrideWith(_ToggleAllOnSettingsNotifier.new),
          toolRegistryProvider.overrideWith((ref) => fakeRegistry()),
        ],
      );
      addTearDown(masterOff.dispose);
      expect(await masterOff.read(forkChatToolsetProvider.future), isEmpty);

      // Master ON: the filtered live registry list flows through.
      final masterOn = ProviderContainer(
        overrides: [
          chatMcpConfigProvider.overrideWith(_EnabledMcpNotifier.new),
          settingsProvider.overrideWith(_ToggleAllOnSettingsNotifier.new),
          toolRegistryProvider.overrideWith((ref) => fakeRegistry()),
        ],
      );
      addTearDown(masterOn.dispose);
      final defs = await masterOn.read(forkChatToolsetProvider.future);
      expect(
        defs.map((d) => d.name),
        unorderedEquals(['web.search', 'terminal.run', 'mail.send']),
      );
    },
  );

  test(
    'cancel while a chip is pending ends the tool loop: no second '
    'generation fires and no chip re-raises (fix round 1)',
    () async {
      final chatService = _ForkToolChatService([
        [
          const ChatResponse(
              type: ChatResponseType.message, content: 'Sending…'),
          ChatResponse(
            type: ChatResponseType.toolCall,
            toolCall: cs.ToolCallData(
              tool: 'mail.send',
              arguments: {'to': 'x@example.com'},
            ),
          ),
        ],
        // The pre-fix bug fired this generation behind the cancelled
        // exchange; with the guard the service must NEVER receive it.
        [
          const ChatResponse(
              type: ChatResponseType.message, content: 'should not stream'),
        ],
      ]);
      final saved = <Message>[];
      var executed = 0;
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
        forkToolset: const [
          ToolDefinition(
            name: 'mail.send',
            description: 'send',
            inputSchema: {},
            providerType: ToolProviderType.mcp,
          ),
        ],
        toolRegistry: ToolRegistry(providers: [
          _FakeToolProvider(defs: const [
            ToolDefinition(
              name: 'mail.send',
              description: 'send',
              inputSchema: {},
              providerType: ToolProviderType.mcp,
            ),
          ], onExecute: (_, _) async {
            executed++;
            return const ToolExecutionResult.success('ran');
          }),
        ]),
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      final submitting = notifier.submit(
        'forkC1',
        'please run it',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );
      await _drain();
      expect(
        container.read(forkChatNotifierProvider('forkC1')).pendingApproval,
        isNotNull,
      );

      // Cancel mid-chip: the chip settles as a denial, the round completes
      // with its feedback row — and the EXCHANGE finalizes there.
      notifier.cancel();
      await submitting;

      // The key pin: the fake service recorded NO second generation.
      expect(chatService.requests, hasLength(1));
      expect(executed, 0, reason: 'a cancelled round never executes');
      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.isStreaming, isFalse);
      expect(state.pendingApproval, isNull, reason: 'no chip leak');
      expect(state.failure, isNull);
      // The current exchange content finalizes once: the round row keeps
      // its tool call and stops as 'cancelled' (no phantom final answer).
      final roundRow = state.transcript
          .where((m) => m.role == MessageRole.assistant && m.toolCalls != null)
          .single;
      expect(roundRow.stopReason, 'cancelled');
      expect(roundRow.toolCalls!.single.toolName, 'mail.send');
      expect(
        state.transcript
            .where((m) => m.role == MessageRole.tool)
            .map((m) => m.content),
        contains(contains('denied by the user')),
      );
      expect(
        state.transcript.map((m) => m.content),
        isNot(contains('should not stream')),
      );
      // Persisted: user + ONE round row + tool feedback (no final answer
      // row). The orphaned finalize re-upserts the round row's own id —
      // idempotent, one finalized row per turn.
      expect(
        saved
            .where((m) => m.role == MessageRole.assistant)
            .map((m) => m.id)
            .toSet(),
        hasLength(1),
      );
    },
  );

  test(
    'a THROWING stream finalizes once as an error turn and settles — '
    'submit returns (fix round 1)',
    () async {
      final chatService = _ThrowingChatService();
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      final submitting = notifier.submit(
        'forkC1',
        'who wrote it?',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );
      await _drain();
      // Partial content is already on the row when the transport dies.
      expect(
        container.read(forkChatNotifierProvider('forkC1')).transcript.last
            .content,
        'Hel',
      );
      chatService.failStream(Exception('transport died'));

      // MUST return: pre-fix the throw escaped runRound with the settle
      // never completing (submit never finished; cancelAndSettle would
      // deadlock forever).
      await submitting;

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.isStreaming, isFalse);
      expect(state.failure, contains('transport died'));
      expect(state.transcript, hasLength(2));
      expect(state.transcript.last.role, MessageRole.assistant);
      expect(state.transcript.last.status, MessageStatus.error);
      expect(state.transcript.last.errorMessage, contains('transport died'));
      // Partial content preserved through the error finalize.
      expect(state.transcript.last.content, 'Hel');
      // Exactly ONE assistant persist (upsert) — no done re-finalization.
      expect(
        saved.where((m) => m.role == MessageRole.assistant),
        hasLength(1),
      );
      expect(saved.last.status, MessageStatus.error);
      expect(chatService.requests, hasLength(1));
    },
  );

  test(
    'cancelAndSettle does not deadlock when the stream throws instead of '
    'yielding an error event (fix round 1)',
    () async {
      final chatService = _ThrowingChatService();
      final saved = <Message>[];
      final container = await _forkTestContainer(
        chatService: chatService,
        onPersist: saved.add,
      );
      addTearDown(container.dispose);

      await container
          .read(chatProvider.notifier)
          .loadConversation(_mainConversation);
      final notifier = container.read(
        forkChatNotifierProvider('forkC1').notifier,
      );

      final submitting = notifier.submit(
        'forkC1',
        'who wrote it?',
        selectedText: 'Ada Lovelace wrote it',
        anchorMessageId: 'a-1',
      );
      await _drain();
      chatService.failStream(Exception('io exploded mid-exchange'));
      // The settle completer the throw bypassed must complete — awaiting
      // it here would hang the suite on the pre-fix code.
      await notifier.cancelAndSettle();
      await submitting;

      final state = container.read(forkChatNotifierProvider('forkC1'));
      expect(state.isStreaming, isFalse);
      expect(state.failure, contains('io exploded'));
      expect(state.transcript.last.status, MessageStatus.error);
    },
  );
}

List<Message> _seededForkTurns() {
  return [
    _forkTurn('fk-u-1', MessageRole.user, 'Selected: "Ada Lovelace" who?'),
    _forkTurn('fk-a-1', MessageRole.assistant, 'First fork reply'),
  ];
}

Message _forkTurn(
  String id,
  MessageRole role,
  String content, {
  MessageStatus status = MessageStatus.complete,
  String? errorMessage,
}) {
  return Message(
    id: id,
    conversationId: 'forkC1',
    role: role,
    content: content,
    createdAt: DateTime.utc(2026, 10, 8, 9),
    status: status,
    errorMessage: errorMessage,
  );
}

Future<void> _drain([int iterations = 60]) async {
  for (var i = 0; i < iterations; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

final _remoteServer = Server(
  id: 'remote',
  name: 'Remote',
  type: ServerType.ollama,
  host: '127.0.0.1',
  port: 11434,
  createdAt: DateTime.utc(2026, 10, 5),
  lastConnectedAt: DateTime.utc(2026, 10, 5),
  status: ConnectionStatus.connected,
);

final _mainConversation = Conversation(
  id: 'c-main',
  title: 'Main chat',
  createdAt: DateTime.utc(2026, 10, 8, 10),
  updatedAt: DateTime.utc(2026, 10, 8, 10),
  // Explicit choice: these fixtures assert the tool-less fork path. A chat
  // with no stored choice follows the app default (now enabled).
  mcpEnabled: false,
);

List<Message> _defaultMainTimeline() {
  final u1 = Message(
    id: 'u-1',
    conversationId: 'c-main',
    role: MessageRole.user,
    content: 'who?',
    createdAt: DateTime.utc(2026, 10, 8, 10, 1),
    status: MessageStatus.complete,
    variantGroupId: 'g-1',
    variantIndex: 0,
    threadOrder: 0,
    isActiveVariant: true,
  );
  final a1 = Message(
    id: 'a-1',
    conversationId: 'c-main',
    role: MessageRole.assistant,
    content: 'Ada Lovelace wrote it',
    createdAt: DateTime.utc(2026, 10, 8, 10, 2),
    status: MessageStatus.complete,
    variantGroupId: 'g-2',
    variantIndex: 0,
    threadOrder: 1,
    isActiveVariant: true,
    parentMessageId: 'u-1',
  );
  return [u1, a1];
}

/// Log capture for the forensic-bundle test: [Log.attachOutput] is the
/// AppLogger's test hook — the printer's rendered lines flow through
/// [output]; bundles are matched by their marker tokens.
class _CapturingLogOutput extends LogOutput {
  final List<String> captured = [];

  @override
  void output(OutputEvent event) {
    captured.addAll(event.lines);
  }

  /// Whole-test capture as one string: marker tokens survive printer
  /// wrapping (word-boundary breaks).
  String text() => captured.join('\n');
}

/// Post-test teardown replacement so the capturing output never leaks into
/// sibling tests.
class _DiscardingLogOutput extends LogOutput {
  @override
  void output(OutputEvent event) {}
}

Future<ProviderContainer> _forkTestContainer({
  required ChatService chatService,
  required void Function(Message) onPersist,
  List<Message>? mainTimeline,
  List<Message>? forkSeed,
  ChatParameters? params,
  List<ToolDefinition>? forkToolset,
  ToolRegistry? toolRegistry,
}) async {
  SharedPreferences.setMockInitialValues({});
  return ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(
        await SharedPreferences.getInstance(),
      ),
      activeChatTargetProvider.overrideWithValue(
        ActiveChatTarget(
          server: _remoteServer,
          selectedModel: null,
          effectiveModelId: 'model',
          modelLabel: 'Model',
        ),
      ),
      chatParamsProvider.overrideWithValue(
        params ?? ChatParameters.defaults(),
      ),
      chatMcpConfigProvider.overrideWith(_DisabledMcpNotifier.new),
      chatBackgroundServiceProvider.overrideWithValue(
        _TestChatBackgroundService(),
      ),
      settingsProvider.overrideWith(_TestSettingsNotifier.new),
      voiceModeProvider.overrideWith(_IdleVoiceModeNotifier.new),
      conv.conversationsProvider.overrideWith(_TestConversationsNotifier.new),
      onDeviceEngineProvider.overrideWith(_EmptyEngineNotifier.new),
      chatServiceFactoryProvider.overrideWithValue((_) => chatService),
      chatProvider.overrideWith(
        () => _MainTimelineChatNotifier(
          seed: mainTimeline ?? _defaultMainTimeline(),
        ),
      ),
      forkChatNotifierProvider.overrideWith2(
        (forkConversationId) => _SandboxForkChatNotifier(
          onPersist: onPersist,
          forkConversationId: forkConversationId,
          seedTurns: forkSeed ?? const [],
        ),
      ),
      if (forkToolset != null)
        forkChatToolsetProvider.overrideWith(
          (ref) async => List.of(forkToolset),
        ),
      if (toolRegistry != null)
        toolRegistryProvider.overrideWith((ref) => toolRegistry),
    ],
  );
}

// Fork conversation rows come back from the persistence hook — the host
// unit-test toolchain cannot load libobjectbox.so, mirroring how
// ChatNotifier tests fake loadConversation. [seedTurns] simulates rows a
// restart-reopened fork loads from disk (final-review fix 1).
class _SandboxForkChatNotifier extends ForkChatNotifier {
  _SandboxForkChatNotifier({
    required this.onPersist,
    this.seedTurns = const [],
    super.forkConversationId = '',
  });

  final void Function(Message message) onPersist;
  final List<Message> seedTurns;

  @override
  Future<List<Message>> loadForkMessages(String forkConversationId) =>
      Future.value(List.of(seedTurns));

  @override
  Future<void> persistMessage(Message message) => Future.sync(() {
        onPersist(message);
      });
}

class _MainTimelineChatNotifier extends ChatNotifier {
  _MainTimelineChatNotifier({required this.seed});

  final List<Message> seed;

  @override
  ChatState build() => const ChatState();

  @override
  Future<List<Message>> loadConversationMessages(String conversationId) async =>
      List.of(seed);

  @override
  Future<void> persistMessage(Message message) async {}
}

class _TestConversationsNotifier extends conv.ConversationsNotifier {
  @override
  Future<List<Conversation>> build() async => [_mainConversation];

  @override
  Future<void> syncConversationStats(
    String id, {
    required int messageCount,
    required int characterCount,
    String? preview,
  }) async {}

  @override
  Future<void> updateTokenCount(String id, int totalTokenCount) async {}
}

class _DisabledMcpNotifier extends ChatMcpConfigNotifier {
  @override
  ChatMcpConfig build() => const ChatMcpConfig(enabled: false);
}

class _EnabledMcpNotifier extends ChatMcpConfigNotifier {
  @override
  ChatMcpConfig build() => const ChatMcpConfig(enabled: true);
}

/// Every per-family tool toggle ON — the master switch must still gate the
/// fork toolset (fix round 1 parity with the main chat's master switch).
class _ToggleAllOnSettingsNotifier extends SettingsNotifier {
  @override
  AppSettings build() => AppSettings(
    resumeLastChat: false,
    autoGenerateTitle: false,
    showSystemMessages: true,
    webToolsEnabled: true,
    terminalToolsEnabled: true,
    deviceToolsEnabled: true,
    skillsEnabled: true,
    backgroundTasksEnabled: true,
    notificationToolsEnabled: true,
  );
}

class _TestChatBackgroundService extends ChatBackgroundService {
  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}

class _TestSettingsNotifier extends SettingsNotifier {
  @override
  AppSettings build() => AppSettings(
    resumeLastChat: false,
    autoGenerateTitle: false,
    showSystemMessages: true,
    // These cases drive the in-panel approval chip, which only exists with
    // the global auto-approve toggle off.
    autoApproveAllTools: false,
  );
}

class _IdleVoiceModeNotifier extends VoiceModeNotifier {
  @override
  VoiceModeState build() => const VoiceModeState();
}

class _EmptyEngineNotifier extends OnDeviceEngineNotifier {
  @override
  OnDeviceEngineState build() => const OnDeviceEngineState();
}

class _StreamingChatService implements ChatService {
  _StreamingChatService(this.chunks);

  final List<String> chunks;
  final List<List<Message>> requests = [];

  @override
  Stream<ChatResponse> sendMessage({
    required Server server,
    required String modelId,
    required List<Message> messages,
    required ChatParameters params,
    List<McpIntegration>? integrations,
    List<ToolDefinition>? tools,
    bool continueGeneration = false,
  }) async* {
    requests.add(messages);
    for (final chunk in chunks) {
      yield ChatResponse(type: ChatResponseType.message, content: chunk);
    }
    yield const ChatResponse(type: ChatResponseType.done);
  }

  @override
  void cancelStream() {}
}

/// ChatService whose stream body THROWS (as opposed to yielding an
/// error-data event): StreamQueue.next rethrows — pre-fix round 1 this
/// escaped the consumption loop with the settle never completing.
class _ThrowingChatService implements ChatService {
  final List<List<Message>> requests = [];
  StreamController<ChatResponse>? _controller;

  /// Pushes the thrown error through the stream then closes it.
  void failStream(Object error) {
    final controller = _controller;
    controller?.addError(error);
    unawaited(controller?.close());
  }

  @override
  Stream<ChatResponse> sendMessage({
    required Server server,
    required String modelId,
    required List<Message> messages,
    required ChatParameters params,
    List<McpIntegration>? integrations,
    List<ToolDefinition>? tools,
    bool continueGeneration = false,
  }) {
    requests.add(messages);
    final controller = StreamController<ChatResponse>();
    _controller = controller;
    controller.add(
      const ChatResponse(type: ChatResponseType.message, content: 'Hel'),
    );
    return controller.stream;
  }

  @override
  void cancelStream() {
    unawaited(_controller?.close());
  }
}

/// Mirrors the real services' mid-stream failure shape: partial message
/// content, then the error as a `data` event, then the stream simply
/// closes (yield + return) — no explicit `done` event. Without the
/// error-finalize guard, onDone re-finalizes the row as `complete`.
class _ErrorAfterPartialContentChatService implements ChatService {
  final List<List<Message>> requests = [];

  @override
  Stream<ChatResponse> sendMessage({
    required Server server,
    required String modelId,
    required List<Message> messages,
    required ChatParameters params,
    List<McpIntegration>? integrations,
    List<ToolDefinition>? tools,
    bool continueGeneration = false,
  }) async* {
    requests.add(messages);
    yield const ChatResponse(type: ChatResponseType.message, content: 'Hel');
    yield const ChatResponse(
      type: ChatResponseType.error,
      content: 'The model failed mid-stream.',
    );
  }

  @override
  void cancelStream() {}
}

/// Never closes on its own; [cancelStream] must be the closer.
class _HangingChatService implements ChatService {
  final List<String> cancelCalls = [];
  StreamController<ChatResponse>? _controller;

  @override
  Stream<ChatResponse> sendMessage({
    required Server server,
    required String modelId,
    required List<Message> messages,
    required ChatParameters params,
    List<McpIntegration>? integrations,
    List<ToolDefinition>? tools,
    bool continueGeneration = false,
  }) {
    _controller = StreamController<ChatResponse>();
    _controller!.add(
      const ChatResponse(type: ChatResponseType.message, content: 'Hel'),
    );
    return _controller!.stream;
  }

  @override
  void cancelStream() {
    cancelCalls.add('cancel');
    unawaited(_controller?.close());
  }
}

/// Scripted per-call ChatService for the fork tool loop: one script entry
/// per sendMessage call (responses streamed out, stream closes); records
/// every request wire AND the tool definitions handed to it.
class _ForkToolChatService implements ChatService {
  _ForkToolChatService(List<List<ChatResponse>> script) : _script = script;

  final List<List<ChatResponse>> _script;
  final List<List<Message>> requests = [];
  final List<List<ToolDefinition>?> toolsSent = [];
  int _callIndex = 0;

  @override
  Stream<ChatResponse> sendMessage({
    required Server server,
    required String modelId,
    required List<Message> messages,
    required ChatParameters params,
    List<McpIntegration>? integrations,
    List<ToolDefinition>? tools,
    bool continueGeneration = false,
  }) async* {
    final index = _callIndex < _script.length ? _callIndex++ : _script.length - 1;
    requests.add(messages);
    toolsSent.add(tools);
    yield* Stream.fromIterable(_script[index]);
  }

  @override
  void cancelStream() {}
}

/// In-memory ToolProvider standing in for the real local/MCP registry —
/// the fake disk-free seam the tests use to drive tool executions.
class _FakeToolProvider implements ToolProvider {
  _FakeToolProvider({this.defs = const [], this.onExecute});

  final List<ToolDefinition> defs;
  final Future<ToolExecutionResult> Function(
    String name,
    Map<String, dynamic> args,
  )? onExecute;

  @override
  Future<List<ToolDefinition>> listTools() async => List.of(defs);

  @override
  Future<ToolExecutionResult> execute(
    String name,
    Map<String, dynamic> args,
  ) {
    return onExecute?.call(name, args) ??
        Future.value(const ToolExecutionResult.success(''));
  }
}
