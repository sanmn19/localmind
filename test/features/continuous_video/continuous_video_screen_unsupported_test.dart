import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/views/continuous_video_screen.dart';
import 'package:localmind/l10n/app_localizations.dart';

void main() {
  testWidgets('desktop renders unsupported without touching the camera', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const ContinuousVideoScreen(),
          ),
        ),
      );

      expect(
        find.text('Continuous video is available on Android and iOS.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('continuous_video_unsupported')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
