import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:localmind/core/logger/app_logger.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/core/providers/review_prompt_providers.dart';
import 'package:localmind/core/providers/service_providers.dart';
import 'package:localmind/core/providers/chat_background_service_provider.dart';
import 'package:localmind/core/providers/storage_providers.dart';
import 'package:localmind/core/services/app_haptics.dart';
import 'package:localmind/core/services/message_save_service.dart';
import 'package:localmind/core/storage/entities.dart';
import 'package:localmind/core/utils/uuid.dart';
import 'package:localmind/features/conversations/data/models/conversation.dart';
import 'package:localmind/features/conversations/providers/conversation_providers.dart'
    as conv;
import 'package:localmind/features/models/data/models/model_info.dart';
import 'package:localmind/features/on_device/providers/on_device_providers.dart';
import 'package:localmind/features/personas/providers/personas_providers.dart';
import 'package:localmind/features/personas/utils/persona_prompt_utils.dart';
import 'package:localmind/features/skills/data/skills_provider.dart';
import 'package:localmind/features/memories/data/memory_context_section.dart';
import 'package:localmind/features/memories/providers/memory_providers.dart';
import 'package:localmind/features/memories/providers/memory_retrieval_providers.dart';
import 'package:localmind/features/skills/data/skills_store.dart'
    show buildSkillsSystemSection;
import 'package:localmind/features/servers/data/models/server.dart';
import 'package:localmind/features/servers/providers/server_providers.dart';
import 'package:localmind/objectbox.g.dart';
import '../data/chat_service.dart';
import '../data/context_compactor.dart';
import '../data/context_window.dart';
import '../data/tool_approval_notifier.dart';
import '../data/tool_approval_policy.dart';
import '../../mcp/data/device_mcp_server.dart' show parseScreenshotAttachPath;
import '../data/mcp_server_manager.dart' show webMcpServerUrl;
import '../data/models/chat_parameters.dart';
import '../data/models/message.dart' hide ToolCallData;
import '../data/models/message.dart' as msg_model show ToolCallData;
import '../data/chat_completion_notifier.dart';
import '../data/title_generation_service.dart';
import '../data/tool_budget.dart';
import '../data/tools/tool_definition.dart';
import '../data/tools/tool_event.dart';
import '../data/tools/tool_execution_loop.dart';
import '../data/tools/adapters/tool_transport_adapter.dart' show ParsedToolCall;
import '../utils/attachment_helpers.dart';
import 'chat_mcp_providers.dart';
import 'chat_origin_provider.dart';
import 'chat_params_providers.dart';
import 'chat_reasoning_providers.dart';
import 'chat_service_providers.dart';
import 'generation_session.dart';
import 'message_selection_provider.dart';
import 'model_selection_providers.dart';
import '../../mcp/data/terminal_mcp_server.dart';

import 'tooling_providers.dart';
import '../utils/message_variants.dart';
import '../../tts/providers/tts_providers.dart';
import '../../stt/providers/stt_providers.dart' as stt;
import '../../voice_mode/providers/voice_mode_provider.dart';

class PendingToolApproval {
  final String id;
  final String conversationId;
  final ParsedToolCall toolCall;
  final Completer<ToolApprovalDecision> completer;

  PendingToolApproval({
    required this.id,
    required this.conversationId,
    required this.toolCall,
    required this.completer,
  });
}

/// What one turn's collected tool calls led to, shared by the first-turn
/// send and multi-hop continuation streams. `finalMessage` is the finalized
/// assistant message with the executed tool events merged in; when
/// `followUpStarted` is true the follow-up stream owns the rest of the chain
/// and the caller must bail out of its own post-stream bookkeeping.
class CollectedToolCallsOutcome {
  const CollectedToolCallsOutcome({
    required this.finalMessage,
    required this.followUpStarted,
  });

  final Message finalMessage;
  final bool followUpStarted;
}

class ChatState {
  final List<Message> messages;
  final List<Message> allMessages;
  final bool isStreaming;

  /// True while older turns are being summarized to fit the context window.
  /// The composer is frozen for the duration: no sends, edits or tool actions.
  final bool isCompacting;
  final bool isLoading;
  final String? errorMessage;
  final Message? streamingMessage;
  final PendingToolApproval? pendingToolApproval;
  final bool isTemporary;

  const ChatState({
    this.messages = const [],
    this.allMessages = const [],
    this.isStreaming = false,
    this.isCompacting = false,
    this.isLoading = false,
    this.errorMessage,
    this.streamingMessage,
    this.pendingToolApproval,
    this.isTemporary = false,
  });

  ChatState copyWith({
    List<Message>? messages,
    List<Message>? allMessages,
    bool? isStreaming,
    bool? isCompacting,
    bool? isLoading,
    String? errorMessage,
    Message? streamingMessage,
    PendingToolApproval? pendingToolApproval,
    bool? isTemporary,
    bool clearError = false,
    bool clearStreaming = false,
    bool clearPendingApproval = false,
  }) {
    return ChatState(
      messages: messages ?? this.messages,
      allMessages: allMessages ?? this.allMessages,
      isStreaming: isStreaming ?? this.isStreaming,
      isCompacting: isCompacting ?? this.isCompacting,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      streamingMessage: clearStreaming
          ? null
          : (streamingMessage ?? this.streamingMessage),
      pendingToolApproval: clearPendingApproval
          ? null
          : (pendingToolApproval ?? this.pendingToolApproval),
      isTemporary: isTemporary ?? this.isTemporary,
    );
  }
}

final chatProvider = NotifierProvider<ChatNotifier, ChatState>(() {
  return ChatNotifier();
});

class ChatNotifier extends Notifier<ChatState> {
  ChatNotifier({this.resumeLastChat = true});

  /// Whether [build] may restore the last active conversation from the previous
  /// session. Floating desktop windows pass `false`: each window loads the
  /// conversation it was opened for instead of racing the global resume, and it
  /// never takes over the app-wide "last active chat" persistence.
  final bool resumeLastChat;

  MessageSaveService? _saveService;
  PendingToolApproval? _pendingToolApproval;
  Timer? _approvalActionPoll;
  final Set<String> _titleGenerationsInFlight = <String>{};
  final Map<String, Future<void>> _titleGenerationFutures =
      <String, Future<void>>{};
  bool _pendingTemporaryChat = false;
  String? _currentConversationId;
  String? _ephemeralConversationId;
  bool _attemptedResume = false;
  static const _lastActiveConversationKey = 'lastActiveConversationId';
  bool _useFreshConversationSystemPrompt = false;
  bool _isRegenerating = false;
  String? _freshConversationSystemPrompt;

  /// In-flight replies keyed by conversation id (insertion order = start
  /// order). Remote replies run concurrently, one per conversation; at most
  /// one on-device reply exists at a time.
  final Map<String, GenerationSession> _sessions = {};
  bool _backgroundServiceRunning = false;

  String? get _activeConversationId =>
      _currentConversationId ?? _ephemeralConversationId;

  bool get _isInMemoryChat => state.isTemporary;

  /// Reply generating for the open chat, if any.
  GenerationSession? get _activeSession {
    final id = _activeConversationId;
    return id == null ? null : _sessions[id];
  }

  /// Conversations other than the open chat whose reply is still generating.
  Set<String> get generatingElsewhereIds => {
    for (final id in _sessions.keys)
      if (id != _activeConversationId) id,
  };

  /// Registers the reply that is about to stream into [conversationId]. A
  /// previous session for the same chat (a tool-call follow-up) is replaced.
  GenerationSession _beginSession(
    String conversationId,
    Server server,
    ChatService chatService,
  ) {
    final previous = _sessions[conversationId];
    final session = GenerationSession(
      conversationId: conversationId,
      server: server,
      chatService: chatService,
      persisted: previous?.persisted ?? !_isInMemoryChat,
    );
    _sessions[conversationId] = session;
    if (previous != null) unawaited(previous.detach());
    _publishGenerations();
    return session;
  }

  /// Marks [session] finished. A session that was already replaced by a newer
  /// one for the same chat is left alone.
  void _endSession(GenerationSession session) {
    session.cancelUiTimer();
    if (identical(_sessions[session.conversationId], session)) {
      _sessions.remove(session.conversationId);
    }
    _publishGenerations();
  }

  /// Pushes the running replies to the UI providers and keeps the Android
  /// foreground service / wakelock alive until the last reply finishes.
  void _publishGenerations() {
    if (!ref.mounted) return;
    ref.read(activeGenerationsProvider.notifier).set({
      for (final s in _sessions.values)
        s.conversationId: ActiveGeneration(
          conversationId: s.conversationId,
          isOnDevice: s.isOnDevice,
        ),
    });
    final activeId = _activeConversationId;
    ref
        .read(isStreamingProvider.notifier)
        .setStreaming(activeId != null && _sessions.containsKey(activeId));

    final shouldRun = _sessions.isNotEmpty;
    if (shouldRun != _backgroundServiceRunning) {
      _backgroundServiceRunning = shouldRun;
      final service = ref.read(chatBackgroundServiceProvider);
      unawaited(shouldRun ? service.start() : service.stop());
    }
  }

  /// Whether the open chat's reply may keep streaming after the user leaves
  /// it. Temporary chats aren't persisted, tool approvals need the chat on
  /// screen, and voice mode drives its own turn-taking.
  bool _canContinueInBackground() {
    if (!state.isStreaming || _isInMemoryChat) return false;
    if (_activeSession == null) return false;
    // MCP/tool approvals do NOT block background continuation: the approval
    // notification keeps the turn alive while the user is elsewhere.
    return ref.read(voiceModeProvider).phase == VoiceModePhase.idle;
  }

  /// The on-device engine serves one reply at a time. Returns true (and
  /// explains why) when the active server is on-device and another chat's
  /// on-device reply is still running. Remote servers are never blocked.
  bool _blockIfOnDeviceBusy() {
    final server = ref.read(activeChatTargetProvider).server;
    if (server == null || !server.isOnDevice) return false;
    final busy = _sessions.values.any(
      (s) => s.isOnDevice && s.conversationId != _activeConversationId,
    );
    if (!busy) return false;
    state = state.copyWith(errorMessage: onDeviceBusyMessage);
    return true;
  }

  /// Cancels the reply generating for [conversationId], if any. Used before
  /// deleting a conversation that may be streaming in the background.
  Future<void> cancelGenerationFor(String conversationId) async {
    final session = _sessions[conversationId];
    if (session == null) return;
    await session.detach();
    if (!ref.mounted) return;
    session.chatService.cancelStream();
    session.latestMessage = null;
    _endSession(session);
    if (_activeConversationId == conversationId) {
      state = state.copyWith(isStreaming: false, clearStreaming: true);
    }
  }

  /// Cancels every running reply (for example before wiping all chats).
  Future<void> cancelAllGenerations() async {
    for (final id in _sessions.keys.toList()) {
      await cancelGenerationFor(id);
    }
  }

  Message _finalizeStreamMessage(
    Message msg, {
    String? stopReason,
    GenerationSession? session,
  }) {
    final effectiveStats = session?.stats;
    final effectiveStart = session?.startTime;
    final effectiveFirstToken = session?.firstTokenTime;
    final now = DateTime.now();

    int? ttftMs;
    if (effectiveFirstToken != null && effectiveStart != null) {
      ttftMs = effectiveFirstToken.difference(effectiveStart).inMilliseconds;
    } else if (effectiveStats?.timeToFirstTokenSeconds != null) {
      ttftMs = (effectiveStats!.timeToFirstTokenSeconds! * 1000).round();
    }

    int? genMs;
    if (effectiveStart != null) {
      genMs = now.difference(effectiveStart).inMilliseconds;
    }

    double? tps = effectiveStats?.tokensPerSecond;
    final outputTokens = effectiveStats?.totalOutputTokens;
    if (tps == null && outputTokens != null && genMs != null && genMs > 0) {
      tps = outputTokens / (genMs / 1000);
    }

    return msg.copyWith(
      tokenCount: outputTokens ?? msg.tokenCount,
      inputTokenCount: effectiveStats?.inputTokens ?? msg.inputTokenCount,
      tokensPerSecond: tps ?? msg.tokensPerSecond,
      generationTimeMs: genMs ?? msg.generationTimeMs,
      ttftMs: ttftMs ?? msg.ttftMs,
      stopReason: stopReason ?? msg.stopReason,
    );
  }

  /// Updates the conversation's total token count from the most recent
  /// assistant message's own end-of-stream stats (`inputTokenCount` +
  /// `tokenCount`, populated from the server's real usage/stats payload) —
  /// this is exactly the size of the context window the model saw on its
  /// last turn, so it doubles as an accurate "context used" figure without
  /// ever issuing an extra request just to count tokens.
  void _recomputeConversationTotal(
    String conversationId, {
    List<Message>? messages,
  }) {
    final timeline = messages ?? state.messages;
    final lastWithStats = timeline.reversed
        .where(
          (m) =>
              m.role == MessageRole.assistant &&
              (m.inputTokenCount != null || m.tokenCount != null),
        )
        .firstOrNull;
    final total = lastWithStats == null
        ? 0
        : (lastWithStats.inputTokenCount ?? 0) +
              (lastWithStats.tokenCount ?? 0);
    unawaited(
      ref
          .read(conv.conversationsProvider.notifier)
          .updateTokenCount(conversationId, total),
    );
  }

  /// Syncs the history-list preview/message-count/char-count/token-total
  /// for [conversationId] after a generation finishes. Generation runs in
  /// the background even after the user switches to a different
  /// conversation, so this must never assume `state.messages` belongs to
  /// [conversationId] — when it isn't the conversation currently on screen,
  /// the active timeline is re-read from the database instead. Without
  /// this, a background reply could overwrite the *foreground* conversation's
  /// history preview with its own content.
  Future<void> _syncConversationStatsAfterGeneration(
    String conversationId,
    Message finalMessage, {
    required bool isCurrentContext,
  }) async {
    if (!ref.mounted) return;
    final timeline = isCurrentContext
        ? state.messages
        : MessageVariants.resolveActiveTimeline(
            await loadConversationMessages(conversationId),
          );

    if (!ref.mounted) return;
    final preview = finalMessage.content.length > 100
        ? '${finalMessage.content.substring(0, 100)}...'
        : finalMessage.content;
    final totalChars = timeline.fold<int>(
      0,
      (sum, message) => sum + message.content.length,
    );

    await ref
        .read(conv.conversationsProvider.notifier)
        .syncConversationStats(
          conversationId,
          messageCount: timeline.length,
          characterCount: totalChars,
          preview: preview,
        );
    if (!ref.mounted) return;
    _recomputeConversationTotal(conversationId, messages: timeline);
    _maybeAutoExtractMemories(
      conversationId: conversationId,
      timeline: timeline,
    );
    _maybeNotifyReplyCompletion(conversationId, finalMessage);

    final lastUserMessage = timeline
        .where((m) => m.role == MessageRole.user)
        .firstOrNull;
    if (lastUserMessage != null) {
      // Also covers a first reply that finished in the background (#94).
      _maybeAutoGenerateTitleAfterFirstReply(
        conversationId: conversationId,
        timeline: timeline,
      );
    }
  }

  void approveTool(bool approved) {
    final pending = _pendingToolApproval;
    if (pending != null) {
      approveToolDecision(
        pending.id,
        approved ? ToolApprovalDecision.once : ToolApprovalDecision.deny,
      );
    }
  }

  void _startApprovalActionPoll(String approvalId) {
    _approvalActionPoll?.cancel();
    _approvalActionPoll = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) async {
        final prefs = ref.read(sharedPreferencesProvider);
        final raw = prefs.getString(toolApprovalActionKey);
        if (raw == null) return;
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          if (map['approvalId'] != approvalId) return;
          await prefs.remove(toolApprovalActionKey);
          final action = map['action'];
          final decision = action == 'approve'
              ? ToolApprovalDecision.once
              : action == 'deny'
              ? ToolApprovalDecision.deny
              : null;
          if (decision != null) approveToolDecision(approvalId, decision);
        } catch (_) {
          // Ignore malformed handoff; the dialog remains the fallback.
        }
      },
    );
  }

  /// Approves whichever tool approval is currently pending, regardless of the id
  /// carried by a notification action. Android can deliver an action through the
  /// launch-details path without the payload; the pending completer is still the
  /// authority in the live app.
  void approveCurrentTool(ToolApprovalDecision decision) {
    final pending = _pendingToolApproval;
    if (pending != null) {
      approveToolDecision(pending.id, decision);
    }
  }

  void approveToolDecision(
    String approvalId,
    ToolApprovalDecision decision,
  ) {
    final pending = _pendingToolApproval;
    if (pending == null ||
        pending.id != approvalId ||
        pending.completer.isCompleted) {
      return;
    }
    _pendingToolApproval = null;
    _approvalActionPoll?.cancel();
    _approvalActionPoll = null;
    if (ref.mounted) {
      state = state.copyWith(clearPendingApproval: true);
    }
    unawaited(
      ref
          .read(toolApprovalPolicyProvider)
          .remember(
            decision: decision,
            conversationId: pending.conversationId,
            toolName: pending.toolCall.name,
            args: pending.toolCall.arguments,
          )
          .catchError((Object error, StackTrace stack) {
            Log.warning('Tool approval policy save failed: $error');
          }),
    );
    unawaited(
      ref.read(toolApprovalNotifierProvider).cancel(approvalId),
    );
    pending.completer.complete(decision);
  }

  void _clearPendingApproval() {
    _approvalActionPoll?.cancel();
    _approvalActionPoll = null;
    final pending = _pendingToolApproval;
    _pendingToolApproval = null;
    if (pending != null) {
      if (!pending.completer.isCompleted) {
        pending.completer.complete(ToolApprovalDecision.deny);
      }
      unawaited(ref.read(toolApprovalNotifierProvider).cancel(pending.id));
      if (ref.mounted) {
        state = state.copyWith(clearPendingApproval: true);
      }
    }
  }

  @override
  ChatState build() {
    final db = ref.read(databaseProvider);
    _saveService = MessageSaveService(db);
    ref.onDispose(() {
      for (final session in _sessions.values) {
        session.cancelled = true;
        session.cancelUiTimer();
        session.subscription?.cancel();
        session.subscription = null;
      }
      _sessions.clear();
      _saveService?.dispose();
      final pending = _pendingToolApproval;
      _pendingToolApproval = null;
      if (pending != null && !pending.completer.isCompleted) {
        pending.completer.complete(ToolApprovalDecision.deny);
      }
    });
    if (resumeLastChat && !_attemptedResume) {
      _attemptedResume = true;
      Future.microtask(_tryResumeLastChat);
    }
    return const ChatState();
  }

  Future<void> _tryResumeLastChat() async {
    if (!ref.mounted) return;
    final settings = ref.read(settingsProvider);
    if (!settings.resumeLastChat) return;
    if (state.messages.isNotEmpty || _currentConversationId != null) return;

    final prefs = ref.read(sharedPreferencesProvider);
    final lastId = prefs.getString(_lastActiveConversationKey);
    if (lastId == null || lastId.isEmpty) return;

    try {
      final conversations = await ref.read(conv.conversationsProvider.future);
      if (!ref.mounted) return;
      Conversation? target;
      for (final conversation in conversations) {
        if (conversation.id == lastId && !conversation.isTemporary) {
          target = conversation;
          break;
        }
      }
      if (target != null) {
        await loadConversation(target);
      }
    } catch (e, st) {
      Log.error('Failed to resume last chat: $e\n$st');
    }
  }

  void _persistLastActiveConversation(String conversationId) {
    if (!ref.mounted) return;
    if (!ref.read(settingsProvider).resumeLastChat) return;
    ref
        .read(sharedPreferencesProvider)
        .setString(_lastActiveConversationKey, conversationId);
  }

  Future<void> loadConversation(
    Conversation conversation, {
    bool activate = true,
  }) async {
    if (!ref.mounted) return;
    // Leave an eligible reply streaming in the background (#94). Only the
    // open chat's own stream may be cancelled here; a reply already running
    // in the background for another chat must survive further switches.
    if (state.isStreaming && !_canContinueInBackground()) {
      await cancelStream();
    } else if (!state.isStreaming) {
      _clearPendingApproval();
    }
    if (!ref.mounted) return;
    _currentConversationId = conversation.id;
    // Older chats can carry an output limit that can never fit their input
    // budget (prompt + max_tokens > window on every send). Clear it once so
    // the chat works again instead of being throwaway.
    if (conversation.hasInvalidOutputLimit) {
      Log.info(
        'Healing chat ${conversation.id}: max_tokens ${conversation.maxTokens} '
        '>= context ${conversation.contextLength}',
      );
      unawaited(
        ref
            .read(conv.conversationsProvider.notifier)
            .updateChatParams(conversation.id, clearMaxTokens: true),
      );
    }
    ref.read(smartReplyServiceProvider).reset();
    state = state.copyWith(
      isLoading: true,
      errorMessage: null,
      clearError: true,
    );

    try {
      final messages = await loadConversationMessages(conversation.id);

      if (!ref.mounted) return;

      // Reattach to a reply that kept generating while this chat was closed.
      final liveMessage = _sessions[conversation.id]?.latestMessage;
      state = ChatState(
        allMessages: messages,
        messages: MessageVariants.resolveActiveTimeline(messages),
        isLoading: false,
        isTemporary: conversation.isTemporary,
        isStreaming: liveMessage != null,
        streamingMessage: liveMessage,
      );
      if (activate) {
        ref
            .read(conv.activeConversationIdProvider.notifier)
            .setActiveConversation(conversation);
      }
      _publishGenerations();

      if (activate && resumeLastChat && !conversation.isTemporary) {
        _persistLastActiveConversation(conversation.id);
      }

      ref
          .read(chatMcpConfigProvider.notifier)
          // A chat with no explicit choice follows the app default now that
          // MCP ships enabled.
          .setEnabled(
            conversation.mcpEnabled ??
                (ref.read(settingsProvider).mcpEnabled &&
                    ref.read(settingsProvider).newChatMcpEnabled),
          );
    } catch (e, stackTrace) {
      Log.fatal(error: e, stackTrace: stackTrace);
      if (ref.mounted) {
        state = state.copyWith(
          isLoading: false,
          errorMessage: 'Failed to load conversation: $e',
        );
      }
    }
  }

  static List<Message> _loadMessagesInBackground(
    Store store,
    String conversationId,
  ) {
    final convBox = store.box<ConversationEntity>();
    final messageBox = store.box<MessageEntity>();

    final convQuery = convBox
        .query(ConversationEntity_.id.equals(conversationId))
        .build();
    final convEntity = convQuery.findFirst();
    convQuery.close();

    List<Message> messages = [];

    if (convEntity != null) {
      final relatedEntities = convEntity.messages;
      if (relatedEntities.isNotEmpty) {
        messages = relatedEntities.map((e) => e.toDomain()).toList();
      } else {
        final query = messageBox
            .query(MessageEntity_.conversationUid.equals(conversationId))
            .build();
        final manualEntities = query.find();
        query.close();

        if (manualEntities.isNotEmpty) {
          for (final e in manualEntities) {
            e.conversation.target = convEntity;
            messageBox.put(e);
          }
          messages = manualEntities.map((e) => e.toDomain()).toList();
        }
      }
    } else {
      final query = messageBox
          .query(MessageEntity_.conversationUid.equals(conversationId))
          .build();
      final entities = query.find();
      query.close();
      messages = entities.map((e) => e.toDomain()).toList();
    }

    messages.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final normalized = messages.asMap().entries.map((entry) {
      final msg = entry.value;
      if (msg.variantGroupId?.isNotEmpty == true) return msg;
      return msg.copyWith(
        variantGroupId: msg.id,
        variantIndex: 0,
        threadOrder: entry.key,
        isActiveVariant: true,
      );
    }).toList();
    return _assignLegacyParentsIfNeeded(normalized);
  }

  static List<Message> _assignLegacyParentsIfNeeded(List<Message> messages) {
    if (messages.any((m) => m.parentMessageId?.isNotEmpty == true)) {
      return messages;
    }
    final byThreadOrder = <int, List<Message>>{};
    for (final message in messages) {
      byThreadOrder.putIfAbsent(message.threadOrder, () => []).add(message);
    }
    final orders = byThreadOrder.keys.toList()..sort();
    String? previousActiveId;
    final updated = <Message>[];
    for (final order in orders) {
      final group = byThreadOrder[order]!;
      for (final message in group) {
        updated.add(message.copyWith(parentMessageId: previousActiveId));
      }
      final active = group.firstWhere(
        (m) => m.isActiveVariant,
        orElse: () => group.last,
      );
      previousActiveId = active.id;
    }
    return updated;
  }

  void _setAllMessages(List<Message> allMessages) {
    state = state.copyWith(
      allMessages: allMessages,
      messages: MessageVariants.resolveActiveTimeline(allMessages),
    );
  }

  Future<void> startNewConversation() async {
    if (!ref.mounted) return;
    if (state.isStreaming && !_canContinueInBackground()) {
      await _abortStreamImmediately();
    } else if (!state.isStreaming) {
      _clearPendingApproval();
    }
    if (!ref.mounted) return;

    _currentConversationId = null;
    _ephemeralConversationId = null;
    _pendingTemporaryChat = false;
    ref.read(smartReplyServiceProvider).reset();
    state = const ChatState();
    ref
        .read(conv.activeConversationIdProvider.notifier)
        .setActiveConversation(null);
    _publishGenerations();
    ref.read(chatOriginProvider.notifier).clear();
    ref.read(messageSelectionModeProvider.notifier).disable();

    final settings = ref.read(settingsProvider);
    ref
        .read(chatMcpConfigProvider.notifier)
        .setEnabled(settings.mcpEnabled && settings.newChatMcpEnabled);
  }

  /// Cancels the open chat's reply right away (before another one starts or
  /// the chat is left) and marks its in-memory message cancelled. Replies
  /// running for other chats are never touched.
  Future<void> _abortStreamImmediately() async {
    final session = _activeSession;
    _clearPendingApproval();
    if (session == null && state.streamingMessage == null) return;
    await session?.detach();
    if (!ref.mounted) return;

    session?.chatService.cancelStream();
    if (session != null) _endSession(session);

    final convId = _currentConversationId;
    final streamingMessage = session?.latestMessage ?? state.streamingMessage;
    session?.latestMessage = null;

    if (streamingMessage != null && convId != null) {
      // Mark the in-memory copy as cancelled and inactive so it does not stay
      // visible in the active timeline while the next stream starts.
      final cancelled = streamingMessage.copyWith(
        conversationId: convId,
        status: MessageStatus.cancelled,
        isProcessing: false,
        isActiveVariant: false,
      );
      final updatedAll = state.allMessages.map((m) {
        return m.id == cancelled.id ? cancelled : m;
      }).toList();
      state = state.copyWith(
        allMessages: updatedAll,
        messages: MessageVariants.resolveActiveTimeline(updatedAll),
      );

      unawaited(
        _persistCancelledMessageInBackground(
          streamingMessage,
          convId,
          session: session,
        ),
      );
    }
  }

  Future<void> _persistCancelledMessageInBackground(
    Message streamingMessage,
    String conversationId, {
    GenerationSession? session,
  }) async {
    try {
      final finalMessage = _finalizeStreamMessage(
        streamingMessage.copyWith(
          conversationId: conversationId,
          status: MessageStatus.cancelled,
          isProcessing: false,
        ),
        stopReason: 'cancelled',
        session: session,
      );
      await _saveService?.flush();
      await _saveMessage(finalMessage, persist: session?.persisted);
    } catch (e) {
      Log.error('Failed to persist cancelled stream message: $e');
    }
  }

  void setTemporaryMode(bool enabled) {
    if (state.messages.isNotEmpty && enabled != state.isTemporary) return;
    _pendingTemporaryChat = enabled;
    state = state.copyWith(isTemporary: enabled);
  }

  /// Writes the latest snapshot of every persisted running reply to disk, so
  /// nothing is lost if the app is killed while it is in the background.
  Future<void> checkpointStreamingMessage({bool flush = false}) async {
    for (final session in _sessions.values) {
      final latest = session.latestMessage;
      if (!session.persisted || latest == null) continue;
      _saveService?.enqueue(latest);
      session.updateSavedMetrics(latest);
      session.resetCheckpointMetrics();
    }

    if (flush) {
      await _saveService?.flush();
    }
  }

  void _replaceMessageInState(Message message, {bool clearStreaming = false}) {
    _replaceMessageInAll(message, clearStreaming: clearStreaming);
  }

  /// Creates a new conversation (or ephemeral in-memory chat) if one isn't
  /// already active, mirroring the same persona/title/MCP setup [sendMessage]
  /// has always done on the first message of a chat. Shared with
  /// [insertMessageWithoutGenerating] so manually-inserted messages can also
  /// start a brand new conversation.
  Future<void> _ensureConversationExists(String titleSource) async {
    if (_currentConversationId != null || _ephemeralConversationId != null) {
      return;
    }

    final target = ref.read(activeChatTargetProvider);
    final server = target.server;
    final settings = ref.read(settingsProvider);
    if (server == null) return;

    final isTemp = state.isTemporary || _pendingTemporaryChat;
    if (isTemp) {
      _ephemeralConversationId = generateUuidV4();
      _pendingTemporaryChat = false;
      state = state.copyWith(isTemporary: true);
      return;
    }

    final titleService = ref.read(titleGenerationServiceProvider);
    final initialTitle = settings.autoGenerateTitle
        ? 'New Chat'
        : titleService.truncateFirstMessageTitle(titleSource);
    final preselected = ref.read(selectedPersonasProvider);
    final newConversationSystemPrompt = preselected.isEmpty
        ? null
        : PersonaPromptUtils.combineSystemPrompts(preselected);
    final conversation = await ref
        .read(conv.conversationsProvider.notifier)
        .createConversation(
          title: initialTitle,
          serverId: server.id,
          modelId: target.effectiveModelId,
          personaId: preselected.isEmpty
              ? null
              : PersonaPromptUtils.joinPersonaIds(
                  preselected.map((p) => p.id).toList(),
                ),
          systemPrompt: newConversationSystemPrompt,
          mcpEnabled: settings.mcpEnabled && settings.newChatMcpEnabled,
          isTemporary: false,
          folderId: ref.read(pendingNewChatFolderIdProvider.notifier).consume(),
        );
    if (!ref.mounted) return;
    _currentConversationId = conversation.id;
    ref
        .read(conv.activeConversationIdProvider.notifier)
        .setActiveConversation(conversation);
    if (resumeLastChat) {
      _persistLastActiveConversation(conversation.id);
    }
    // A conversationsProvider refresh triggered later in this same send
    // (e.g. syncConversationStats) rebuilds activeConversationProvider
    // from the reloaded list; use this captured value for this send so
    // the persona system prompt is never missed on the very first
    // message of a brand new conversation.
    _useFreshConversationSystemPrompt = true;
    _freshConversationSystemPrompt = newConversationSystemPrompt;

    ref
        .read(chatMcpConfigProvider.notifier)
        .setEnabled(settings.mcpEnabled && settings.newChatMcpEnabled);

    if (!settings.keepPersonaOnNewChat) {
      ref.read(selectedPersonasProvider.notifier).clear();
    }
  }

  Future<void> sendMessage(String content, {List<File>? attachments}) async {
    if (state.isCompacting) return;
    if (_blockIfOnDeviceBusy()) return;
    final target = ref.read(activeChatTargetProvider);
    final server = target.server;
    final selectedModel = target.selectedModel;
    final effectiveModelId = target.effectiveModelId;

    if (server == null) {
      state = state.copyWith(errorMessage: 'No server connected');
      return;
    }

    if (effectiveModelId == null) {
      state = state.copyWith(errorMessage: modelSelectionRequiredMessage);
      return;
    }

    if (content.trim().isEmpty &&
        (attachments == null || attachments.isEmpty)) {
      return;
    }

    final chatService = ref.read(chatServiceFactoryProvider)(server);
    if (chatService == null) {
      state = state.copyWith(errorMessage: 'No chat service available');
      return;
    }

    await _abortStreamImmediately();
    if (!ref.mounted) return;

    // Stop the STT listener so the mic doesn't stay red while the model
    // thinks. The chat input bar's `ref.listen` will re-start it once TTS
    // (if any) finishes.
    try {
      ref.read(stt.sttProvider.notifier).stopListening();
    } catch (_) {
      // STT may not be initialised — non-fatal.
    }

    final trimmedContent = content.trim();

    final titleSource = trimmedContent.isNotEmpty
        ? trimmedContent
        : (attachments?.isNotEmpty == true
              ? attachments!.first.path.split(Platform.pathSeparator).last
              : 'New Chat');
    await _ensureConversationExists(titleSource);

    // Read after the conversation (and its persona system prompt) is
    // created above — chatParamsProvider derives systemPrompt from
    // activeConversationProvider, which doesn't have it yet if read at the
    // top of this function, causing the very first message's request to
    // go out with no persona system prompt.
    final chatParams = ref.read(chatParamsProvider);

    final convId = _activeConversationId;
    if (convId == null) return;

    final List<String> savedPaths = [];
    if (attachments != null && attachments.isNotEmpty) {
      final appDir = await ref.read(storageDirectoryProvider.future);
      final attachmentsDir = Directory('${appDir.path}/attachments');
      if (!await attachmentsDir.exists()) {
        await attachmentsDir.create(recursive: true);
      }

      for (final file in attachments) {
        final savedPath = await AttachmentHelpers.saveAttachment(
          file,
          attachmentsDir,
        );
        if (savedPath != null) savedPaths.add(savedPath);
      }
    }

    final userThreadOrder = MessageVariants.nextThreadOrder(state.messages);
    final userGroupId = generateUuidV4();
    final assistantThreadOrder = userThreadOrder + 1;
    final assistantGroupId = generateUuidV4();
    final lastInTimeline = state.messages.isNotEmpty
        ? state.messages.last
        : null;

    final userMessage = Message(
      id: generateUuidV4(),
      conversationId: convId,
      role: MessageRole.user,
      content: trimmedContent,
      createdAt: DateTime.now(),
      status: MessageStatus.complete,
      attachmentPaths: savedPaths.isNotEmpty ? savedPaths : null,
      variantGroupId: userGroupId,
      variantIndex: 0,
      threadOrder: userThreadOrder,
      isActiveVariant: true,
      parentMessageId: lastInTimeline?.id,
    );

    final assistantMessageId = generateUuidV4();
    var assistantMessage = Message(
      id: assistantMessageId,
      conversationId: convId,
      role: MessageRole.assistant,
      content: '',
      createdAt: DateTime.now(),
      status: MessageStatus.streaming,
      modelId: effectiveModelId,
      variantGroupId: assistantGroupId,
      variantIndex: 0,
      threadOrder: assistantThreadOrder,
      isActiveVariant: true,
      parentMessageId: userMessage.id,
    );

    final updatedAll = [...state.allMessages, userMessage, assistantMessage];
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
      isStreaming: true,
      streamingMessage: assistantMessage,
      clearError: true,
    );
    final session = _beginSession(convId, server, chatService);

    await _saveMessage(userMessage, persist: session.persisted);
    await _saveMessage(assistantMessage, persist: session.persisted);

    if (!ref.mounted) return;

    if (!_isInMemoryChat && _currentConversationId != null) {
      final preview = trimmedContent.isNotEmpty
          ? (trimmedContent.length > 100
                ? '${trimmedContent.substring(0, 100)}...'
                : trimmedContent)
          : (attachments?.isNotEmpty == true ? '[attachment]' : 'New message');
      final timeline = [...state.messages, userMessage];
      await ref
          .read(conv.conversationsProvider.notifier)
          .syncConversationStats(
            _currentConversationId!,
            messageCount: timeline.length,
            characterCount: timeline.fold<int>(
              0,
              (sum, message) => sum + message.content.length,
            ),
            preview: preview,
          );
    }

    session.resetStreamMetrics();
    session.resetCheckpointMetrics();
    session.updateSavedMetrics(assistantMessage);

    final messagesForApi = await _buildCompactedMessages(
      selectedModel: selectedModel,
      assistantMessage: assistantMessage,
      continueGeneration: false,
      server: server,
      effectiveModelId: effectiveModelId,
      chatService: chatService,
      memoriesSection: await _buildMemoriesSection(state.messages),
    );

    try {
      String reasoningContent = '';
      var streamingAssistantMessage = assistantMessage;
      session.latestMessage = streamingAssistantMessage;

      if (!session.cancelled) {
        final mcpConfig = ref.read(chatMcpConfigProvider);
        final activeIntegrations = mcpConfig.integrations
            .where((i) => i.enabled)
            .toList();
        final integrations = mcpConfig.enabled && activeIntegrations.isNotEmpty
            ? activeIntegrations
            : null;

        final registry = ref.read(toolRegistryProvider);
        final tools = mcpConfig.enabled
            ? await registry.listTools()
            : const <ToolDefinition>[];

        final collectedToolCalls = <ToolCallData>[];

        bool stateNeedsUpdate = false;
        bool streamHadError = false;

        void updateUiState() {
          if (!stateNeedsUpdate || !ref.mounted) return;
          stateNeedsUpdate = false;

          final streamConvId = assistantMessage.conversationId;
          final isCurrentContext = _currentConversationId == streamConvId;

          if (isCurrentContext) {
            state = state.copyWith(streamingMessage: streamingAssistantMessage);
          }
        }

        session.uiUpdateTimer = Timer.periodic(
          const Duration(milliseconds: 80),
          (_) {
            updateUiState();
          },
        );

        session.subscription = chatService
            .sendMessage(
              server: server,
              modelId: effectiveModelId,
              messages: messagesForApi,
              params: chatParams,
              integrations: integrations,
              tools: tools,
            )
            .listen(
              (response) async {
                if (session.cancelled || !ref.mounted) {
                  return;
                }
                final streamConvId = assistantMessage.conversationId;
                final isCurrentContext = _currentConversationId == streamConvId;

                switch (response.type) {
                  case ChatResponseType.message:
                    if (response.content?.isNotEmpty ?? false) {
                      session.noteFirstToken();
                    }
                    streamingAssistantMessage = streamingAssistantMessage
                        .copyWith(
                          content:
                              streamingAssistantMessage.content +
                              (response.content ?? ''),
                          isProcessing: false,
                        );
                    session.latestMessage = streamingAssistantMessage;

                    session.chunkCount++;

                    if (session.persisted &&
                        session.shouldCheckpointSave(
                          streamingAssistantMessage,
                        )) {
                      _saveService?.enqueue(streamingAssistantMessage);
                      session.updateSavedMetrics(streamingAssistantMessage);
                      session.resetCheckpointMetrics();
                    }

                    stateNeedsUpdate = true;
                    break;
                  case ChatResponseType.reasoning:
                    if (response.reasoningContent?.isNotEmpty ?? false) {
                      session.noteFirstToken();
                    }
                    reasoningContent += response.reasoningContent ?? '';
                    streamingAssistantMessage = streamingAssistantMessage
                        .copyWith(
                          reasoningContent: reasoningContent,
                          isProcessing: false,
                        );
                    session.latestMessage = streamingAssistantMessage;

                    session.chunkCount++;

                    if (session.persisted &&
                        session.shouldCheckpointSave(
                          streamingAssistantMessage,
                        )) {
                      _saveService?.enqueue(streamingAssistantMessage);
                      session.updateSavedMetrics(streamingAssistantMessage);
                      session.resetCheckpointMetrics();
                    }

                    stateNeedsUpdate = true;
                    break;
                  case ChatResponseType.processing:
                    final wasProcessing =
                        streamingAssistantMessage.isProcessing;
                    streamingAssistantMessage = streamingAssistantMessage
                        .copyWith(isProcessing: true);
                    session.latestMessage = streamingAssistantMessage;
                    stateNeedsUpdate = true;
                    if (!wasProcessing) {
                      ref.read(appHapticsProvider).light();
                    }
                    break;
                  case ChatResponseType.timeoutError:
                  case ChatResponseType.error:
                    streamHadError = true;
                    session.cancelUiTimer();
                    streamingAssistantMessage = streamingAssistantMessage.copyWith(
                      status: MessageStatus.error,
                      errorMessage:
                          response.content ??
                          (response.type == ChatResponseType.timeoutError
                              ? 'Model is taking too long to respond. This may happen with free tier models.'
                              : 'An unknown error occurred.'),
                      isProcessing: false,
                    );
                    session.latestMessage = streamingAssistantMessage;

                    if (isCurrentContext) {
                      _replaceMessageInState(
                        streamingAssistantMessage,
                        clearStreaming: true,
                      );
                      state = state.copyWith(
                        isStreaming: false,
                        errorMessage: streamingAssistantMessage.errorMessage,
                      );
                    }
                    _endSession(session);
                    session.latestMessage = null;
                    await _saveService?.flush();
                    await _saveMessage(
                      streamingAssistantMessage,
                      persist: session.persisted,
                    );
                    break;
                  case ChatResponseType.toolCall:
                    if (response.toolCall != null) {
                      collectedToolCalls.add(response.toolCall!);
                    }
                    break;
                  case ChatResponseType.invalidToolCall:
                  case ChatResponseType.done:
                    if (response.stats != null) {
                      session.stats = response.stats;
                    }
                    break;
                }
              },
              onDone: () async {
                session.cancelUiTimer();
                updateUiState();

                if (streamHadError) {
                  // The error branch already finalised the message and
                  // stopped streaming — do not overwrite the error state
                  // with success/default text.
                  if (session.persisted) {
                    await _saveService?.flush();
                  }
                  return;
                }

                if (session.persisted) {
                  await _saveService?.flush();
                }
                final streamConvId = assistantMessage.conversationId;
                final isCurrentContext = _activeConversationId == streamConvId;
                final streamingMessage = streamingAssistantMessage;
                final hasContent =
                    streamingMessage.content.isNotEmpty ||
                    (streamingMessage.reasoningContent?.isNotEmpty ?? false) ||
                    collectedToolCalls.isNotEmpty;

                if (!hasContent) {
                  final errorMessage = streamingMessage.copyWith(
                    status: MessageStatus.error,
                    errorMessage:
                        'Model failed to respond. This may happen with free tier models that refuse certain prompts or when the service is busy.',
                    isProcessing: false,
                  );
                  await _saveMessage(errorMessage, persist: session.persisted);
                  if (ref.mounted && isCurrentContext) {
                    _replaceMessageInState(errorMessage, clearStreaming: true);
                    state = state.copyWith(
                      isStreaming: false,
                      errorMessage: errorMessage.errorMessage,
                    );
                  }
                  if (ref.mounted) {
                    _endSession(session);
                  }
                  session.latestMessage = null;
                } else {
                  var finalMessage = _finalizeStreamMessage(
                    streamingMessage.copyWith(
                      status: MessageStatus.complete,
                      isProcessing: false,
                    ),
                    stopReason: 'complete',
                    session: session,
                  );

                  final toolOutcome = await _executeCollectedToolCalls(
                    collectedToolCalls: collectedToolCalls,
                    finalizedMessage: finalMessage,
                    isChainStart: true,
                    mcpEnabled: mcpConfig.enabled,
                    initialUserMessage: content,
                    session: session,
                    server: server,
                    selectedModel: selectedModel,
                    effectiveModelId: effectiveModelId,
                    chatService: chatService,
                    chatParams: chatParams,
                    tools: tools,
                    integrations: integrations,
                    streamConvId: streamConvId,
                    isCurrentContext: isCurrentContext,
                  );
                  if (toolOutcome != null) {
                    finalMessage = toolOutcome.finalMessage;
                    if (toolOutcome.followUpStarted) {
                      // Tool calls executed and the follow-up stream now
                      // owns the chain — bail out of the post-stream
                      // bookkeeping that was meant for the first turn only.
                      return;
                    }
                  }

                  await _saveMessage(finalMessage, persist: session.persisted);
                  if (ref.mounted && isCurrentContext) {
                    _replaceMessageInState(finalMessage, clearStreaming: true);
                    state = state.copyWith(isStreaming: false);
                    _maybeAutoGenerateTitleAfterFirstReply();
                  }
                  if (ref.mounted) {
                    _endSession(session);
                  }
                  session.latestMessage = null;

                  await _syncConversationStatsAfterGeneration(
                    streamConvId,
                    finalMessage,
                    isCurrentContext: isCurrentContext,
                  );

                  if (ref.mounted) {
                    _maybeRequestReviewAfterSuccessfulCompletion(
                      finalMessage: finalMessage,
                      server: server,
                      selectedModel: selectedModel,
                    );
                  }

                  // Auto-speak: read the response aloud if the setting
                  // is enabled and voice mode is not already handling TTS.
                  if (ref.mounted) {
                    final autoSpeak = ref
                        .read(settingsProvider)
                        .autoSpeakEnabled;
                    final voiceActive =
                        ref.read(voiceModeProvider).phase !=
                        VoiceModePhase.idle;
                    // Don't read a background reply aloud over another
                    // chat (#94).
                    if (autoSpeak &&
                        !voiceActive &&
                        _activeConversationId == finalMessage.conversationId &&
                        finalMessage.content.trim().isNotEmpty) {
                      ref
                          .read(ttsProvider.notifier)
                          .speak(
                            finalMessage.content,
                            messageId: finalMessage.id,
                            conversationId: finalMessage.conversationId,
                          );
                    }
                  }
                }
              },
              onError: (error) async {
                session.cancelUiTimer();
                await _saveService?.flush();
                final errorMessage = streamingAssistantMessage.copyWith(
                  status: MessageStatus.error,
                  errorMessage: error.toString(),
                );
                await _saveMessage(errorMessage, persist: session.persisted);

                final streamConvId = assistantMessage.conversationId;
                if (ref.mounted && _currentConversationId == streamConvId) {
                  _replaceMessageInState(errorMessage, clearStreaming: true);
                  state = state.copyWith(
                    isStreaming: false,
                    errorMessage: error.toString(),
                  );
                }
                if (ref.mounted) {
                  _endSession(session);
                }
                session.latestMessage = null;
              },
            );
      }
    } catch (e) {
      session.cancelUiTimer();
      final errorMsg = assistantMessage.copyWith(
        status: MessageStatus.error,
        errorMessage: e.toString(),
        isProcessing: false,
      );
      await _saveMessage(errorMsg, persist: session.persisted);

      if (!ref.mounted) return;

      state = state.copyWith(
        isStreaming: false,
        errorMessage: e.toString(),
        clearStreaming: true,
      );
      _endSession(session);
      session.latestMessage = null;
    }
  }

  /// Inserts [content] as a message with the given [role] without calling
  /// the chat service or starting generation. Used by the send button's
  /// long-press ("insert without generating") and the role-swap button
  /// (which lets the user manually author an assistant-role turn).
  Future<void> insertMessageWithoutGenerating(
    String content, {
    required MessageRole role,
    List<File>? attachments,
  }) async {
    if (state.isCompacting) return;
    final server = ref.read(activeServerProvider);
    if (server == null) {
      state = state.copyWith(errorMessage: 'No server connected');
      return;
    }

    final trimmedContent = content.trim();
    if (trimmedContent.isEmpty &&
        (attachments == null || attachments.isEmpty)) {
      return;
    }

    final titleSource = trimmedContent.isNotEmpty
        ? trimmedContent
        : (attachments?.isNotEmpty == true
              ? attachments!.first.path.split(Platform.pathSeparator).last
              : 'New Chat');
    await _ensureConversationExists(titleSource);

    final convId = _activeConversationId;
    if (convId == null) return;

    final List<String> savedPaths = [];
    if (attachments != null && attachments.isNotEmpty) {
      final appDir = await ref.read(storageDirectoryProvider.future);
      final attachmentsDir = Directory('${appDir.path}/attachments');
      if (!await attachmentsDir.exists()) {
        await attachmentsDir.create(recursive: true);
      }

      for (final file in attachments) {
        final savedPath = await AttachmentHelpers.saveAttachment(
          file,
          attachmentsDir,
        );
        if (savedPath != null) savedPaths.add(savedPath);
      }
    }

    final threadOrder = MessageVariants.nextThreadOrder(state.messages);
    final groupId = generateUuidV4();
    final lastInTimeline = state.messages.isNotEmpty
        ? state.messages.last
        : null;

    final message = Message(
      id: generateUuidV4(),
      conversationId: convId,
      role: role,
      content: trimmedContent,
      createdAt: DateTime.now(),
      status: MessageStatus.complete,
      attachmentPaths: savedPaths.isNotEmpty ? savedPaths : null,
      variantGroupId: groupId,
      variantIndex: 0,
      threadOrder: threadOrder,
      isActiveVariant: true,
      parentMessageId: lastInTimeline?.id,
    );

    final updatedAll = [...state.allMessages, message];
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
      clearError: true,
    );

    await _saveMessage(message);

    if (!ref.mounted) return;

    if (!_isInMemoryChat && _currentConversationId != null) {
      final preview = trimmedContent.isNotEmpty
          ? (trimmedContent.length > 100
                ? '${trimmedContent.substring(0, 100)}...'
                : trimmedContent)
          : (attachments?.isNotEmpty == true ? '[attachment]' : 'New message');
      final timeline = state.messages;
      await ref
          .read(conv.conversationsProvider.notifier)
          .syncConversationStats(
            _currentConversationId!,
            messageCount: timeline.length,
            characterCount: timeline.fold<int>(
              0,
              (sum, message) => sum + message.content.length,
            ),
            preview: preview,
          );
    }
  }

  /// Retrieves the memories relevant to the latest user turn and renders the
  /// `# Memories` section. Best-effort: a failure never blocks the request.
  Future<String?> _buildMemoriesSection(
    List<Message> timeline, {
    String? conversationId,
  }) async {
    try {
      String? query;
      for (final message in timeline.reversed) {
        if (message.role == MessageRole.user) {
          query = message.content;
          break;
        }
      }
      if (query == null || query.trim().isEmpty) return null;
      final memories = await ref
          .read(memoryRetrieverProvider)
          .retrieve(
            query,
            conversationId:
                conversationId ?? timeline.lastOrNull?.conversationId,
          );
      if (memories.isEmpty) return null;
      for (final memory in memories) {
        ref.read(memoryRepositoryProvider).touch(memory.id);
      }
      final section = buildMemoriesSystemSection(memories);
      return section.isEmpty ? null : section;
    } catch (_) {
      return null;
    }
  }

  /// Shared request-assembly path for the open chat's sends and the
  /// fork-context slice: composes the system message (persona + skills
  /// section + /no_think), filters [mainTimeline], splices tool-chain rows
  /// back in from `allMessages` and truncates to the context window. One
  /// path so fork contexts can never drift from what the main thread sends.
  List<Message> _assembleApiMessages(
    ModelInfo? selectedModel,
    List<Message> mainTimeline, {
    String? memoriesSection,
  }) {
    final contextLength = ref.read(chatParamsProvider).contextLength;
    return _truncateToContextWindow(
      _composeApiMessages(
        selectedModel,
        mainTimeline,
        memoriesSection: memoriesSection,
      ),
      contextLength,
    );
  }

  /// Builds the outgoing wire with Claude/opencode-style compaction applied.
  ///
  /// The composed (untruncated) wire is compacted when it nears the context
  /// budget, then truncated as usual. The summary is stored per conversation,
  /// so later sends reuse it and only fold in the rows that newly fall out of
  /// the window.
  Future<List<Message>> _buildCompactedMessages({
    required ModelInfo? selectedModel,
    required Message assistantMessage,
    required bool continueGeneration,
    required Server server,
    required String effectiveModelId,
    required ChatService chatService,
    String? memoriesSection,
  }) async {
    final composed = _composeApiMessages(
      selectedModel,
      state.messages,
      memoriesSection: memoriesSection,
    );
    if (continueGeneration &&
        composed.isNotEmpty &&
        composed.last.role == MessageRole.assistant) {
      composed[composed.length - 1] = assistantMessage.copyWith(
        status: MessageStatus.complete,
        isProcessing: false,
      );
    }

    final params = ref.read(chatParamsProvider);
    var wire = composed;
    // Compaction is best-effort: it must never block a send (preferences may
    // be unavailable early in boot or in tests, and summarization can fail).
    try {
      final store = ref.read(chatCompactionStoreProvider);
      final conversationId = assistantMessage.conversationId;
      final existing = store.read(conversationId);
      // Freeze the chat for the duration of the summarization call: no sends,
      // edits or tool actions can interleave with it.
      if (ContextCompactor.shouldCompact(
        timeline: composed,
        existing: existing,
        contextLength: params.contextLength,
      )) {
        if (ref.mounted) state = state.copyWith(isCompacting: true);
      }
      final result = await const ContextCompactor().compact(
        timeline: composed,
        existing: existing,
        contextLength: params.contextLength,
        summarize: (transcript) => _summarizeContext(
          transcript: transcript,
          server: server,
          effectiveModelId: effectiveModelId,
          chatService: chatService,
          params: params,
        ),
      );
      wire = result.messages;
      if (result.compacted && result.compaction != null) {
        await store.write(conversationId, result.compaction!);
        Log.info('Compacted context for conversation $conversationId');
      }
    } catch (error) {
      Log.warning('Context compaction skipped: $error');
    } finally {
      if (ref.mounted && state.isCompacting) {
        state = state.copyWith(isCompacting: false);
      }
    }
    return _truncateToContextWindow(wire, params.contextLength);
  }

  /// The summarization call that backs compaction: one tool-less, non-streamed
  /// request against the chat's own model. Returns null on any failure so the
  /// send proceeds with the uncompacted wire (best-effort, never blocking).
  Future<String?> _summarizeContext({
    required String transcript,
    required Server server,
    required String effectiveModelId,
    required ChatService chatService,
    required ChatParameters params,
  }) async {
    if (transcript.trim().isEmpty) return null;
    final buffer = StringBuffer();
    try {
      await for (final response in chatService.sendMessage(
        server: server,
        modelId: effectiveModelId,
        messages: [
          Message(
            id: 'compaction-request',
            conversationId: _currentConversationId ?? '',
            role: MessageRole.user,
            content:
                'You are compacting a long chat so it fits the model\'s '
                'context window. Write a dense summary of the conversation '
                'below. Keep: the user\'s goal and constraints, decisions '
                'made, facts and figures, tool findings (names, numbers, '
                'URLs), and any pending work. Use short sections and bullets. '
                'Do not add commentary.\n\n$transcript',
            createdAt: DateTime.now(),
          ),
        ],
        params: params.copyWith(
          maxTokens: (params.contextLength ~/ 6).clamp(1024, 3000),
          sendTemperature: false,
          sendTopP: false,
        ),
        tools: const [],
      )) {
        if (response.type == ChatResponseType.message) {
          buffer.write(response.content ?? '');
        } else if (response.type == ChatResponseType.error) {
          return null;
        }
      }
    } catch (_) {
      return null;
    }
    final text = buffer.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// The wire BEFORE the context-window cut: system row, the resolved
  /// timeline and the spliced tool-chain rows. Compaction needs this
  /// untruncated form so it can summarize instead of dropping.
  List<Message> _composeApiMessages(
    ModelInfo? selectedModel,
    List<Message> mainTimeline, {
    String? memoriesSection,
  }) {
    final settings = ref.read(settingsProvider);
    final messages = <Message>[];

    final reasoningConfig = ref.read(chatReasoningConfigProvider);
    final reasoningMandatory = selectedModel?.reasoningMandatory ?? false;
    final shouldDisableThinking =
        (selectedModel?.supportsReasoning ?? false) &&
        !reasoningMandatory &&
        !reasoningConfig.enabled;

    final personaPrompt = _getPersonaSystemPrompt();
    var systemContent =
        personaPrompt ??
        (settings.showSystemMessages
            ? 'You are LocalMind, a helpful AI assistant. Provide clear, accurate, and concise responses.'
            : null);

    final isVoiceActive = ref.read(voiceModeProvider).isActive;
    if (isVoiceActive && settings.conciseVoiceResponsesEnabled) {
      const conciseInstruction =
          'Respond concisely in a single short paragraph and end with a relevant follow-up question to keep the spoken conversation engaging.';
      systemContent = (systemContent == null || systemContent.trim().isEmpty)
          ? conciseInstruction
          : '$systemContent\n$conciseInstruction';
    }

    // Claude-style skills: append the maintained-skills section when the
    // kill switch is on and the mirror has entries. Every request path
    // (send + continue) flows through this single system-message
    // composition point, so the section is never duplicated. Placed before
    // the /no_think handling so that literal stays the terminal line.
    final skills = ref.read(skillsProvider);
    if (skills.enabled) {
      final skillsSection = buildSkillsSystemSection(skills.entries);
      if (skillsSection.isNotEmpty) {
        systemContent = (systemContent == null || systemContent.trim().isEmpty)
            ? skillsSection
            : '$systemContent\n\n$skillsSection';
      }
    }

    // Memories are passive facts, injected beside skills and never in the
    // persona slot. They are retrieved per request (best-effort) and omitted
    // when nothing is relevant.
    if (memoriesSection != null && memoriesSection.trim().isNotEmpty) {
      systemContent = (systemContent == null || systemContent.trim().isEmpty)
          ? memoriesSection
          : '$systemContent\n\n$memoriesSection';
    }

    if (shouldDisableThinking) {
      // Hybrid reasoning models (Qwen3 and similar) key off this literal
      // token in the prompt to skip their <think> block — send it whenever
      // the model supports reasoning and the user has switched Think off,
      // alongside the request-level reasoning-disable fields.
      systemContent = (systemContent == null || systemContent.trim().isEmpty)
          ? '/no_think'
          : '$systemContent\n/no_think';
    }

    if (systemContent != null) {
      messages.add(
        Message(
          id: 'system-$_currentConversationId',
          conversationId: _currentConversationId ?? '',
          role: MessageRole.system,
          content: systemContent,
          createdAt: DateTime.now(),
          status: MessageStatus.complete,
        ),
      );
    }

    for (final message in mainTimeline) {
      if (!shouldIncludeMessageInChatContext(message)) {
        continue;
      }
      if (message.role != MessageRole.system || settings.showSystemMessages) {
        messages.add(message);
      }
    }

    // Tool-chain turns resolve to a single assistant tail in
    // `resolveActiveTimeline` (chain rounds are timeline steps, not
    // variants). The model still needs every round's
    // assistant(tool_calls) + tool(result) protocol pair, so splice those
    // rows back in from allMessages ahead of the turn's tail.
    return spliceToolChainContext(messages, state.allMessages);
  }

  /// Re-inserts a tool-chain turn's history ahead of its assistant tail.
  ///
  /// [resolvedTimeline] comes from the active-timeline resolver, which shows
  /// exactly one assistant row (the tail) per tool chain. Each chain's
  /// assistant(tool_calls) and tool(result) rows live on in `allMessages`,
  /// so for every resolved assistant whose group carries such rows we splice
  /// them back, in order, right before the tail. A tail whose content is
  /// still empty (the follow-up stream has just started) is replaced by the
  /// chain rows, matching what the model received before consolidation.
  ///
  /// Round rows the resolved timeline already surfaces (legacy parent-chain
  /// conversations mark every chain step active, so the walk shows them) are
  /// skipped: re-splicing those would duplicate tool_call_ids on the wire,
  /// which OpenAI-compatible servers reject as a protocol violation.
  List<Message> spliceToolChainContext(
    List<Message> resolvedTimeline,
    List<Message> allMessages,
  ) {
    if (resolvedTimeline.isEmpty || allMessages.isEmpty) {
      return resolvedTimeline;
    }

    // What the request wire already shows: any family row with one of these
    // ids is already present — splicing it again would duplicate it.
    final presentIds = {for (final message in resolvedTimeline) message.id};

    final spliced = <Message>[];
    for (final message in resolvedTimeline) {
      if (message.role != MessageRole.assistant ||
          message.toolCalls?.isNotEmpty == true) {
        // Round rows that are themselves resolved (legacy timelines, or a
        // user-cycled mix) already carry their protocol position — leave
        // them untouched.
        spliced.add(message);
        continue;
      }
      final family = _toolChainFamily(
        message,
        allMessages,
      )?.where((row) => !presentIds.contains(row.id)).toList();
      if (family == null || family.isEmpty) {
        spliced.add(message);
        continue;
      }
      if (message.content.trim().isNotEmpty) {
        spliced.addAll(family);
        spliced.add(message);
      } else {
        spliced.addAll(family);
      }
    }
    return spliced;
  }

  /// The tool-call history of the chain [tail] belongs to: this turn's
  /// assistant(tool_calls) rows plus their tool(result) rows — everything
  /// in [tail]'s variant group chronologically before it, paired by
  /// `toolCallId`. Returns null when the turn has no tool history (plain
  /// answer turns pass through untouched).
  List<Message>? _toolChainFamily(Message tail, List<Message> allMessages) {
    final groupId = tail.variantGroupId;
    if (groupId == null || groupId.isEmpty) return null;

    final family = <Message>[
      for (final message in allMessages)
        if (message.id != tail.id &&
            MessageVariants.groupId(message) == groupId &&
            _isChainRow(message, tail))
          message,
    ];
    if (family.isEmpty) return null;
    family.sort((a, b) {
      final orderCompare = a.threadOrder.compareTo(b.threadOrder);
      if (orderCompare != 0) return orderCompare;
      final createdAtCompare = a.createdAt.compareTo(b.createdAt);
      if (createdAtCompare != 0) return createdAtCompare;
      return a.id.compareTo(b.id);
    });
    return family;
  }

  bool _isChainRow(Message row, Message tail) {
    if (row.role == MessageRole.tool) return true;
    if (row.role != MessageRole.assistant) return false;
    if (row.toolCalls?.isNotEmpty != true) return false;
    // Rounds of a flat chain are ordered by threadOrder, each continuation
    // taking nextThreadOrder. Rows at or below the tail's order that their
    // group pairs with it belong to the chain leading to this tail.
    return row.threadOrder <= tail.threadOrder;
  }

  String? _getPersonaSystemPrompt() {
    if (_useFreshConversationSystemPrompt) {
      _useFreshConversationSystemPrompt = false;
      final override = _freshConversationSystemPrompt;
      _freshConversationSystemPrompt = null;
      if (override != null && override.trim().isNotEmpty) return override;
    }

    final conversation = ref.read(conv.activeConversationProvider);
    if (conversation?.systemPrompt != null &&
        conversation!.systemPrompt!.trim().isNotEmpty) {
      return conversation.systemPrompt;
    }

    final personaIds = conversation?.personaId;
    if (personaIds == null || personaIds.isEmpty) {
      return _defaultSystemPrompt();
    }

    try {
      final personas = ref.read(personasNotifierProvider).value ?? [];
      final selected = PersonaPromptUtils.resolvePersonas(personaIds, personas);
      if (selected.isEmpty) return _defaultSystemPrompt();
      return PersonaPromptUtils.combineSystemPrompts(selected);
    } catch (_) {}

    return _defaultSystemPrompt();
  }

  /// Settings fallback, used only when the chat has no prompt of its own and
  /// no persona (#81).
  String? _defaultSystemPrompt() {
    final prompt = ref.read(settingsProvider).defaultSystemPrompt.trim();
    return prompt.isEmpty ? null : prompt;
  }

  List<Message> _truncateToContextWindow(
    List<Message> messages,
    int contextLength,
  ) {
    // Selection-fork note (final-review fix 9): newest-first eviction means
    // heavy window pressure can evict rows from the FRONT — including a
    // fork's anchor row. mainTimelineUpTo re-pins the anchor to the slice
    // tail after this truncation, so callers needing the anchor present for
    // the fork wire must not call this helper bare.
    return truncateToContextWindow(messages, contextLength);
  }

  /// Fork-context slice (selection-fork feature): the composed API history
  /// for the OPEN conversation truncated at [anchorMessageId] inclusive —
  /// system (+skills) + resolved main timeline up to the anchor. Returns
  /// null when the anchor is not on the current resolved timeline.
  List<Message>? mainTimelineUpTo(String anchorMessageId) {
    final anchorIndex = state.messages.indexWhere(
      (message) => message.id == anchorMessageId,
    );
    if (anchorIndex < 0) return null;
    final anchor = state.messages[anchorIndex];
    final selectedModel = ref.read(activeChatTargetProvider).selectedModel;
    final composed = _assembleApiMessages(
      selectedModel,
      state.messages.sublist(0, anchorIndex + 1),
    );
    if (composed.any((message) => message.id == anchor.id)) {
      return composed;
    }
    // Cheap keep-anchor guard (final-review): context-window pressure
    // evicts the FRONT of the timeline first, which can silently drop the
    // fork's own anchor row while keeping post-anchor rows — the fork wire
    // is anchored ON this row, so re-pin it to the tail (the slice semantics
    // "main timeline up to AND INCLUDING the anchor" still hold).
    return [...composed, anchor];
  }

  /// Fork-context lookup: the row [id] inside [conversationId] when that
  /// conversation is open. The notifier only caches the open chat's rows;
  /// [state.allMessages] holds every row including inactive variants.
  Message? messageById(String id, String conversationId) {
    if (conversationId != _currentConversationId) return null;
    for (final message in state.allMessages) {
      if (message.id == id) return message;
    }
    return null;
  }

  /// Waits for any in-flight AI title generation on [conversationId] to complete.
  /// Used by downstream post-generation tasks (like smart reply generation)
  /// so LLM inference calls execute sequentially without colliding on local models.
  Future<void> waitForTitleGeneration(String conversationId) async {
    final future = _titleGenerationFutures[conversationId];
    if (future != null) {
      try {
        await future;
      } catch (_) {
        // Title generation errors should not fail downstream consumers.
      }
    }
  }

  /// Returns true if AI title generation is currently in flight for [conversationId].
  bool isTitleGenerationInFlight(String conversationId) {
    return _titleGenerationsInFlight.contains(conversationId) ||
        _titleGenerationFutures.containsKey(conversationId);
  }

  /// Titles a chat after its first reply. Defaults to the open chat; pass
  /// [conversationId] and its [timeline] for a reply that finished in the
  /// background.
  /// Per-conversation throttle for the hidden auto-memory call. Extraction
  /// is a bonus, never a reason to spend a model call on every turn.
  /// Per-chain budget for feeding plain tool failures back to the model.
  final _toolFailureFeedback = ToolFailureFeedbackBudget();

  final Map<String, DateTime> _lastMemoryExtraction = {};
  Future<void>? _memoryExtractionInFlight;

  /// Asks the same provider, in the background, whether the completed turn
  /// contains anything worth remembering. Silent: the call is not added to the
  /// transcript and failures only log.
  void _maybeAutoExtractMemories({
    required String conversationId,
    required List<Message> timeline,
  }) {
    final settings = ref.read(settingsProvider);
    if (!settings.memoriesEnabled || !settings.autoMemoryEnabled) return;
    if (timeline.length < 2) return;
    if (_memoryExtractionInFlight != null) return;
    final lastRun = _lastMemoryExtraction[conversationId];
    if (lastRun != null &&
        DateTime.now().difference(lastRun) < const Duration(seconds: 90)) {
      return;
    }

    final conversation = ref
        .read(conv.conversationsProvider)
        .value
        ?.where((candidate) => candidate.id == conversationId)
        .firstOrNull;
    if (conversation == null || conversation.isTemporary) return;

    final server = _resolveServerForTitle(conversation);
    final modelId = _resolveModelIdForTitle(conversation);
    if (server == null || modelId == null) return;
    final chatService = _resolveChatServiceForTitle(server);
    if (chatService == null) return;

    final existingTitles = ref
        .read(memoryRepositoryProvider)
        .list()
        .map((memory) => memory.title)
        .toList();

    _lastMemoryExtraction[conversationId] = DateTime.now();
    _memoryExtractionInFlight = () async {
      try {
        final extracted = await ref
            .read(memoryExtractionServiceProvider)
            .extract(
              chatService: chatService,
              server: server,
              modelId: modelId,
              params: ref.read(chatParamsProvider),
              messages: timeline,
              existingTitles: existingTitles,
            );
        if (!ref.mounted || extracted.isEmpty) return;
        final repository = ref.read(memoryRepositoryProvider);
        for (final item in extracted) {
          repository.remember(
            title: item.title,
            content: item.content,
            kind: item.kind,
            importance: item.importance,
            scopeConversationId: item.conversationScoped
                ? conversationId
                : null,
            tags: item.tags,
            shortSummary: item.shortSummary,
          );
        }
        ref.invalidate(memoriesProvider);
      } catch (error) {
        Log.warning('Auto memory extraction failed: $error');
      } finally {
        _memoryExtractionInFlight = null;
      }
    }();
  }

  /// Posts a "reply ready" notification whenever a chat finishes. The app
  /// lifecycle is intentionally not consulted: Android reports `resumed` with a lag
  /// after minimizing, which silently skipped notifications. The notification id is
  /// per conversation, so different chats stack while a newer reply replaces the
  /// older one.
  void _maybeNotifyReplyCompletion(String conversationId, Message finalMessage) {
    if (finalMessage.role != MessageRole.assistant ||
        finalMessage.status != MessageStatus.complete ||
        finalMessage.content.trim().isEmpty) {
      return;
    }
    final conversation = ref
        .read(conv.conversationsProvider)
        .value
        ?.where((candidate) => candidate.id == conversationId)
        .firstOrNull;
    if (conversation == null ||
        conversation.isTemporary ||
        conversation.isBackground) {
      return;
    }
    final title = conversation.title.trim().isEmpty ||
            conversation.title.trim() == 'New Chat'
        ? 'LocalMind'
        : conversation.title.trim();
    unawaited(
      ref
          .read(chatCompletionNotifierProvider)
          .notify(
            conversationId: conversationId,
            title: title,
            body: chatReplyPreview(finalMessage.content),
          )
          .catchError((Object error, StackTrace stack) {
            Log.warning('Chat reply notification failed: $error');
            return;
          }),
    );
  }

  Future<void>? _maybeAutoGenerateTitleAfterFirstReply({
    String? conversationId,
    List<Message>? timeline,
  }) {
    final convId = conversationId ?? _currentConversationId;
    if (convId == null) return null;
    final isOpenChat = convId == _currentConversationId;
    if (isOpenChat && _isInMemoryChat) return null;

    final settings = ref.read(settingsProvider);
    if (!settings.autoGenerateTitle) return null;

    final conversation = isOpenChat
        ? ref.read(conv.activeConversationProvider)
        : ref
              .read(conv.conversationsProvider)
              .value
              ?.where((c) => c.id == convId)
              .firstOrNull;
    if (conversation == null ||
        conversation.isTemporary ||
        conversation.title != 'New Chat') {
      return null;
    }

    final messages = timeline ?? state.messages;
    final assistantCount = messages
        .where((m) => m.role == MessageRole.assistant)
        .length;
    if (assistantCount != 1) return null;

    return _generateAndApplyTitle(convId);
  }

  Future<void> _generateAndApplyTitle(String conversationId) {
    if (!_titleGenerationsInFlight.add(conversationId)) {
      return _titleGenerationFutures[conversationId] ?? Future<void>.value();
    }
    final future = () async {
      try {
        final title = await generateTitleWithAi(conversationId);
        if (!ref.mounted) return;
        if (title == null || title.isEmpty || title == 'New Chat') return;

        await ref
            .read(conv.conversationsProvider.notifier)
            .renameConversation(conversationId, title);
      } finally {
        _titleGenerationsInFlight.remove(conversationId);
        _titleGenerationFutures.remove(conversationId);
      }
    }();
    _titleGenerationFutures[conversationId] = future;
    return future;
  }

  Future<String?> generateTitleWithAi(String conversationId) async {
    final messages = await _loadMessagesForConversation(conversationId);
    if (!ref.mounted) return null;
    if (messages.isEmpty) return null;

    final timeline = MessageVariants.resolveActiveTimeline(messages);
    if (timeline.isEmpty) return null;

    final conversation = ref
        .read(conv.conversationsProvider)
        .value
        ?.where((c) => c.id == conversationId)
        .firstOrNull;

    final server = _resolveServerForTitle(conversation);
    final modelId = _resolveModelIdForTitle(conversation);
    final titleService = ref.read(titleGenerationServiceProvider);

    if (server == null || modelId == null) {
      return _fallbackTitleFromMessages(timeline, titleService);
    }

    final chatService = _resolveChatServiceForTitle(server);
    if (chatService == null) {
      return _fallbackTitleFromMessages(timeline, titleService);
    }

    final generated = await titleService.generateTitleWithLLM(
      chatService: chatService,
      server: server,
      modelId: modelId,
      messages: timeline,
      params: ref.read(chatParamsProvider),
    );

    if (!ref.mounted) return null;
    if (generated != null && generated.isNotEmpty) {
      return generated;
    }
    return _fallbackTitleFromMessages(timeline, titleService);
  }

  Future<List<Message>> _loadMessagesForConversation(
    String conversationId,
  ) async {
    if (_currentConversationId == conversationId &&
        state.allMessages.isNotEmpty) {
      return MessageVariants.resolveActiveTimeline(state.allMessages);
    }

    final db = ref.read(databaseProvider);
    final loaded = await db.store.runInTransactionAsync(
      TxMode.read,
      _loadMessagesInBackground,
      conversationId,
    );
    return MessageVariants.resolveActiveTimeline(loaded);
  }

  Server? _resolveServerForTitle(Conversation? conversation) {
    if (conversation?.serverId != null) {
      final servers = ref.read(serversProvider).value ?? [];
      for (final server in servers) {
        if (server.id == conversation!.serverId) {
          return server;
        }
      }
    }
    return ref.read(activeServerProvider);
  }

  String? _resolveModelIdForTitle(Conversation? conversation) {
    return conversation?.modelId ??
        ref.read(activeChatTargetProvider).effectiveModelId;
  }

  ChatService? _resolveChatServiceForTitle(Server server) {
    final active = ref.read(activeServerProvider);
    if (active?.id == server.id) {
      return ref.read(chatServiceProvider);
    }

    return createChatServiceForServer(
      server: server,
      dio: ref.read(dioProvider),
      onDeviceGemmaService: ref.read(onDeviceGemmaServiceProvider),
      onDeviceLlamaService: ref.read(onDeviceLlamaServiceProvider),
      onDeviceMlxService: ref.read(onDeviceMlxServiceProvider),
      loadedOnDeviceRuntime: ref.read(
        onDeviceEngineProvider.select((s) => s.loadedRuntime),
      ),
    );
  }

  String _fallbackTitleFromMessages(
    List<Message> messages,
    TitleGenerationService titleService,
  ) {
    final userMessage = messages
        .where((m) => m.role == MessageRole.user)
        .firstOrNull;
    if (userMessage == null || userMessage.content.trim().isEmpty) {
      return 'New Chat';
    }
    return titleService.truncateFirstMessageTitle(userMessage.content);
  }

  void _maybeRequestReviewAfterSuccessfulCompletion({
    required Message finalMessage,
    required Server server,
    required ModelInfo? selectedModel,
  }) {
    final modelId =
        selectedModel?.id ??
        ref.read(activeChatTargetProvider).effectiveModelId;

    unawaited(
      ref
          .read(reviewPromptServiceProvider)
          .maybeRequestReviewAfterSuccessfulChat(
            assistantContent: finalMessage.content,
            serverType: server.type,
            modelId: modelId,
            usedCustomPersona: _isUsingCustomPersona(),
          )
          .catchError((Object error, StackTrace stackTrace) {
            Log.error('Review prompt request failed: $error');
            return false;
          }),
    );
  }

  bool _isUsingCustomPersona() {
    final activeConversation = ref.read(conv.activeConversationProvider);
    final personaId = activeConversation?.personaId;
    if (personaId == null) return false;

    final personas = ref.read(personasNotifierProvider).value ?? [];
    return personas.any(
      (persona) => persona.id == personaId && !persona.isBuiltIn,
    );
  }

  Future<void> cancelStream() async {
    final session = _activeSession;
    _clearPendingApproval();
    await session?.detach();
    if (!ref.mounted) return;

    session?.chatService.cancelStream();

    await _saveService?.flush();
    if (!ref.mounted) return;

    final streamingMessage = session?.latestMessage ?? state.streamingMessage;
    if (streamingMessage != null) {
      final finalMessage = _finalizeStreamMessage(
        streamingMessage.copyWith(
          status: MessageStatus.cancelled,
          isProcessing: false,
        ),
        stopReason: 'cancelled',
        session: session,
      );
      await _saveMessage(finalMessage, persist: session?.persisted);
      if (!ref.mounted) return;
      _replaceMessageInState(finalMessage, clearStreaming: true);
    }

    if (!ref.mounted) return;
    state = state.copyWith(isStreaming: false, clearStreaming: true);
    session?.latestMessage = null;
    if (session != null) _endSession(session);
  }

  Future<void> retryLastMessage() async {
    if (state.isCompacting) return;
    if (_blockIfOnDeviceBusy()) return;
    final messages = state.messages;
    if (messages.isEmpty) return;

    final lastAssistantIndex = messages.lastIndexWhere(
      (m) => m.role == MessageRole.assistant,
    );
    if (lastAssistantIndex < 0) return;

    Message? userMessage;
    for (var i = lastAssistantIndex - 1; i >= 0; i--) {
      if (messages[i].role == MessageRole.user) {
        userMessage = messages[i];
        break;
      }
    }
    if (userMessage == null) return;

    final userMessageIndex = messages.indexWhere(
      (m) => m.id == userMessage!.id,
    );
    final messagesToRemove = messages.sublist(userMessageIndex);
    final db = ref.read(databaseProvider);

    for (final msg in messagesToRemove) {
      final query = db.messageBox
          .query(MessageEntity_.id.equals(msg.id))
          .build();
      db.messageBox.removeMany(query.findIds());
      query.close();
    }

    final removedIds = messagesToRemove.map((m) => m.id).toSet();
    final updatedAll = state.allMessages
        .where((m) => !removedIds.contains(m.id))
        .toList();
    state = state.copyWith(
      allMessages: updatedAll,
      messages: messages.sublist(0, userMessageIndex),
      clearStreaming: true,
    );

    await sendMessage(
      userMessage.content,
      attachments: userMessage.attachmentPaths?.map((p) => File(p)).toList(),
    );
  }

  Future<void> continueFromMessage(String messageId) async {
    if (state.isCompacting) return;
    if (_blockIfOnDeviceBusy()) return;
    final messages = state.messages;
    if (messages.isEmpty || messages.last.id != messageId) return;
    final assistant = messages.last;
    if (assistant.role != MessageRole.assistant) return;
    if (state.isStreaming) return;

    final target = ref.read(activeChatTargetProvider);
    final server = target.server;
    final effectiveModelId = target.effectiveModelId;
    if (server == null || effectiveModelId == null) return;
    final chatService = ref.read(chatServiceFactoryProvider)(server);
    if (chatService == null) return;

    final streamingAssistant = assistant.copyWith(
      status: MessageStatus.streaming,
      isProcessing: true,
    );
    final updatedAll = state.allMessages.map((m) {
      return m.id == streamingAssistant.id ? streamingAssistant : m;
    }).toList();
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
      isStreaming: true,
      streamingMessage: streamingAssistant,
      clearError: true,
    );
    final session = _beginSession(
      streamingAssistant.conversationId,
      server,
      chatService,
    );
    session.resetCheckpointMetrics();
    session.updateSavedMetrics(streamingAssistant);
    session.latestMessage = streamingAssistant;

    await _runAssistantStream(
      session,
      streamingAssistant,
      target.selectedModel,
      effectiveModelId: effectiveModelId,
      continueGeneration: true,
      isChainStart: true,
    );
  }

  Future<void> cycleMessageVariant(String messageId, int direction) async {
    if (state.isCompacting) return;
    Message? displayMsg;
    for (final m in state.messages) {
      if (m.id == messageId) {
        displayMsg = m;
        break;
      }
    }
    if (displayMsg == null) return;

    final variants = MessageVariants.variantsForMessage(
      state.allMessages,
      displayMsg,
    );
    if (variants.length <= 1) return;

    final currentIndex = MessageVariants.activeVariantIndex(variants);
    final newIndex = (currentIndex + direction).clamp(0, variants.length - 1);
    if (newIndex == currentIndex) return;

    final groupId = MessageVariants.groupId(displayMsg);
    final targetId = variants[newIndex].id;
    final updatedAll = state.allMessages.map((message) {
      if (MessageVariants.groupId(message) != groupId) return message;
      return message.copyWith(isActiveVariant: message.id == targetId);
    }).toList();

    for (final message in updatedAll.where(
      (m) => MessageVariants.groupId(m) == groupId,
    )) {
      await _saveMessage(message);
    }
    _setAllMessages(updatedAll);
  }

  int _nextVariantIndex(String groupId) {
    final variants = state.allMessages.where(
      (m) => MessageVariants.groupId(m) == groupId,
    );
    if (variants.isEmpty) return 0;
    return variants.map((m) => m.variantIndex).reduce((a, b) => a > b ? a : b) +
        1;
  }

  Future<void> retryMessage(String messageId) async {
    if (state.isCompacting) return;
    if (_blockIfOnDeviceBusy()) return;
    if (state.isStreaming || _isRegenerating) return;
    _isRegenerating = true;
    try {
      final messageIndex = state.messages.indexWhere((m) => m.id == messageId);
      if (messageIndex == -1) return;

      final message = state.messages[messageIndex];
      if (message.role != MessageRole.assistant) return;

      if (messageIndex > 0 &&
          state.messages[messageIndex - 1].role == MessageRole.user) {
        final userMessage = state.messages[messageIndex - 1];
        final groupId = MessageVariants.groupId(message);

        final deactivated = state.allMessages.map((m) {
          if (MessageVariants.groupId(m) != groupId) return m;
          return m.copyWith(isActiveVariant: false);
        }).toList();
        for (final m in deactivated.where(
          (x) => MessageVariants.groupId(x) == groupId,
        )) {
          await _saveMessage(m);
        }
        state = state.copyWith(allMessages: deactivated);

        await _regenerateAssistant(
          userMessage,
          variantGroupId: groupId,
          threadOrder: message.threadOrder,
          variantIndex: _nextVariantIndex(groupId),
        );
      }
    } finally {
      _isRegenerating = false;
    }
  }

  Future<void> _regenerateAssistant(
    Message userMessage, {
    required String variantGroupId,
    required int threadOrder,
    required int variantIndex,
  }) async {
    if (_blockIfOnDeviceBusy()) return;
    final target = ref.read(activeChatTargetProvider);
    final selectedModel = target.selectedModel;
    final server = target.server;
    final effectiveModelId = target.effectiveModelId;
    if (server == null ||
        effectiveModelId == null ||
        _activeConversationId == null) {
      return;
    }

    await _abortStreamImmediately();
    if (!ref.mounted) return;

    final assistantMessage = Message(
      id: generateUuidV4(),
      conversationId: _activeConversationId!,
      role: MessageRole.assistant,
      content: '',
      createdAt: DateTime.now(),
      status: MessageStatus.streaming,
      modelId: effectiveModelId,
      variantGroupId: variantGroupId,
      variantIndex: variantIndex,
      threadOrder: threadOrder,
      isActiveVariant: true,
      parentMessageId: userMessage.id,
    );

    final updatedAll = [...state.allMessages, assistantMessage];
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
      isStreaming: true,
      streamingMessage: assistantMessage,
      clearError: true,
    );
    final chatService = ref.read(chatServiceFactoryProvider)(server);
    if (chatService == null) {
      state = state.copyWith(
        isStreaming: false,
        errorMessage: 'No chat service available',
        clearStreaming: true,
      );
      return;
    }
    final session = _beginSession(
      assistantMessage.conversationId,
      server,
      chatService,
    );
    await _saveMessage(assistantMessage, persist: session.persisted);

    session.resetCheckpointMetrics();
    session.updateSavedMetrics(assistantMessage);

    await _runAssistantStream(
      session,
      assistantMessage,
      selectedModel,
      effectiveModelId: effectiveModelId,
      isChainStart: true,
    );
  }

  /// After successful tool execution (issue #77), build `tool` role messages
  /// for each completed tool event — plus the per-chain web budget skip
  /// failures whose error text tells the model to wrap up — persist them,
  /// and re-issue the chat completion so the model can produce the final
  /// answer.
  ///
  /// The assistant message emitted in the first turn has its `toolCalls`
  /// field populated with the executed results, plus matching `MessageRole.tool`
  /// messages are appended right after it so the OpenAI-compatible protocol
  /// gets the `tool_call_id` ↔ `tool_calls[].id` pairing the model needs to
  /// continue the turn.
  Future<void> _sendFollowupWithToolResults({
    required Message previousAssistant,
    required List<ToolEvent> toolEvents,
    Set<String> failureFeedbackEventIds = const {},
    String? attachedScreenshotId,
    required Server server,
    required ModelInfo? selectedModel,
    required String effectiveModelId,
    required ChatService chatService,
    required ChatParameters chatParams,
    required List<ToolDefinition> tools,
    required List<McpIntegration>? integrations,
    required String streamConvId,
    required bool isCurrentContext,
  }) async {
    if (!ref.mounted) return;

    // Feedback rows: completed results AND the per-chain web budget skip
    // failures — the overdrawn call's error text tells the model to wrap
    // the turn up with what it already fetched. Everything else (plain
    // loop failures, rejections) stays out of the feedback path.
    final feedback = toolEvents
        .where(
          (e) =>
              e.status == ToolEventStatus.completed ||
              isWebBudgetSkipFailure(e) ||
              (e.status == ToolEventStatus.failed &&
                  failureFeedbackEventIds.contains(e.eventId)),
        )
        .toList();
    if (feedback.isEmpty) return;

    // Synthesize stable tool-call IDs that match between the assistant
    // message's `tool_calls[].id` and the tool role message's `tool_call_id`.
    // The streaming-side `ToolCallData` doesn't carry an OpenAI `id`, so we
    // mint one here and reuse it on both sides.
    String toolCallIdFor(ToolEvent event) {
      final uniqueSuffix = event.eventId.isNotEmpty
          ? event.eventId
          : '${event.toolName}_${event.timestamp.microsecondsSinceEpoch}';
      return 'call_${uniqueSuffix}_${event.status.name}';
    }

    final toolCallEntries = feedback
        .map(
          (e) => msg_model.ToolCallData(
            id: toolCallIdFor(e),
            toolName: e.toolName,
            arguments: e.arguments ?? const {},
            result: e.result,
          ),
        )
        .toList();

    final assistantWithToolCalls = previousAssistant.copyWith(
      toolCalls: toolCallEntries,
      stopReason: 'tool_use',
    );
    await _saveMessage(assistantWithToolCalls);
    if (!ref.mounted) return;
    if (isCurrentContext) {
      _replaceMessageInAll(assistantWithToolCalls, clearStreaming: true);
    }

    final toolMessages = feedback.map((e) {
      final callId = toolCallIdFor(e);
      return Message(
        id: 'tool_${callId}_${e.timestamp.microsecondsSinceEpoch}',
        conversationId: previousAssistant.conversationId,
        role: MessageRole.tool,
        content: e.result ?? e.error ?? '',
        createdAt: e.timestamp,
        status: MessageStatus.complete,
        toolCallId: callId,
        toolSessionId: previousAssistant.toolSessionId,
        parentMessageId: previousAssistant.id,
        threadOrder: previousAssistant.threadOrder + 0,
        variantGroupId: previousAssistant.variantGroupId,
        variantIndex: previousAssistant.variantIndex,
        isActiveVariant: false,
      );
    }).toList();

    for (final tm in toolMessages) {
      await _saveMessage(tm);
    }

    if (!ref.mounted) return;

    // The chain tail REPLACES the turn's answer in the variant system:
    // tool-chain rounds are timeline steps, not variants. Demote the round
    // this chain continues so the resolver keeps exactly one visible
    // assistant row per turn — the newest one. The persisted row already
    // carries this round's `toolCalls` (saved above).
    final demotedRound = assistantWithToolCalls.copyWith(
      isActiveVariant: false,
    );
    await _saveMessage(demotedRound);
    if (!ref.mounted) return;

    // Persist the assistant+tool messages into state.allMessages so future
    // `_buildCompactedMessages(...)` calls (used by the follow-up
    // stream) include them. Without this the next request would be missing
    // the tool history and the model would re-emit the same tool call.
    final newAll = [
      ...state.allMessages.map(
        (m) => m.id == demotedRound.id ? demotedRound : m,
      ),
      ...toolMessages,
    ];
    final activeTimeline = MessageVariants.resolveActiveTimeline(newAll);
    state = state.copyWith(allMessages: newAll, messages: activeTimeline);

    // Create a new assistant message that will receive the model's final
    // answer. It shares the variant group AND variant index with the round
    // it continues: the resolver's convention is one active row per group,
    // so this tail (already the only active row of the group once the
    // previous round is demoted) becomes the turn's single answer.
    // Its parent points at the round's own parent, keeping the chain flat —
    // every round of the turn sits beside the others as a sibling so
    // "one active per group" is what actually hides the older rounds.
    final continuationThreadOrder = MessageVariants.nextThreadOrder(
      state.allMessages,
    );
    final continuationMessage = Message(
      id: generateUuidV4(),
      conversationId: previousAssistant.conversationId,
      role: MessageRole.assistant,
      content: '',
      createdAt: DateTime.now(),
      status: MessageStatus.streaming,
      modelId: effectiveModelId,
      variantGroupId: previousAssistant.variantGroupId,
      variantIndex: previousAssistant.variantIndex,
      threadOrder: continuationThreadOrder,
      isActiveVariant: true,
      // An attached screenshot row re-roots the chain: the image row sits
      // between the demoted round and the follow-up tail so the resolver's
      // parent walk keeps BOTH on the active timeline.
      parentMessageId:
          attachedScreenshotId ?? previousAssistant.parentMessageId,
    );

    final newAllWithAssistant = [...newAll, continuationMessage];
    state = state.copyWith(
      allMessages: newAllWithAssistant,
      messages: MessageVariants.resolveActiveTimeline(newAllWithAssistant),
      isStreaming: true,
      streamingMessage: continuationMessage,
      clearStreaming: false,
    );
    final session = _beginSession(
      continuationMessage.conversationId,
      server,
      chatService,
    );
    await _saveMessage(continuationMessage, persist: session.persisted);
    if (!ref.mounted) return;

    // Reuse the streaming logic — `_runAssistantStream` builds the API
    // message list from state, which now contains the tool history, and
    // will issue a fresh chat completion. If the model emits another tool
    // call, the same onDone flow will execute it again until the model
    // yields a final answer or `maxIterations` (enforced inside
    // `ToolExecutionLoop`) is reached.
    await _runAssistantStream(
      session,
      continuationMessage,
      selectedModel,
      effectiveModelId: effectiveModelId,
    );
  }

  /// Executes the tool calls collected from one assistant turn's stream.
  /// The first send collects them locally; continuation streams collect
  /// them on `session.collectedToolCalls`. Completed results — plus the
  /// per-chain web budget skip failures — are fed back via
  /// `_sendFollowupWithToolResults` so multi-hop chains (search ->
  /// fetch -> answer) keep running the model's next tool calls.
  ///
  /// Returns null when MCP is off or nothing was collected (caller proceeds
  /// with its own bookkeeping), otherwise the possibly toolEvents-merged
  /// final message plus `followUpStarted`.
  Future<CollectedToolCallsOutcome?> _executeCollectedToolCalls({
    required List<ToolCallData> collectedToolCalls,
    required Message finalizedMessage,
    required bool isChainStart,
    required bool mcpEnabled,
    required String initialUserMessage,
    required GenerationSession session,
    required Server server,
    required ModelInfo? selectedModel,
    required String effectiveModelId,
    required ChatService chatService,
    required ChatParameters chatParams,
    required List<ToolDefinition> tools,
    required List<McpIntegration>? integrations,
    required String streamConvId,
    required bool isCurrentContext,
  }) async {
    if (!mcpEnabled || collectedToolCalls.isEmpty) return null;

    var finalMessage = finalizedMessage;
    try {
      // Split collected tool calls into:
      //  - `serverExecuted`: calls whose output the server already
      //    populated (e.g. LM Studio's native /api/v1/chat runs MCP tools
      //    server-side). These must NOT be re-executed by the client.
      //  - `clientExecuted`: calls that arrived without output
      //    (OpenAI-compatible streaming tool calls). These are run by
      //    ToolExecutionLoop as before.
      final dedupedCalls = <String, ToolCallData>{};
      for (final tc in collectedToolCalls) {
        dedupedCalls[tc.tool] = tc;
      }
      final allCalls = dedupedCalls.values.toList();
      final serverExecuted = allCalls.where((tc) => tc.output != null).toList();
      final clientExecuted = allCalls.where((tc) => tc.output == null).toList();

      final toolEvents = <ToolEvent>[];

      if (serverExecuted.isNotEmpty) {
        final sessionId = DateTime.now().millisecondsSinceEpoch.toString();
        for (final tc in serverExecuted) {
          final eventId = '${sessionId}_1_${tc.tool}.server_executed';
          toolEvents.add(
            ToolEvent(
              eventId: eventId,
              timestamp: DateTime.now(),
              status: ToolEventStatus.completed,
              toolName: tc.tool,
              providerType: ToolProviderType.lmStudioServer,
              arguments: tc.arguments,
              result: tc.output,
            ),
          );
        }
      }

      final failureFeedbackEventIds = <String>{};
      if (clientExecuted.isNotEmpty && ref.mounted) {
        final registry = ref.read(toolRegistryProvider);
        final adapter = createAdapterForServerType(server.type);

        final preParsedCalls = clientExecuted
            .map(
              (tc) => ParsedToolCall(
                id: tc.tool,
                name: tc.tool,
                arguments: tc.arguments,
              ),
            )
            .toList();

        // Per-chain web-turn budget: one reply (the head assistant row and
        // its continuation rounds) shares counters keyed by the chain
        // token. A chain start resets; continuations inherit the budget so
        // over-burning chains stop at the lookup layer instead of draining
        // anonymous keyless vendors. Non-local-web names pass through.
        final chainKey = WebToolBudget.chainKeyFor(finalMessage);
        final budget = ref.read(webToolBudgetProvider);
        if (isChainStart) {
          budget.reset(chainKey);
          _toolFailureFeedback.reset(chainKey);
        }

        final ownedTools = {
          for (final tool in await registry.listTools()) tool.name: tool,
        };
        bool isLocalWebSearch(String name) =>
            name == 'web.search' &&
            ownedTools[name]?.providerRef == webMcpServerUrl;
        bool isLocalWebFetch(String name) =>
            name == 'web.fetch' &&
            ownedTools[name]?.providerRef == webMcpServerUrl;

        final executableCalls = <ParsedToolCall>[];
        final overdrawnCalls = <ParsedToolCall>[];
        for (final call in preParsedCalls) {
          final isSearch = isLocalWebSearch(call.name);
          final isWeb = isSearch || isLocalWebFetch(call.name);
          if (!isWeb || budget.allow(chainKey, isSearch: isSearch)) {
            executableCalls.add(call);
          } else {
            // Denied WITHOUT executing: nothing is recorded, but the model
            // still gets a readable failure instead of a network call.
            overdrawnCalls.add(call);
          }
        }

        final loop = ToolExecutionLoop(
          adapter: adapter,
          registry: registry,
          onRequestApproval: (call) async {
            final settings = ref.read(settingsProvider);
            final policy = ref.read(toolApprovalPolicyProvider);
            if (policy.isAlwaysApproved(
              conversationId: finalMessage.conversationId,
              toolName: call.name,
              args: call.arguments,
            )) {
              return true;
            }
            if (await shouldAutoApproveTool(
              call.name,
              args: call.arguments,
              webToolsEnabled: settings.webToolsEnabled,
              terminalToolsEnabled: settings.terminalToolsEnabled,
              deviceToolsEnabled: settings.deviceToolsEnabled,
              mailAccountsConnected: settings.mailConnectorAccounts.isNotEmpty,
              skillsEnabled: settings.skillsEnabled,
              backgroundTasksEnabled: settings.backgroundTasksEnabled,
              notificationToolsEnabled: settings.notificationToolsEnabled,
              allowAllTools: settings.autoApproveAllTools,
              registry: registry,
              whitelist: TerminalWhitelist(settings.toolWhitelist),
            )) {
              return true;
            }
            final completer = Completer<ToolApprovalDecision>();
            final approval = PendingToolApproval(
              id: generateUuidV4(),
              conversationId: finalMessage.conversationId,
              toolCall: call,
              completer: completer,
            );
            _pendingToolApproval = approval;
            if (ref.mounted) {
              state = state.copyWith(pendingToolApproval: approval);
            }
            _startApprovalActionPoll(approval.id);
            final onChat = WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed &&
                _activeConversationId == finalMessage.conversationId;
            if (!onChat) {
              final conversation = ref
                  .read(conv.conversationsProvider)
                  .value
                  ?.where((c) => c.id == finalMessage.conversationId)
                  .firstOrNull;
              unawaited(
                ref
                    .read(toolApprovalNotifierProvider)
                    .show(
                      approvalId: approval.id,
                      conversationId: finalMessage.conversationId,
                      conversationTitle: conversation?.title ?? 'LocalMind',
                      toolName: call.name,
                      arguments: call.arguments,
                    )
                    .catchError((Object error, StackTrace stack) {
                      Log.warning('Tool approval notification failed: $error');
                    }),
              );
            }

            final result = await completer.future;

            _pendingToolApproval = null;
            if (ref.mounted) {
              state = state.copyWith(clearPendingApproval: true);
            }

            return result != ToolApprovalDecision.deny;
          },
        );

        final loopResult = await loop.run(
          initialUserMessage: initialUserMessage,
          assistantContent: finalMessage.content,
          preParsedCalls: executableCalls,
        );

        // Every EXECUTED call consumes budget — successful or failed.
        for (final call in executableCalls) {
          if (isLocalWebSearch(call.name)) {
            budget.record(chainKey, isSearch: true);
          } else if (isLocalWebFetch(call.name)) {
            budget.record(chainKey, isSearch: false);
          }
        }

        if (loopResult.events.isNotEmpty) {
          toolEvents.addAll(loopResult.events);
        }

        // Plain failures (network errors, timeouts) are fed back too, so the
        // model can retry or choose an alternate source instead of the turn
        // ending on the failed tool row. Bounded per tool per chain so a
        // broken tool cannot loop forever.
        for (final event in toolEvents) {
          if (event.status != ToolEventStatus.failed) continue;
          if (isWebBudgetSkipFailure(event)) continue;
          if (!_toolFailureFeedback.allow(chainKey, event.toolName)) continue;
          _toolFailureFeedback.record(chainKey, event.toolName);
          failureFeedbackEventIds.add(event.eventId);
        }

        // Skipped overdraws surface as failed tool events so the tool rows
        // stay readable AND the failure text flows to the model through
        // the same tool-message feedback path.
        for (final call in overdrawnCalls) {
          final counts = budget.countsFor(chainKey);
          toolEvents.add(
            ToolEvent(
              eventId:
                  '${chainKey}_skip_${call.name}'
                  '_${budget.nextSkipSequence(chainKey)}',
              timestamp: DateTime.now(),
              status: ToolEventStatus.failed,
              toolName: call.name,
              providerType: ToolProviderType.mcp,
              providerRef: webMcpServerUrl,
              arguments: call.arguments,
              error: webBudgetExhaustedMessage(
                searches: counts.searches,
                fetches: counts.fetches,
              ),
            ),
          );
        }
      }

      if (toolEvents.isNotEmpty) {
        finalMessage = finalMessage.copyWith(toolEvents: toolEvents);
      }

      // A completed `apps.screenshot` embeds the saved capture as a
      // `[path=<abs>]` marker. Attach that image as a user-role row (saved
      // + injected, no generation — the same mechanics as
      // `insertMessageWithoutGenerating`) so the follow-up request below
      // carries the image to the vision-capable model. If the result
      // carries no readable marker, nothing extra is inserted: the tool
      // text alone tells the model what happened.
      Message? attachedScreenshotRow;
      if (ref.mounted) {
        final completedScreenshot = toolEvents
            .where(
              (e) =>
                  e.status == ToolEventStatus.completed &&
                  e.toolName == 'apps.screenshot',
            )
            .lastOrNull;
        if (completedScreenshot != null) {
          try {
            attachedScreenshotRow = await _insertScreenshotAttachmentRow(
              completedScreenshot,
              previousAssistant: finalMessage,
            );
          } catch (attachError) {
            Log.error('Screenshot attachment insert failed: $attachError');
          }
        }
      }

      // After successful tool execution the chat must continue: the model
      // has emitted a tool call, the client (or server) executed it, and now
      // we need to send a follow-up chat completion containing the tool-role
      // result(s) so the model can produce the final answer. Without this,
      // the conversation just ends as soon as the tool returns — issue #77.
      final completedResults = toolEvents
          .where((e) => e.status == ToolEventStatus.completed)
          .toList();
      final budgetSkips = toolEvents.where(isWebBudgetSkipFailure).toList();
      if (ref.mounted &&
          (completedResults.isNotEmpty ||
              budgetSkips.isNotEmpty ||
              failureFeedbackEventIds.isNotEmpty)) {
        await _sendFollowupWithToolResults(
          previousAssistant: finalMessage,
          toolEvents: toolEvents,
          failureFeedbackEventIds: failureFeedbackEventIds,
          attachedScreenshotId: attachedScreenshotRow?.id,
          server: server,
          selectedModel: selectedModel,
          effectiveModelId: effectiveModelId,
          chatService: chatService,
          chatParams: chatParams,
          tools: tools,
          integrations: integrations,
          streamConvId: streamConvId,
          isCurrentContext: isCurrentContext,
        );
        // The follow-up owns this turn from here on: it already persisted
        // the final round (toolCalls + demoted variant flag) itself and
        // re-issuing `_saveMessage(finalMessage)` here would overwrite that
        // row with the stale active copy, resurrecting the demoted round.
        //
        // This turn's stream is done and the follow-up owns the chain on its
        // own session — `_sendFollowupWithToolResults` already began it via
        // `_beginSession`, which REPLACED this session's map entry (and
        // detached it). End this turn's session once the handoff has
        // happened: the `identical` guard in `_endSession` protects the
        // newer follow-up session from being removed. Without this, a
        // handoff that did not reach the follow-up's `_beginSession` (e.g.
        // an unmounted notifier) would leave this session mapped forever.
        _endSession(session);
        session.latestMessage = null;
        return CollectedToolCallsOutcome(
          finalMessage: finalMessage,
          followUpStarted: true,
        );
      }
    } catch (e) {
      Log.error('Tool execution loop failed: $e');
      // A follow-up that failed after registering its own session must not
      // leave it running forever.
      final followUp = _sessions[session.conversationId];
      if (followUp != null && !identical(followUp, session)) {
        await followUp.detach();
        _endSession(followUp);
      }
    }
    return CollectedToolCallsOutcome(
      finalMessage: finalMessage,
      followUpStarted: false,
    );
  }

  /// Mirrors `insertMessageWithoutGenerating` for a completed screenshot
  /// tool call: parses the `[path=<abs>]` marker out of [event]'s result,
  /// saves the file into the attachments dir and injects a user-role row.
  /// The row parents to [previousAssistant]'s PARENT (not its tail) so the
  /// variant resolver keeps it on the active timeline, and the caller hands
  /// its id to `_sendFollowupWithToolResults` to re-root the continuation.
  /// Missing marker or vanished file short-circuit silently — the tool text
  /// still reached the model.
  Future<Message?> _insertScreenshotAttachmentRow(
    ToolEvent event, {
    required Message previousAssistant,
  }) async {
    final path = parseScreenshotAttachPath(event.result ?? '');
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;

    final package = (event.arguments?['package'] as String?)?.trim() ?? '';
    final label = package.isEmpty ? 'screen' : package;
    final content = '📸 [screenshot of $label]';

    final appDir = await ref.read(storageDirectoryProvider.future);
    final attachmentsDir = Directory('${appDir.path}/attachments');
    if (!await attachmentsDir.exists()) {
      await attachmentsDir.create(recursive: true);
    }
    final savedPath = await AttachmentHelpers.saveAttachment(
      file,
      attachmentsDir,
    );
    if (savedPath == null) return null;

    final threadOrder = MessageVariants.nextThreadOrder(state.messages);
    final message = Message(
      id: generateUuidV4(),
      conversationId: previousAssistant.conversationId,
      role: MessageRole.user,
      content: content,
      createdAt: DateTime.now(),
      status: MessageStatus.complete,
      attachmentPaths: [savedPath],
      variantGroupId: generateUuidV4(),
      variantIndex: 0,
      threadOrder: threadOrder,
      isActiveVariant: true,
      parentMessageId: previousAssistant.parentMessageId,
    );

    final updatedAll = [...state.allMessages, message];
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
      clearError: true,
    );
    await _saveMessage(message);
    if (!ref.mounted) return message;

    if (!_isInMemoryChat && _currentConversationId != null) {
      final timeline = state.messages;
      await ref
          .read(conv.conversationsProvider.notifier)
          .syncConversationStats(
            _currentConversationId!,
            messageCount: timeline.length,
            characterCount: timeline.fold<int>(
              0,
              (sum, message) => sum + message.content.length,
            ),
            preview: content,
          );
    }
    return message;
  }

  Future<void> _runAssistantStream(
    GenerationSession session,
    Message assistantMessage,
    ModelInfo? selectedModel, {
    required String effectiveModelId,
    bool continueGeneration = false,
    bool isChainStart = false,
  }) async {
    final server = session.server;
    final chatService = session.chatService;
    final chatParams = ref.read(chatParamsProvider);

    final memoriesSection = await _buildMemoriesSection(state.messages);
    final messagesForApi = await _buildCompactedMessages(
      selectedModel: selectedModel,
      assistantMessage: assistantMessage,
      continueGeneration: continueGeneration,
      server: server,
      effectiveModelId: effectiveModelId,
      chatService: chatService,
      memoriesSection: memoriesSection,
    );

    try {
      session.resetStreamMetrics();

      String reasoningContent = '';
      var streamingAssistantMessage = assistantMessage;
      session.latestMessage = streamingAssistantMessage;
      var isFirstContinueChunk = continueGeneration;

      final mcpConfig = ref.read(chatMcpConfigProvider);
      final activeIntegrations = mcpConfig.integrations
          .where((i) => i.enabled)
          .toList();
      final integrations = mcpConfig.enabled && activeIntegrations.isNotEmpty
          ? activeIntegrations
          : null;

      final registry = ref.read(toolRegistryProvider);
      final tools = mcpConfig.enabled
          ? await registry.listTools()
          : const <ToolDefinition>[];

      bool stateNeedsUpdate = false;
      bool streamHadError = false;

      void updateUiState() {
        if (!stateNeedsUpdate) return;
        stateNeedsUpdate = false;
        if (_activeConversationId == assistantMessage.conversationId) {
          state = state.copyWith(streamingMessage: streamingAssistantMessage);
        }
      }

      if (session.cancelled) return;

      session.uiUpdateTimer = Timer.periodic(const Duration(milliseconds: 80), (
        _,
      ) {
        updateUiState();
      });

      session.subscription = chatService
          .sendMessage(
            server: server,
            modelId: effectiveModelId,
            messages: messagesForApi,
            params: chatParams,
            integrations: integrations,
            tools: tools,
            continueGeneration: continueGeneration,
          )
          .listen(
            (response) async {
              if (session.cancelled || !ref.mounted) return;
              final streamConvId = assistantMessage.conversationId;
              final isCurrentContext = _activeConversationId == streamConvId;

              switch (response.type) {
                case ChatResponseType.message:
                  if (response.content?.isNotEmpty ?? false) {
                    session.noteFirstToken();
                  }
                  var delta = response.content ?? '';
                  if (isFirstContinueChunk && delta.isNotEmpty) {
                    isFirstContinueChunk = false;
                    final existing = streamingAssistantMessage.content;
                    if (existing.isNotEmpty &&
                        !RegExp(
                          r'[\s\p{P}]$',
                          unicode: true,
                        ).hasMatch(existing) &&
                        !RegExp(r'^[\s\p{P}]', unicode: true).hasMatch(delta)) {
                      delta = ' $delta';
                    }
                  }
                  streamingAssistantMessage = streamingAssistantMessage
                      .copyWith(
                        content: streamingAssistantMessage.content + delta,
                        isProcessing: false,
                      );
                  session.latestMessage = streamingAssistantMessage;
                  session.chunkCount++;
                  if (session.persisted &&
                      session.shouldCheckpointSave(streamingAssistantMessage)) {
                    _saveService?.enqueue(streamingAssistantMessage);
                    session.updateSavedMetrics(streamingAssistantMessage);
                    session.resetCheckpointMetrics();
                  }
                  stateNeedsUpdate = true;
                  break;
                case ChatResponseType.reasoning:
                  if (response.reasoningContent?.isNotEmpty ?? false) {
                    session.noteFirstToken();
                  }
                  reasoningContent += response.reasoningContent ?? '';
                  streamingAssistantMessage = streamingAssistantMessage
                      .copyWith(
                        reasoningContent: reasoningContent,
                        isProcessing: false,
                      );
                  session.latestMessage = streamingAssistantMessage;
                  session.chunkCount++;
                  if (session.persisted &&
                      session.shouldCheckpointSave(streamingAssistantMessage)) {
                    _saveService?.enqueue(streamingAssistantMessage);
                    session.updateSavedMetrics(streamingAssistantMessage);
                    session.resetCheckpointMetrics();
                  }
                  stateNeedsUpdate = true;
                  break;
                case ChatResponseType.processing:
                  streamingAssistantMessage = streamingAssistantMessage
                      .copyWith(isProcessing: true);
                  session.latestMessage = streamingAssistantMessage;
                  stateNeedsUpdate = true;
                  break;
                case ChatResponseType.timeoutError:
                case ChatResponseType.error:
                  streamHadError = true;
                  session.cancelUiTimer();
                  streamingAssistantMessage = _finalizeStreamMessage(
                    streamingAssistantMessage.copyWith(
                      status: MessageStatus.error,
                      errorMessage: response.content,
                      isProcessing: false,
                    ),
                    stopReason: 'error',
                    session: session,
                  );
                  await _saveMessage(
                    streamingAssistantMessage,
                    persist: session.persisted,
                  );
                  if (ref.mounted) {
                    if (isCurrentContext) {
                      _replaceMessageInAll(
                        streamingAssistantMessage,
                        clearStreaming: true,
                      );
                      state = state.copyWith(
                        isStreaming: false,
                        clearStreaming: true,
                      );
                    }
                    _endSession(session);
                  }
                  break;
                case ChatResponseType.toolCall:
                  // Multi-hop: a continuation stream can emit NEW tool
                  // calls. Accumulate them on the session exactly like the
                  // first send does, so onDone executes them instead of
                  // silently dropping them.
                  if (response.toolCall != null) {
                    final calls = session.collectedToolCalls ??=
                        <ToolCallData>[];
                    calls.add(response.toolCall!);
                  }
                  break;
                case ChatResponseType.done:
                  if (response.stats != null) {
                    session.stats = response.stats;
                  }
                  break;
                default:
                  break;
              }
            },
            onDone: () async {
              session.cancelUiTimer();
              if (streamHadError) {
                // The error branch already finalised the message and
                // stopped streaming — do not overwrite the error state
                // with a successful complete message.
                return;
              }
              final streamConvId = assistantMessage.conversationId;
              final isCurrentContext = _activeConversationId == streamConvId;

              var finalMessage = _finalizeStreamMessage(
                streamingAssistantMessage.copyWith(
                  status: MessageStatus.complete,
                  isProcessing: false,
                ),
                stopReason: 'complete',
                session: session,
              );

              // Multi-hop: the continuation stream may have emitted NEW
              // tool calls. Run the same shared tool-execution block the
              // first send uses and, when its follow-up takes over the
              // chain, bail out of this turn's own bookkeeping.
              final toolOutcome = await _executeCollectedToolCalls(
                collectedToolCalls:
                    session.collectedToolCalls ?? const <ToolCallData>[],
                finalizedMessage: finalMessage,
                isChainStart: isChainStart,
                mcpEnabled: mcpConfig.enabled,
                initialUserMessage: finalMessage.content,
                session: session,
                server: server,
                selectedModel: selectedModel,
                effectiveModelId: effectiveModelId,
                chatService: chatService,
                chatParams: chatParams,
                tools: tools,
                integrations: integrations,
                streamConvId: streamConvId,
                isCurrentContext: isCurrentContext,
              );
              if (toolOutcome != null) {
                finalMessage = toolOutcome.finalMessage;
                if (toolOutcome.followUpStarted) {
                  return;
                }
              }

              await _saveMessage(finalMessage, persist: session.persisted);
              if (!ref.mounted) return;
              if (isCurrentContext) {
                _replaceMessageInAll(finalMessage, clearStreaming: true);
                state = state.copyWith(
                  isStreaming: false,
                  clearStreaming: true,
                );
                _maybeAutoGenerateTitleAfterFirstReply();
              }
              if (ref.mounted) {
                _endSession(session);
              }
              await _syncConversationStatsAfterGeneration(
                streamConvId,
                finalMessage,
                isCurrentContext: isCurrentContext,
              );
              if (!ref.mounted) return;
              _maybeRequestReviewAfterSuccessfulCompletion(
                finalMessage: finalMessage,
                server: server,
                selectedModel: selectedModel,
              );

              // Auto-speak: read the response aloud if the setting is
              // enabled and voice mode is not already handling TTS.
              if (ref.mounted) {
                final autoSpeak = ref.read(settingsProvider).autoSpeakEnabled;
                final voiceActive =
                    ref.read(voiceModeProvider).phase != VoiceModePhase.idle;
                // Don't read a background reply aloud over another chat.
                if (autoSpeak &&
                    !voiceActive &&
                    _activeConversationId == finalMessage.conversationId &&
                    finalMessage.content.trim().isNotEmpty) {
                  ref
                      .read(ttsProvider.notifier)
                      .speak(
                        finalMessage.content,
                        messageId: finalMessage.id,
                        conversationId: finalMessage.conversationId,
                      );
                }
              }
            },
            onError: (Object error, StackTrace stackTrace) async {
              Log.error('Stream error: $error');
              session.cancelUiTimer();
              final isCurrentContext =
                  _activeConversationId == assistantMessage.conversationId;
              final errorMessage = streamingAssistantMessage.copyWith(
                status: MessageStatus.error,
                errorMessage: error.toString(),
                isProcessing: false,
              );
              await _saveMessage(errorMessage, persist: session.persisted);
              if (!ref.mounted) return;
              if (isCurrentContext) {
                _replaceMessageInAll(errorMessage, clearStreaming: true);
                state = state.copyWith(
                  isStreaming: false,
                  clearStreaming: true,
                  errorMessage: error.toString(),
                );
              }
              if (ref.mounted) {
                _endSession(session);
              }
            },
          );
    } catch (e) {
      if (!ref.mounted) return;
      state = state.copyWith(
        isStreaming: false,
        errorMessage: e.toString(),
        clearStreaming: true,
      );
      _endSession(session);
    }
  }

  void _replaceMessageInAll(Message message, {bool clearStreaming = false}) {
    if (!ref.mounted) return;
    final updatedAll = state.allMessages.map((m) {
      return m.id == message.id ? message : m;
    }).toList();
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
      streamingMessage: clearStreaming ? null : message,
      clearStreaming: clearStreaming,
    );
  }

  Future<void> editAssistantMessage(String messageId, String newContent) async {
    if (state.isCompacting) return;
    final messageIndex = state.messages.indexWhere((m) => m.id == messageId);
    if (messageIndex == -1) return;

    final message = state.messages[messageIndex];
    if (message.role != MessageRole.assistant) return;
    if (newContent.trim().isEmpty) return;
    if (newContent == message.content) return;

    final updated = message.copyWith(
      content: newContent,
      status: MessageStatus.complete,
    );
    await _saveMessage(updated);
    _replaceMessageInAll(updated);
  }

  Future<void> branchFromMessage(String messageId) async {
    if (state.isCompacting) return;
    final messageIndex = state.messages.indexWhere((m) => m.id == messageId);
    if (messageIndex == -1) return;

    final activeConv = ref.read(conv.activeConversationProvider);
    if (activeConv == null) return;

    final messagesToCopy = state.messages.sublist(0, messageIndex + 1);
    final branchTitle = activeConv.title.length > 40
        ? '${activeConv.title.substring(0, 40)}...'
        : activeConv.title;

    final newConversation = await ref
        .read(conv.conversationsProvider.notifier)
        .createConversation(
          title: '$branchTitle (branch)',
          personaId: activeConv.personaId,
          systemPrompt: activeConv.systemPrompt,
          serverId: activeConv.serverId,
          modelId: activeConv.modelId,
          mcpEnabled: activeConv.mcpEnabled,
        );

    if (activeConv.temperature != null ||
        activeConv.topP != null ||
        activeConv.maxTokens != null ||
        activeConv.contextLength != null) {
      await ref
          .read(conv.conversationsProvider.notifier)
          .updateChatParams(
            newConversation.id,
            temperature: activeConv.temperature,
            topP: activeConv.topP,
            maxTokens: activeConv.maxTokens,
            contextLength: activeConv.contextLength,
          );
    }

    for (final msg in messagesToCopy) {
      final copied = msg.copyWith(
        id: generateUuidV4(),
        conversationId: newConversation.id,
      );
      await _saveMessage(copied);
    }

    final lastMessage = messagesToCopy.last;
    final preview = lastMessage.content.length > 100
        ? '${lastMessage.content.substring(0, 100)}...'
        : lastMessage.content;

    await ref
        .read(conv.conversationsProvider.notifier)
        .updatePreview(
          newConversation.id,
          preview,
          DateTime.now(),
          messageCount: messagesToCopy.length,
          characterCount: messagesToCopy.fold<int>(
            0,
            (sum, message) => sum + message.content.length,
          ),
        );

    final refreshedConversations = ref.read(conv.conversationsProvider).value;
    final branchedConversation = refreshedConversations?.firstWhere(
      (c) => c.id == newConversation.id,
      orElse: () => newConversation,
    );

    if (branchedConversation != null) {
      await loadConversation(branchedConversation);
    }
  }

  Future<void> deleteMessage(String messageId) async {
    final db = ref.read(databaseProvider);
    final query = db.messageBox
        .query(MessageEntity_.id.equals(messageId))
        .build();
    db.messageBox.removeMany(query.findIds());
    query.close();

    final updatedAll = state.allMessages
        .where((m) => m.id != messageId)
        .toList();
    state = state.copyWith(
      allMessages: updatedAll,
      messages: MessageVariants.resolveActiveTimeline(updatedAll),
    );

    if (_currentConversationId != null) {
      _recomputeConversationTotal(_currentConversationId!);
    }
  }

  Future<void> editMessageSaveOnly(String messageId, String newContent) async {
    final messageIndex = state.messages.indexWhere((m) => m.id == messageId);
    if (messageIndex == -1) return;

    final message = state.messages[messageIndex];
    if (message.role != MessageRole.user) return;
    if (newContent.trim().isEmpty) return;
    if (newContent == message.content) return;

    final updated = message.copyWith(
      content: newContent,
      updatedAt: DateTime.now().toUtc(),
    );
    await _saveMessage(updated);
    _replaceMessageInAll(updated);
  }

  Future<void> generateResponseForLastUser() async {
    if (_blockIfOnDeviceBusy()) return;
    if (state.isStreaming || _isRegenerating) return;
    _isRegenerating = true;
    try {
      final messages = state.messages;
      if (messages.isEmpty || messages.last.role != MessageRole.user) return;

      final userMessage = messages.last;
      await _regenerateAssistant(
        userMessage,
        variantGroupId: generateUuidV4(),
        threadOrder: userMessage.threadOrder + 1,
        variantIndex: 0,
      );
    } finally {
      _isRegenerating = false;
    }
  }

  Future<void> generateAiUserMessage() async {
    if (_blockIfOnDeviceBusy()) return;
    if (state.isStreaming) return;
    if (state.messages.isEmpty) return;

    final target = ref.read(activeChatTargetProvider);
    final server = target.server;
    final modelId = target.effectiveModelId;
    final chatService = ref.read(chatServiceProvider);
    if (server == null || chatService == null || modelId == null) return;

    final generated = await ref
        .read(smartReplyServiceProvider)
        .generateUserMessage(
          chatService: chatService,
          server: server,
          modelId: modelId,
          messages: state.messages,
          params: ref.read(chatParamsProvider),
        );

    if (generated == null || generated.trim().isEmpty) return;
    await sendMessage(generated.trim());
  }

  Future<void> saveTemporaryChatToHistory() async {
    if (!state.isTemporary || state.messages.isEmpty) return;

    final server = ref.read(activeServerProvider);
    if (server == null) return;

    final settings = ref.read(settingsProvider);
    final firstUser = state.messages
        .where((m) => m.role == MessageRole.user)
        .map((m) => m.content.trim())
        .firstWhere((c) => c.isNotEmpty, orElse: () => '');

    final title = settings.autoGenerateTitle
        ? 'New Chat'
        : ref
              .read(titleGenerationServiceProvider)
              .truncateFirstMessageTitle(
                firstUser.isNotEmpty ? firstUser : 'New Chat',
              );

    final preselected = ref.read(selectedPersonasProvider);
    final conversation = await ref
        .read(conv.conversationsProvider.notifier)
        .createConversation(
          title: title,
          serverId: server.id,
          modelId: ref.read(selectedModelProvider)?.id,
          personaId: preselected.isEmpty
              ? null
              : PersonaPromptUtils.joinPersonaIds(
                  preselected.map((p) => p.id).toList(),
                ),
          systemPrompt: preselected.isEmpty
              ? null
              : PersonaPromptUtils.combineSystemPrompts(preselected),
          mcpEnabled: settings.mcpEnabled && settings.newChatMcpEnabled,
          isTemporary: false,
        );

    _currentConversationId = conversation.id;
    _ephemeralConversationId = null;
    state = state.copyWith(isTemporary: false);
    ref
        .read(conv.activeConversationIdProvider.notifier)
        .setActiveConversation(conversation);

    final updatedAll = state.allMessages
        .map((m) => m.copyWith(conversationId: conversation.id))
        .toList();
    _setAllMessages(updatedAll);

    for (final message in updatedAll) {
      await _saveMessage(message);
    }
  }

  Future<void> editMessage(String messageId, String newContent) async {
    if (_blockIfOnDeviceBusy()) return;
    final messageIndex = state.messages.indexWhere((m) => m.id == messageId);
    if (messageIndex == -1) return;

    final message = state.messages[messageIndex];
    if (message.role != MessageRole.user) return;
    if (newContent.trim().isEmpty) return;
    if (newContent == message.content) return;

    final groupId = MessageVariants.groupId(message);
    final deactivated = state.allMessages.map((m) {
      if (MessageVariants.groupId(m) != groupId) return m;
      return m.copyWith(isActiveVariant: false);
    }).toList();
    for (final m in deactivated.where(
      (x) => MessageVariants.groupId(x) == groupId,
    )) {
      await _saveMessage(m);
    }
    state = state.copyWith(allMessages: deactivated);

    final newUser = message.copyWith(
      id: generateUuidV4(),
      content: newContent,
      createdAt: DateTime.now(),
      variantIndex: _nextVariantIndex(groupId),
      isActiveVariant: true,
      parentMessageId: message.parentMessageId,
    );
    await _saveMessage(newUser);
    final updatedAll = [...state.allMessages, newUser];
    _setAllMessages(updatedAll);

    await _regenerateAssistant(
      newUser,
      variantGroupId: generateUuidV4(),
      threadOrder: message.threadOrder + 1,
      variantIndex: 0,
    );
  }

  /// Saves [message] unless it belongs to an in-memory (temporary) chat.
  /// A reply's own saves pass [persist] from its [GenerationSession], because
  /// the open chat may no longer be the chat the reply belongs to.
  Future<void> _saveMessage(Message message, {bool? persist}) async {
    // Check `ref.mounted` before touching `state` (via `_isInMemoryChat`).
    // On a disposed notifier, accessing `state` throws "Cannot use the Ref of
    // NotifierProvider ... after it has been disposed" — see issue #73.
    if (!ref.mounted) return;
    if (persist == false) return;
    if (persist == null && _isInMemoryChat) return;
    await persistMessage(
      message.copyWith(updatedAt: message.updatedAt ?? DateTime.now().toUtc()),
    );
  }

  /// Reads a conversation's messages from ObjectBox. Overridden in tests.
  @protected
  @visibleForTesting
  Future<List<Message>> loadConversationMessages(String conversationId) {
    final db = ref.read(databaseProvider);
    return db.store.runInTransactionAsync(
      TxMode.read,
      _loadMessagesInBackground,
      conversationId,
    );
  }

  /// Writes a message to ObjectBox. Overridden in tests.
  @protected
  @visibleForTesting
  Future<void> persistMessage(Message message) async {
    final db = ref.read(databaseProvider);
    await db.store.runInTransactionAsync(
      TxMode.write,
      _saveMessageInBackground,
      message,
    );
  }

  /// Test-only hook that exposes [_saveMessage] so we can verify it is safe
  /// to call on a disposed notifier (issue #73).
  @visibleForTesting
  Future<void> debugSaveMessageForTest(Message message) =>
      _saveMessage(message);

  /// Test-only hook that exposes [_saveMessageInBackground] so persistence
  /// timestamp preservation can be verified without a real store.
  @visibleForTesting
  static void debugSaveMessageInBackgroundForTest(
    Store store,
    Message message,
  ) => _saveMessageInBackground(store, message);

  static void _saveMessageInBackground(Store store, Message message) {
    final box = store.box<MessageEntity>();
    final convBox = store.box<ConversationEntity>();

    final query = box.query(MessageEntity_.id.equals(message.id)).build();
    final existing = query.findFirst();
    query.close();

    final entity = MessageEntity.fromDomain(message);
    if (existing != null) {
      entity.internalId = existing.internalId;
      // A full-row save must never erase a completion timestamp written by an
      // earlier streaming checkpoint.
      entity.updatedAt ??= existing.updatedAt;
    }

    final convQuery = convBox
        .query(ConversationEntity_.id.equals(message.conversationId))
        .build();
    final convEntity = convQuery.findFirst();
    convQuery.close();

    if (convEntity != null) {
      entity.conversation.target = convEntity;
      entity.conversationUid = convEntity.id;
    } else {
      entity.conversationUid = message.conversationId;
    }

    box.put(entity);
  }

  Future<void> clearConversation() async {
    await _saveService?.flush();
    if (!ref.mounted) return;
    final db = ref.read(databaseProvider);
    if (_currentConversationId != null && !_isInMemoryChat) {
      final query = db.messageBox
          .query(MessageEntity_.conversationUid.equals(_currentConversationId!))
          .build();
      db.messageBox.removeMany(query.findIds());
      query.close();
    }
    _currentConversationId = null;
    _ephemeralConversationId = null;
    _pendingTemporaryChat = false;
    state = const ChatState();
    ref
        .read(conv.activeConversationIdProvider.notifier)
        .setActiveConversation(null);
  }

  void clearError() {
    state = state.copyWith(clearError: true);
  }
}

final hasActiveChatSessionProvider = Provider<bool>((ref) {
  final chat = ref.watch(chatProvider);
  final activeConv = ref.watch(conv.activeConversationProvider);
  return chat.messages.isNotEmpty || chat.isStreaming || activeConv != null;
});
