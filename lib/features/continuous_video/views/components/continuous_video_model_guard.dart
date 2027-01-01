import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../../l10n/app_localizations.dart';
import '../../data/continuous_video_target.dart';

class ContinuousVideoModelGuard extends StatelessWidget {
  const ContinuousVideoModelGuard({
    super.key,
    required this.issue,
    required this.modelLabel,
    required this.onChooseModel,
  });

  final ContinuousVideoTargetIssue issue;
  final String modelLabel;
  final VoidCallback onChooseModel;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final (title, description) = switch (issue) {
      ContinuousVideoTargetIssue.noServer => (
        l10n.continuous_video_no_server_title,
        l10n.continuous_video_no_server_desc,
      ),
      ContinuousVideoTargetIssue.activeModelNoVision => (
        l10n.continuous_video_model_no_vision_title,
        l10n.continuous_video_model_no_vision_desc(modelLabel),
      ),
      ContinuousVideoTargetIssue.onDeviceModelNotLoaded => (
        l10n.continuous_video_load_vision_model_title,
        l10n.continuous_video_load_vision_model_desc(modelLabel),
      ),
      _ => (
        l10n.continuous_video_no_vision_model_title,
        l10n.continuous_video_no_vision_model_desc,
      ),
    };

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Container(
          key: const ValueKey('continuous_video_model_guard'),
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.68),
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
                    icon: HugeIcons.strokeRoundedEye,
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
              ShadButton.outline(
                key: const ValueKey('continuous_video_choose_model'),
                onPressed: onChooseModel,
                child: Text(l10n.continuous_video_choose_model),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
