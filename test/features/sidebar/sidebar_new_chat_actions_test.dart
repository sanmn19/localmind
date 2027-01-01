import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/theme/app_theme.dart';
import 'package:localmind/features/sidebar/components/sidebar_new_chat_actions.dart';
import 'package:localmind/l10n/app_localizations.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Future<void> _pump(
  WidgetTester tester, {
  required VoidCallback onNewChat,
  required VoidCallback onContinuousVideo,
  bool showContinuousVideo = true,
}) async {
  await tester.pumpWidget(
    ShadTheme(
      data: AppTheme.lightShadTheme,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SidebarNewChatActions(
            onNewChat: onNewChat,
            onContinuousVideo: onContinuousVideo,
            showContinuousVideo: showContinuousVideo,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Continuous video sits below New chat and fires its callback', (
    tester,
  ) async {
    var newChats = 0;
    var videos = 0;
    await _pump(
      tester,
      onNewChat: () => newChats++,
      onContinuousVideo: () => videos++,
    );

    expect(find.text('New Chat'), findsOneWidget);
    expect(find.text('Continuous video'), findsOneWidget);
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('continuous_video_button')))
          .dy,
      greaterThan(
        tester.getTopLeft(find.byKey(const ValueKey('new_chat_button'))).dy,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('new_chat_button')));
    await tester.tap(find.byKey(const ValueKey('continuous_video_button')));
    expect(newChats, 1);
    expect(videos, 1);
  });

  testWidgets('Continuous video is hidden when the platform is unsupported', (
    tester,
  ) async {
    await _pump(
      tester,
      onNewChat: () {},
      onContinuousVideo: () {},
      showContinuousVideo: false,
    );
    expect(find.byKey(const ValueKey('new_chat_button')), findsOneWidget);
    expect(find.byKey(const ValueKey('continuous_video_button')), findsNothing);
    expect(find.text('Continuous video'), findsNothing);
  });
}
