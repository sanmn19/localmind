import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../l10n/app_localizations.dart';

class SidebarNewChatActions extends StatelessWidget {
  const SidebarNewChatActions({
    super.key,
    required this.onNewChat,
    required this.onContinuousVideo,
    this.showContinuousVideo = true,
  });

  final VoidCallback onNewChat;
  final VoidCallback onContinuousVideo;
  final bool showContinuousVideo;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ShadButton(
          key: const ValueKey('new_chat_button'),
          width: double.infinity,
          leading: const HugeIcon(icon: HugeIcons.strokeRoundedAdd01, size: 20),
          onPressed: onNewChat,
          child: Text(l10n.nav_new_chat),
        ),
        if (showContinuousVideo) ...[
          const SizedBox(height: 6),
          ShadButton.outline(
            key: const ValueKey('continuous_video_button'),
            width: double.infinity,
            leading: const HugeIcon(
              icon: HugeIcons.strokeRoundedCameraAi,
              size: 20,
            ),
            onPressed: onContinuousVideo,
            child: Text(l10n.continuous_video),
          ),
        ],
      ],
    );
  }
}
