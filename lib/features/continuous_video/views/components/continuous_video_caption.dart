import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../providers/continuous_video_providers.dart';
import 'continuous_video_caption_status.dart';

class ContinuousVideoCaption extends StatelessWidget {
  const ContinuousVideoCaption({
    super.key,
    required this.state,
    required this.modelBusy,
    required this.checkingModels,
    required this.lookingThere,
  });

  final ContinuousVideoState state;
  final bool modelBusy;
  final bool checkingModels;
  final bool lookingThere;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final caption = state.caption?.trim();
    final hasCaption = caption != null && caption.isNotEmpty;
    final status = _status(l10n, hasCaption: hasCaption);
    return IgnorePointer(
      child: Container(
        key: const ValueKey('continuous_video_caption'),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.58),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasCaption) ...[
              Semantics(
                liveRegion: true,
                child: Text(
                  caption,
                  key: const ValueKey('continuous_video_caption_text'),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (status != null)
                Padding(padding: const EdgeInsets.only(top: 8), child: status),
            ] else
              status ??
                  Text(
                    l10n.continuous_video_hint,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      height: 1.35,
                    ),
                  ),
          ],
        ),
      ),
    );
  }

  Widget? _status(AppLocalizations l10n, {required bool hasCaption}) {
    if (state.error != null) {
      return ContinuousVideoCaptionStatus(
        text: l10n.continuous_video_retry,
        detail: hasCaption ? null : state.error,
      );
    }
    if (modelBusy) {
      return ContinuousVideoCaptionStatus(
        text: l10n.continuous_video_model_busy,
      );
    }
    if (checkingModels) {
      return ContinuousVideoCaptionStatus(
        text: l10n.continuous_video_checking_models,
        showSpinner: true,
      );
    }
    if (state.isAnalyzing) {
      final label = lookingThere
          ? l10n.continuous_video_looking_there
          : (hasCaption
                ? l10n.continuous_video_updating
                : l10n.continuous_video_looking);
      return ContinuousVideoCaptionStatus(text: label, showSpinner: true);
    }
    return null;
  }
}
