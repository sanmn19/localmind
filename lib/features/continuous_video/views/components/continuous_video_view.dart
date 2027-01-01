import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../data/continuous_video_camera_failure.dart';
import '../../data/continuous_video_target.dart';
import '../../data/continuous_video_tap.dart';
import '../../providers/continuous_video_providers.dart';
import 'continuous_video_camera_failure_card.dart';
import 'continuous_video_caption.dart';
import 'continuous_video_model_guard.dart';
import 'continuous_video_top_bar.dart';

class ContinuousVideoView extends StatelessWidget {
  const ContinuousVideoView({
    super.key,
    required this.preview,
    required this.state,
    required this.targetIssue,
    required this.modelLabel,
    required this.modelBusy,
    required this.isCameraStarting,
    required this.cameraFailure,
    required this.tapMarker,
    required this.onPreviewTap,
    required this.onClose,
    required this.onChooseModel,
    required this.onRetryCamera,
    required this.onOpenSettings,
  });

  final Widget preview;
  final ContinuousVideoState state;
  final ContinuousVideoTargetIssue targetIssue;
  final String modelLabel;
  final bool modelBusy;
  final bool isCameraStarting;
  final ContinuousVideoCameraFailure? cameraFailure;
  final ContinuousVideoTap? tapMarker;
  final void Function(ContinuousVideoTap tap)? onPreviewTap;
  final VoidCallback onClose;
  final VoidCallback onChooseModel;
  final VoidCallback onRetryCamera;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final showPreview = !isCameraStarting && cameraFailure == null;
    final allowTap =
        showPreview &&
        targetIssue == ContinuousVideoTargetIssue.none &&
        onPreviewTap != null;
    final showGuardCard =
        showPreview &&
        targetIssue != ContinuousVideoTargetIssue.none &&
        targetIssue != ContinuousVideoTargetIssue.resolving;
    final resolving = targetIssue == ContinuousVideoTargetIssue.resolving;
    final showCaption =
        showPreview &&
        (targetIssue == ContinuousVideoTargetIssue.none || resolving);
    final showMarker =
        showPreview &&
        targetIssue == ContinuousVideoTargetIssue.none &&
        tapMarker != null;

    Widget previewLayer = preview;
    if (allowTap) {
      previewLayer = LayoutBuilder(
        builder: (context, constraints) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) {
              final width = constraints.maxWidth;
              final height = constraints.maxHeight;
              if (width <= 0 || height <= 0) return;
              onPreviewTap!(
                ContinuousVideoTap(
                  x: (details.localPosition.dx / width).clamp(0.0, 1.0),
                  y: (details.localPosition.dy / height).clamp(0.0, 1.0),
                ),
              );
            },
            child: preview,
          );
        },
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (showPreview) previewLayer,
          IgnorePointer(
            child: Align(
              alignment: Alignment.topCenter,
              child: Container(
                width: double.infinity,
                height: 170,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.72),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: ContinuousVideoTopBar(
              modelLabel: modelLabel,
              onChooseModel: onChooseModel,
              onClose: onClose,
            ),
          ),
          if (isCameraStarting)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(color: Colors.white),
                  const SizedBox(height: 14),
                  Text(
                    l10n.continuous_video_starting_camera,
                    style: const TextStyle(color: Colors.white70, fontSize: 14),
                  ),
                ],
              ),
            ),
          if (!isCameraStarting && cameraFailure != null)
            Center(
              child: ContinuousVideoCameraFailureCard(
                failure: cameraFailure!,
                onRetry: onRetryCamera,
                onOpenSettings: onOpenSettings,
              ),
            ),
          if (showGuardCard)
            Center(
              child: ContinuousVideoModelGuard(
                issue: targetIssue,
                modelLabel: modelLabel,
                onChooseModel: onChooseModel,
              ),
            ),
          if (showCaption)
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: ContinuousVideoCaption(
                  state: state,
                  modelBusy: modelBusy,
                  checkingModels: resolving,
                  lookingThere: tapMarker != null,
                ),
              ),
            ),
          if (showMarker)
            Align(
              alignment: Alignment(tapMarker!.x * 2 - 1, tapMarker!.y * 2 - 1),
              child: IgnorePointer(
                child: Container(
                  key: const ValueKey('continuous_video_tap_marker'),
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    color: Colors.white.withValues(alpha: 0.14),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
