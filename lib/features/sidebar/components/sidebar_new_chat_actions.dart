import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/theme/colors.dart';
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
          SidebarOutlinedActionButton(
            key: const ValueKey('continuous_video_button'),
            icon: HugeIcons.strokeRoundedCameraAi,
            label: l10n.continuous_video,
            onPressed: onContinuousVideo,
          ),
        ],
      ],
    );
  }
}

/// Full-width outlined action whose label ellipsizes instead of overflowing
/// when the sidebar is narrow or the localized text is long.
class SidebarOutlinedActionButton extends StatelessWidget {
  const SidebarOutlinedActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final List<List<dynamic>> icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark
        ? AppColors.darkPrimaryText
        : AppColors.lightPrimaryText;
    final border = isDark ? AppColors.darkBorder : AppColors.lightBorder;
    final radius = BorderRadius.circular(8);
    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        customBorder: RoundedRectangleBorder(borderRadius: radius),
        child: SizedBox(
          height: 40,
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                HugeIcon(icon: icon, size: 20, color: foreground),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
