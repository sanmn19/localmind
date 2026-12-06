import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_model_catalog.dart';
import 'package:localmind/features/voice_mode/data/voice_model_downloader.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';
import 'package:localmind/features/voice_mode/views/voice_models_screen.dart';
import 'package:localmind/l10n/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_FakeVoiceModelDownloader> pumpScreen(WidgetTester tester) async {
    final fake = _FakeVoiceModelDownloader();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [voiceModelDownloaderProvider.overrideWithValue(fake)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const VoiceModelsScreen(),
        ),
      ),
    );
    await tester.pump();
    return fake;
  }

  testWidgets('lists every voice model with its state and the privacy note', (
    tester,
  ) async {
    final fake = await pumpScreen(tester);

    expect(find.text('Voice activity'), findsOneWidget);
    expect(find.text('Wake phrase'), findsOneWidget);
    expect(find.text('Speech recognition (small English)'), findsOneWidget);
    expect(find.text('Not downloaded'), findsNWidgets(3));
    expect(find.text('Download'), findsNWidgets(3));
    expect(find.text('Audio never leaves this phone'), findsOneWidget);
    expect(fake.isInstalledCalls, containsAll(VoiceModelId.values));
    expect(fake.installCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports download progress, then installs and deletes', (
    tester,
  ) async {
    final fake = await pumpScreen(tester);
    fake.installGate = Completer<void>();

    await tester.tap(find.byKey(const ValueKey('voice-model-download-vad')));
    // Tap once more before the button can rebuild: the notifier must refuse a
    // second install of the same model.
    await tester.tap(find.byKey(const ValueKey('voice-model-download-vad')));
    await tester.pump();

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('Download'), findsNWidgets(2));
    expect(find.text('Downloading'), findsNWidgets(2));
    expect(find.text('Not downloaded'), findsNWidgets(2));
    expect(fake.installCalls, [VoiceModelId.vad]);

    // The row offers neither a second download nor a delete while it runs: the
    // progress button is a disabled no-op.
    final progressButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('voice-model-progress-vad')),
    );
    expect(progressButton.onPressed, isNull);
    expect(find.byKey(const ValueKey('voice-model-delete-vad')), findsNothing);

    fake.installGate!.complete();
    await tester.pumpAndSettle();

    expect(find.text('Installed'), findsOneWidget);
    expect(find.text('Not downloaded'), findsNWidgets(2));
    expect(
      find.byKey(const ValueKey('voice-model-delete-vad')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('voice-model-delete-vad')));
    await tester.pumpAndSettle();

    expect(find.text('Not downloaded'), findsNWidgets(3));
    expect(fake.deleteCalls, [VoiceModelId.vad]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed download stays retryable and shows no progress', (
    tester,
  ) async {
    final fake = await pumpScreen(tester);
    fake.installError = StateError('network down');

    await tester.tap(find.byKey(const ValueKey('voice-model-download-vad')));
    await tester.pumpAndSettle();

    expect(find.text('Not downloaded'), findsNWidgets(3));
    expect(
      find.text('Download failed. Check your connection.'),
      findsOneWidget,
    );
    // The raw exception stays in the log, not on the card.
    expect(find.textContaining('network down'), findsNothing);
    expect(
      find.byKey(const ValueKey('voice-model-download-vad')),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _FakeVoiceModelDownloader extends VoiceModelDownloader {
  final Set<VoiceModelId> installed = {};
  final List<VoiceModelId> isInstalledCalls = [];
  final List<VoiceModelId> installCalls = [];
  final List<VoiceModelId> deleteCalls = [];
  Completer<void>? installGate;
  Object? installError;

  @override
  Future<bool> isInstalled(VoiceModelId id) async {
    isInstalledCalls.add(id);
    return installed.contains(id);
  }

  @override
  Future<void> install(
    VoiceModelId id, {
    void Function(double progress)? onProgress,
  }) async {
    installCalls.add(id);
    final error = installError;
    if (error != null) {
      onProgress?.call(0.5);
      throw error;
    }
    onProgress?.call(0.5);
    final gate = installGate;
    if (gate != null) {
      await gate.future;
    }
    installed.add(id);
    onProgress?.call(1);
  }

  @override
  Future<void> delete(VoiceModelId id) async {
    deleteCalls.add(id);
    installed.remove(id);
  }
}
