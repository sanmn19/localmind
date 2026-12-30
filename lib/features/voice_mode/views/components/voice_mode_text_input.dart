import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';

import '../../../../l10n/app_localizations.dart';

/// Compact "type instead of speak" composer shown in the voice mode overlay
/// so the assistant can be used without the microphone.
class VoiceModeTextInput extends StatelessWidget {
  const VoiceModeTextInput({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSubmitted,
    required this.enabled,
    this.canSendEmpty = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSubmitted;
  final bool enabled;

  /// True when there is a pending screenshot that can be sent on its own.
  final bool canSendEmpty;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : const Color(0xFF25243A);
    final l10n = AppLocalizations.of(context)!;
    final fieldFill = foreground.withValues(alpha: isDark ? 0.06 : 0.045);
    final border = foreground.withValues(alpha: isDark ? 0.12 : 0.10);

    return Padding(
      key: const ValueKey('voice_mode_text_input'),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('voice_mode_text_field'),
              controller: controller,
              focusNode: focusNode,
              enabled: enabled,
              minLines: 1,
              maxLines: 3,
              textInputAction: TextInputAction.send,
              textCapitalization: TextCapitalization.sentences,
              onSubmitted: (_) => onSubmitted(),
              style: TextStyle(
                fontSize: 14,
                color: foreground.withValues(alpha: 0.92),
                height: 1.3,
              ),
              cursorColor: theme.colorScheme.primary,
              decoration: InputDecoration(
                hintText: l10n.chat_input_hint,
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: foreground.withValues(alpha: 0.45),
                ),
                filled: true,
                fillColor: fieldFill,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide(color: theme.colorScheme.primary),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) {
              final canSend =
                  enabled && (value.text.trim().isNotEmpty || canSendEmpty);
              return Semantics(
                button: true,
                label: l10n.send_message_tooltip,
                child: Material(
                  color: canSend
                      ? theme.colorScheme.primary
                      : foreground.withValues(alpha: 0.08),
                  shape: const CircleBorder(),
                  child: InkWell(
                    key: const ValueKey('voice_mode_text_send'),
                    customBorder: const CircleBorder(),
                    onTap: canSend ? onSubmitted : null,
                    child: SizedBox(
                      width: 42,
                      height: 42,
                      child: Center(
                        child: HugeIcon(
                          icon: HugeIcons.strokeRoundedSent,
                          size: 18,
                          color: canSend
                              ? Colors.white
                              : foreground.withValues(alpha: 0.35),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
