import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/theme/app_theme.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_target.dart';
import 'package:localmind/features/continuous_video/providers/continuous_video_target_provider.dart';
import 'package:localmind/features/continuous_video/views/continuous_video_screen.dart';
import 'package:localmind/l10n/app_localizations.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  testWidgets('mobile screen starts its session after the first frame', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            continuousVideoTargetProvider.overrideWithValue(
              const ContinuousVideoTarget(
                server: null,
                model: null,
                effectiveModelId: null,
                modelLabel: 'No model',
                issue: ContinuousVideoTargetIssue.noServer,
              ),
            ),
          ],
          child: ShadTheme(
            data: AppTheme.darkShadTheme,
            child: MaterialApp(
              locale: const Locale('en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const ContinuousVideoScreen(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(tester.takeException(), isNull);
      expect(find.text('Continuous video'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
