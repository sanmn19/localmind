import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';

import '../../providers/voice_mode_provider.dart';
import '../../voice_mode_palette.dart';

/// Shared style for the label under the round Stop control. Using it to measure
/// the reserved label block keeps the centered Mute pill on the Stop circle's
/// vertical center at any text scale.
const _controlLabelStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w600,
  letterSpacing: 0.2,
);

/// Bottom control bar for voice mode overlay:
/// optional screenshot-include toggle, end-call button, primary mic action.
///
/// The local hands-free loop replaces the platform mic action with a Mute
/// toggle and labels the red call-end control Stop. There is no Send action in
/// the loop: turns end on silence and are sent by the session controller.
class VoiceModeControls extends StatelessWidget {
  final VoiceModePhase phase;
  final bool hasPendingScreenshot;
  final bool excludeScreenshot;
  final bool isMuted;
  final bool isLoop;

  /// Whether the loop has a controller behind the Mute control. False in the
  /// models-missing state, where no session exists to mute.
  final bool showMute;
  final VoidCallback onEnd;
  final VoidCallback onToggleExcludeScreenshot;
  final VoidCallback onToggleMute;
  final VoidCallback onTapCenter;

  const VoiceModeControls({
    super.key,
    required this.phase,
    required this.isMuted,
    required this.onEnd,
    required this.onToggleExcludeScreenshot,
    required this.onToggleMute,
    required this.onTapCenter,
    this.isLoop = false,
    this.showMute = true,
    this.hasPendingScreenshot = false,
    this.excludeScreenshot = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = VoiceModePalette.accentFor(
      VoiceModePhase.listening,
      isDark: isDark,
    );

    if (isLoop) {
      // Measure the same effective style the Stop label renders with, so the
      // reserve matches even when the ambient DefaultTextStyle sets a height.
      final labelStyle = DefaultTextStyle.of(
        context,
      ).style.merge(_controlLabelStyle);
      final labelPainter = TextPainter(
        text: TextSpan(text: 'Stop', style: labelStyle),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final labelReserve = labelPainter.height + 4;

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _EndCallButton(
              onTap: onEnd,
              label: 'Stop',
              controlKey: const ValueKey('voice-stop-control'),
            ),
            if (showMute)
              // The bottom reserve mirrors the label under the Stop circle so
              // both controls share the same visual center line.
              Padding(
                padding: EdgeInsets.only(bottom: labelReserve),
                child: _PillControl(
                  key: const ValueKey('voice-loop-mute-control'),
                  icon: isMuted
                      ? HugeIcons.strokeRoundedMicOff02
                      : HugeIcons.strokeRoundedMic01,
                  label: isMuted ? 'Unmute' : 'Mute',
                  isActive: isMuted,
                  activeColor: accent,
                  onTap: onToggleMute,
                ),
              ),
            // Balances the 68px stop control so Mute stays centered.
            const SizedBox(width: 68, height: 68),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (hasPendingScreenshot)
            _PillControl(
              icon: excludeScreenshot
                  ? HugeIcons.strokeRoundedCancel02
                  : HugeIcons.strokeRoundedImage01,
              label: excludeScreenshot ? 'No screen' : 'Screen',
              isActive: !excludeScreenshot,
              activeColor: VoiceModePalette.accentFor(
                VoiceModePhase.listening,
                isDark: isDark,
              ),
              onTap: onToggleExcludeScreenshot,
            ),

          _EndCallButton(onTap: onEnd),

          _PillControl(
            icon: phase == VoiceModePhase.listening
                ? HugeIcons.strokeRoundedSent
                : HugeIcons.strokeRoundedMic01,
            label: phase == VoiceModePhase.listening ? 'Send' : 'Speak',
            isActive: phase == VoiceModePhase.listening,
            activeColor: VoiceModePalette.accentFor(
              VoiceModePhase.listening,
              isDark: isDark,
            ),
            onTap: onTapCenter,
          ),
        ],
      ),
    );
  }
}

class _EndCallButton extends StatelessWidget {
  final VoidCallback onTap;
  final String? label;

  /// Key for the 68px circle itself (not the label column), used by layout
  /// tests that compare its center with the Mute pill.
  final Key? controlKey;

  const _EndCallButton({required this.onTap, this.label, this.controlKey});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final button = GestureDetector(
      key: controlKey,
      onTap: onTap,
      child: Container(
        width: 68,
        height: 68,
        decoration: BoxDecoration(
          color: const Color(0xFFEF4444),
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFEF4444).withValues(alpha: 0.45),
              blurRadius: 18,
              spreadRadius: 2,
            ),
          ],
        ),
        child: const Center(
          child: HugeIcon(
            icon: HugeIcons.strokeRoundedCallEnd01,
            size: 30,
            color: Colors.white,
          ),
        ),
      ),
    );

    if (label == null) return button;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        const SizedBox(height: 4),
        Text(
          label!,
          style: _controlLabelStyle.copyWith(
            color: isDark
                ? Colors.white.withValues(alpha: 0.55)
                : Colors.black.withValues(alpha: 0.5),
          ),
        ),
      ],
    );
  }
}

class _PillControl extends StatelessWidget {
  final List<List<dynamic>> icon;
  final String label;
  final bool isActive;
  final Color activeColor;
  final VoidCallback onTap;

  const _PillControl({
    super.key,
    required this.icon,
    required this.label,
    required this.isActive,
    required this.activeColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isActive
        ? activeColor.withValues(alpha: 0.14)
        : (isDark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.black.withValues(alpha: 0.04));

    final iconColor = isActive
        ? activeColor
        : (isDark
              ? Colors.white.withValues(alpha: 0.7)
              : Colors.black.withValues(alpha: 0.55));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isActive
                ? activeColor.withValues(alpha: 0.3)
                : Colors.transparent,
            width: 1.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            HugeIcon(icon: icon, size: 22, color: iconColor),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                color: isActive
                    ? activeColor
                    : (isDark
                          ? Colors.white.withValues(alpha: 0.55)
                          : Colors.black.withValues(alpha: 0.5)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
