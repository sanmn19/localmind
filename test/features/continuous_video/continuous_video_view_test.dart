import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/theme/app_theme.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_camera_failure.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_target.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_tap.dart';
import 'package:localmind/features/continuous_video/providers/continuous_video_providers.dart';
import 'package:localmind/features/continuous_video/views/components/continuous_video_view.dart';
import 'package:localmind/l10n/app_localizations.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Future<void> _pumpView(
  WidgetTester tester, {
  ContinuousVideoState state = const ContinuousVideoState(),
  ContinuousVideoTargetIssue targetIssue = ContinuousVideoTargetIssue.none,
  String modelLabel = 'Vision',
  bool modelBusy = false,
  bool isCameraStarting = false,
  ContinuousVideoCameraFailure? cameraFailure,
  ContinuousVideoTap? tapMarker,
  void Function(ContinuousVideoTap tap)? onPreviewTap,
  VoidCallback? onClose,
  VoidCallback? onChooseModel,
  VoidCallback? onRetryCamera,
  VoidCallback? onOpenSettings,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ShadTheme(
      data: AppTheme.darkShadTheme,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ContinuousVideoView(
          preview: const ColoredBox(
            key: ValueKey('fake_preview'),
            color: Colors.teal,
          ),
          state: state,
          targetIssue: targetIssue,
          modelLabel: modelLabel,
          modelBusy: modelBusy,
          isCameraStarting: isCameraStarting,
          cameraFailure: cameraFailure,
          tapMarker: tapMarker,
          onPreviewTap: onPreviewTap,
          onClose: onClose ?? () {},
          onChooseModel: onChooseModel ?? () {},
          onRetryCamera: onRetryCamera ?? () {},
          onOpenSettings: onOpenSettings ?? () {},
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('shows the translucent caption, model chip, and no text input', (
    tester,
  ) async {
    var choose = 0;
    var closed = 0;
    await _pumpView(
      tester,
      state: const ContinuousVideoState(
        caption: 'A croissant is about 230 kcal.',
      ),
      onChooseModel: () => choose++,
      onClose: () => closed++,
    );

    expect(
      find.byKey(const ValueKey('continuous_video_caption')),
      findsOneWidget,
    );
    expect(find.text('A croissant is about 230 kcal.'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    expect(
      find.byKey(const ValueKey('continuous_video_model_guard')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('continuous_video_model_chip')),
      findsOneWidget,
    );
    expect(find.text('Vision'), findsOneWidget);
    final box = tester.widget<Container>(
      find.byKey(const ValueKey('continuous_video_caption')),
    );
    expect((box.decoration! as BoxDecoration).color!.a, lessThan(1.0));

    await tester.tap(find.byKey(const ValueKey('continuous_video_model_chip')));
    await tester.tap(find.byKey(const ValueKey('continuous_video_close')));
    expect(choose, 1);
    expect(closed, 1);
  });

  testWidgets(
    'reports normalized preview taps and renders the tap marker at that point',
    (tester) async {
      ContinuousVideoTap? tapped;
      await _pumpView(
        tester,
        state: const ContinuousVideoState(
          caption: 'A croissant is about 230 kcal.',
        ),
        onPreviewTap: (tap) => tapped = tap,
      );

      await tester.tapAt(const Offset(100, 600));
      expect(tapped, isNotNull);
      expect(tapped!.x, closeTo(0.25, 0.001));
      expect(tapped!.y, closeTo(0.75, 0.001));
      expect(
        find.byKey(const ValueKey('continuous_video_tap_marker')),
        findsNothing,
      );

      await _pumpView(
        tester,
        state: const ContinuousVideoState(
          caption: 'A croissant is about 230 kcal.',
        ),
        tapMarker: tapped,
      );
      expect(
        find.byKey(const ValueKey('continuous_video_tap_marker')),
        findsOneWidget,
      );
    },
  );

  testWidgets('shows the explicit non-vision guard without caption', (
    tester,
  ) async {
    var choose = 0;
    await _pumpView(
      tester,
      state: const ContinuousVideoState(),
      targetIssue: ContinuousVideoTargetIssue.activeModelNoVision,
      modelLabel: 'Llama 3',
      onChooseModel: () => choose++,
    );
    expect(
      find.byKey(const ValueKey('continuous_video_model_guard')),
      findsOneWidget,
    );
    expect(find.text("This model doesn't support vision"), findsOneWidget);
    expect(
      find.text(
        "Llama 3 can't see images. Pick a vision model with the eye badge to use Continuous video.",
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('continuous_video_caption')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('continuous_video_choose_model')),
    );
    expect(choose, 1);
  });

  testWidgets(
    'renders no-server, no-vision, load-model, resolving, busy, tap, and error states',
    (tester) async {
      await _pumpView(
        tester,
        state: const ContinuousVideoState(),
        targetIssue: ContinuousVideoTargetIssue.noServer,
        modelLabel: 'No model',
      );
      expect(find.text('No server connected'), findsOneWidget);
      expect(
        find.text(
          'Connect a server or use an on-device vision model to start.',
        ),
        findsOneWidget,
      );

      await _pumpView(
        tester,
        state: const ContinuousVideoState(),
        targetIssue: ContinuousVideoTargetIssue.noVisionModel,
      );
      expect(find.text('No vision model available'), findsOneWidget);

      await _pumpView(
        tester,
        state: const ContinuousVideoState(),
        targetIssue: ContinuousVideoTargetIssue.onDeviceModelNotLoaded,
        modelLabel: 'Gemma Vision',
      );
      expect(find.text('Load a vision model'), findsOneWidget);
      expect(
        find.text(
          "Gemma Vision isn't loaded yet. Open the model picker and load it to use Continuous video.",
        ),
        findsOneWidget,
      );

      await _pumpView(
        tester,
        state: const ContinuousVideoState(),
        targetIssue: ContinuousVideoTargetIssue.resolving,
      );
      expect(find.text('Checking models…'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('continuous_video_model_guard')),
        findsNothing,
      );

      await _pumpView(
        tester,
        state: const ContinuousVideoState(),
        modelBusy: true,
      );
      expect(find.text('Waiting for the model to finish…'), findsOneWidget);

      await _pumpView(
        tester,
        state: const ContinuousVideoState(
          caption: 'A croissant is about 230 kcal.',
          isAnalyzing: true,
        ),
      );
      expect(find.text('A croissant is about 230 kcal.'), findsOneWidget);
      expect(find.text('Updating…'), findsOneWidget);

      await _pumpView(
        tester,
        state: const ContinuousVideoState(
          caption: 'A croissant is about 230 kcal.',
          isAnalyzing: true,
        ),
        tapMarker: const ContinuousVideoTap(x: 0.25, y: 0.75),
      );
      expect(find.text('Looking there…'), findsOneWidget);

      await _pumpView(
        tester,
        state: const ContinuousVideoState(
          caption: 'Exit is to your left.',
          error: 'server busy',
        ),
      );
      expect(find.text('Exit is to your left.'), findsOneWidget);
      expect(find.text("Couldn't update. Still trying…"), findsOneWidget);
    },
  );

  testWidgets('camera starting and failure cards expose their actions', (
    tester,
  ) async {
    await _pumpView(tester, isCameraStarting: true);
    expect(find.text('Starting camera…'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('continuous_video_caption')),
      findsNothing,
    );

    var retries = 0;
    var settings = 0;
    await _pumpView(
      tester,
      cameraFailure: ContinuousVideoCameraFailure.permissionDenied,
      onRetryCamera: () => retries++,
      onOpenSettings: () => settings++,
    );
    expect(find.text('Camera access needed'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('continuous_video_retry_camera')),
    );
    await tester.tap(
      find.byKey(const ValueKey('continuous_video_open_settings')),
    );
    expect(retries, 1);
    expect(settings, 1);

    await _pumpView(
      tester,
      cameraFailure: ContinuousVideoCameraFailure.unavailable,
    );
    expect(find.text('Camera unavailable'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('continuous_video_open_settings')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('continuous_video_retry_camera')),
      findsOneWidget,
    );
  });
}
