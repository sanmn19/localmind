import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../l10n/app_localizations.dart';
import '../../data/continuous_video_camera_failure.dart';

class ContinuousVideoCameraFailureCard extends StatelessWidget {
  const ContinuousVideoCameraFailureCard({
    super.key,
    required this.failure,
    required this.onRetry,
    required this.onOpenSettings,
  });

  final ContinuousVideoCameraFailure failure;
  final VoidCallback onRetry;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final permissionDenied =
        failure == ContinuousVideoCameraFailure.permissionDenied;
    final title = permissionDenied
        ? l10n.continuous_video_camera_permission_title
        : l10n.continuous_video_camera_unavailable_title;
    final description = permissionDenied
        ? l10n.continuous_video_camera_permission_desc
        : l10n.continuous_video_camera_unavailable_desc;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withValues(alpha: 0.08),
                ),
                child: const Center(
                  child: HugeIcon(
                    icon: HugeIcons.strokeRoundedCameraOff01,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                description,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.72),
                  fontSize: 14,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (permissionDenied)
                    ShadButton.outline(
                      key: const ValueKey('continuous_video_open_settings'),
                      onPressed: onOpenSettings,
                      child: Text(l10n.continuous_video_open_settings),
                    ),
                  ShadButton(
                    key: const ValueKey('continuous_video_retry_camera'),
                    onPressed: onRetry,
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
