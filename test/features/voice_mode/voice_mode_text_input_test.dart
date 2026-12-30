import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/views/components/voice_mode_text_input.dart';
import 'package:localmind/l10n/app_localizations.dart';

void main() {
  testWidgets('send stays disabled for an empty field without a screenshot', (
    tester,
  ) async {
    var submitted = 0;
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: VoiceModeTextInput(
            controller: controller,
            focusNode: focusNode,
            enabled: true,
            onSubmitted: () => submitted++,
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('voice_mode_text_field')), findsOneWidget);
    expect(find.text('Ask anything'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('voice_mode_text_send')));
    await tester.pump();
    expect(submitted, 0);
  });

  testWidgets('typing enables send and tapping it submits the draft', (
    tester,
  ) async {
    var submitted = 0;
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: VoiceModeTextInput(
            controller: controller,
            focusNode: focusNode,
            enabled: true,
            onSubmitted: () => submitted++,
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('voice_mode_text_field')),
      'what is on this screen?',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('voice_mode_text_send')));
    await tester.pump();

    expect(submitted, 1);
  });

  testWidgets('a pending screenshot allows sending with an empty field', (
    tester,
  ) async {
    var submitted = 0;
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: VoiceModeTextInput(
            controller: controller,
            focusNode: focusNode,
            enabled: true,
            canSendEmpty: true,
            onSubmitted: () => submitted++,
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('voice_mode_text_send')));
    await tester.pump();

    expect(submitted, 1);
  });
}
