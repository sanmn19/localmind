import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/app_providers.dart';
import 'package:localmind/core/theme/colors.dart';
import 'package:localmind/features/chat/views/components/background_generation_notice.dart';
import 'package:localmind/features/chat/views/components/chat_input_bar.dart';
import 'package:localmind/features/chat/views/components/top_bar/smart_reply_chips.dart';
import 'package:localmind/features/chat/providers/chat_providers.dart';
import 'package:localmind/features/chat/providers/fork_panel_overlay.dart';
import 'package:localmind/features/conversations/providers/conversation_providers.dart'
    as conv;
import 'package:localmind/features/models/views/model_picker_sheet.dart';
import 'package:localmind/features/servers/providers/server_providers.dart';
import 'package:localmind/l10n/app_localizations.dart';

class ChatBottomBar extends ConsumerWidget {
  const ChatBottomBar({
    super.key,
    required this.isStreaming,
    required this.keyboardBottomInset,
    required this.inputFocusNode,
  });

  final bool isStreaming;
  final double keyboardBottomInset;
  final FocusNode inputFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isTemporary = ref.watch(chatProvider.select((s) => s.isTemporary));
    final isCompacting = ref.watch(
      chatProvider.select((s) => s.isCompacting),
    );
    final keyboardIncognito =
        isTemporary &&
        ref.watch(settingsProvider.select((s) => s.tempChatKeyboardIncognito));
    final messages = ref.watch(chatProvider.select((s) => s.messages));
    final hasActiveConv = ref.watch(conv.activeConversationProvider) != null;
    final dbTokenCount = ref.watch(
      conv.activeConversationProvider.select((c) => c?.totalTokenCount),
    );
    final streamingId = ref.watch(
      chatProvider.select((s) => s.streamingMessage?.id),
    );
    // Replies generating for other chats keep streaming in the background
    // (#94). Remote servers can run several at once; the on-device engine
    // serves one reply at a time, so it blocks sending here.
    final generations = ref.watch(activeGenerationsProvider);
    final activeConversationId = ref.watch(conv.activeConversationIdProvider);
    final activeServerIsOnDevice = ref.watch(
      activeServerProvider.select((server) => server?.isOnDevice ?? false),
    );
    final generatingElsewhere = [
      for (final generation in generations.values)
        if (generation.conversationId != activeConversationId) generation,
    ];
    final onDeviceBusy =
        activeServerIsOnDevice && generatingElsewhere.any((g) => g.isOnDevice);

    int totalTokenCount = 0;
    if (hasActiveConv && dbTokenCount != null && dbTokenCount > 0) {
      totalTokenCount = dbTokenCount;
    } else {
      final lastWithStats = messages.reversed
          .where(
            (m) =>
                m.id != streamingId &&
                m.role == MessageRole.assistant &&
                (m.inputTokenCount != null || m.tokenCount != null),
          )
          .firstOrNull;
      if (lastWithStats != null) {
        totalTokenCount =
            (lastWithStats.inputTokenCount ?? 0) +
            (lastWithStats.tokenCount ?? 0);
      } else {
        totalTokenCount = messages
            .where((m) => m.id != streamingId)
            .fold<int>(0, (sum, m) => sum + (m.content.length / 4).round());
      }
    }

    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.1),
              Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0.8),
              Theme.of(context).scaffoldBackgroundColor,
            ],
            stops: const [0.0, 0.7, 1.0],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isStreaming && !isCompacting && keyboardBottomInset == 0) ...[
              const SizedBox(height: 4),
              const SmartReplyChipsWrapper(),
            ],
            if (isCompacting) const _CompactingNotice(),
            if (generatingElsewhere.isNotEmpty)
              BackgroundGenerationNotice(
                generations: generatingElsewhere,
                blocksSending: onDeviceBusy,
              ),
            // While a summary is being generated the whole composer is
            // frozen: the send, attachment, mic and stop controls are inert.
            IgnorePointer(
              ignoring: isCompacting,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 120),
                opacity: isCompacting ? 0.5 : 1,
                child: ChatInputBar(
                  focusNode: inputFocusNode,
                  isStreaming: isStreaming,
                  sendBlocked: onDeviceBusy,
                  hasNoticeAbove: generatingElsewhere.isNotEmpty,
                  keyboardIncognito: keyboardIncognito,
                  onSend: (message, {attachments}) {
                    // Fork panel auto-close (UX 6a): a main-composer send
                    // folds the anchored fork panel away before the send
                    // kicks off.
                    ref.read(forkPanelAutoCloseProvider)();
                    ref
                        .read(chatProvider.notifier)
                        .sendMessage(message, attachments: attachments);
                  },
                  onStop: () => ref.read(chatProvider.notifier).cancelStream(),
                  totalTokenCount: totalTokenCount,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Frozen-composer indicator shown while older turns are summarized.
///
/// Deliberately explicit: a spinner alone left the disabled composer looking
/// broken, so this pairs the label with an indeterminate progress bar and a
/// line saying why the chat is locked.
class _CompactingNotice extends StatelessWidget {
  const _CompactingNotice();

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppColors.darkSurfaceInput : const Color(0xFFF2F2F3);
    final fg = isDark ? AppColors.darkPrimaryText : AppColors.lightPrimaryText;
    final muted = isDark ? AppColors.darkMutedText : AppColors.lightMutedText;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: muted),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.compacting_context,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      minHeight: 3,
                      color: fg.withValues(alpha: 0.55),
                      backgroundColor: muted.withValues(alpha: 0.18),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.compacting_context_hint,
                    style: TextStyle(fontSize: 11, color: muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SmartReplyChipsWrapper extends ConsumerWidget {
  const SmartReplyChipsWrapper({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SmartReplyChips(
      onSend: (message) {
        if (!ref.read(activeChatTargetProvider).isReady) {
          final l10n = AppLocalizations.of(context)!;
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(SnackBar(content: Text(l10n.model_required_toast)));
          showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) => const ModelPickerSheet(),
          );
          return;
        }
        ref.read(chatProvider.notifier).sendMessage(message);
      },
    );
  }
}
