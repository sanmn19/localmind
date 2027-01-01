import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';

import '../../../../l10n/app_localizations.dart';
import 'continuous_video_top_bar.dart';

class ContinuousVideoUnsupported extends StatelessWidget {
  const ContinuousVideoUnsupported({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      key: const ValueKey('continuous_video_unsupported'),
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF14161D), Color(0xFF06070A)],
              ),
            ),
          ),
          Align(
            alignment: Alignment.topCenter,
            child: ContinuousVideoTopBar(
              modelLabel: null,
              onChooseModel: () {},
              onClose: onClose,
            ),
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const HugeIcon(
                    icon: HugeIcons.strokeRoundedCameraOff01,
                    color: Colors.white54,
                    size: 36,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    l10n.continuous_video_unsupported,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 15,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
