import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_model_catalog.dart';
import 'package:localmind/features/voice_mode/data/voice_model_downloader.dart';
import 'package:localmind/features/voice_mode/providers/voice_model_manager_provider.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeVoiceModelDownloader fake;
  late ProviderContainer container;

  Future<VoiceModelManagerNotifier> pumpProvider({
    Set<VoiceModelId> installed = const {},
  }) async {
    fake = _FakeVoiceModelDownloader()..installed.addAll(installed);
    container = ProviderContainer(
      overrides: [voiceModelDownloaderProvider.overrideWithValue(fake)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(voiceModelManagerProvider.notifier);
    // Let the notifier's own build-time refresh finish before a test starts one.
    await pumpEventQueue();
    return notifier;
  }

  test(
    'a refresh started before a delete does not resurrect the model',
    () async {
      final notifier = await pumpProvider(installed: {VoiceModelId.vad});

      expect(
        container.read(voiceModelManagerProvider).isInstalled(VoiceModelId.vad),
        isTrue,
      );

      // The refresh reads "installed" now, then pauses before applying.
      final gate = fake.gate = Completer<void>();
      final refresh = notifier.refresh();
      await pumpEventQueue();

      await notifier.delete(VoiceModelId.vad);

      gate.complete();
      await refresh;

      final state = container.read(voiceModelManagerProvider);
      expect(state.isInstalled(VoiceModelId.vad), isFalse);
      expect(state.loading, isFalse);
    },
  );

  test(
    'a refresh during a download keeps progress and clears loading',
    () async {
      final notifier = await pumpProvider();

      final gate = fake.gate = Completer<void>();
      final refresh = notifier.refresh();
      await pumpEventQueue();

      final installGate = fake.installGate = Completer<void>();
      final install = notifier.install(VoiceModelId.vad);
      await pumpEventQueue();

      expect(
        container
            .read(voiceModelManagerProvider)
            .isDownloading(VoiceModelId.vad),
        isTrue,
      );

      gate.complete();
      await refresh;

      var state = container.read(voiceModelManagerProvider);
      expect(state.isInstalled(VoiceModelId.vad), isFalse);
      expect(state.progressFor(VoiceModelId.vad), 0.5);
      expect(state.loading, isFalse);

      installGate.complete();
      await install;

      state = container.read(voiceModelManagerProvider);
      expect(state.isInstalled(VoiceModelId.vad), isTrue);
      expect(state.isDownloading(VoiceModelId.vad), isFalse);
    },
  );
}

class _FakeVoiceModelDownloader extends VoiceModelDownloader {
  final Set<VoiceModelId> installed = {};
  Completer<void>? gate;
  Completer<void>? installGate;

  @override
  Future<bool> isInstalled(VoiceModelId id) async {
    // Snapshot before waiting, so a gated call recreates the filesystem answer
    // the refresh read before another operation changed it.
    final result = installed.contains(id);
    final current = gate;
    if (current != null) await current.future;
    return result;
  }

  @override
  Future<void> install(
    VoiceModelId id, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.5);
    final current = installGate;
    if (current != null) await current.future;
    installed.add(id);
    onProgress?.call(1);
  }

  @override
  Future<void> delete(VoiceModelId id) async {
    installed.remove(id);
  }
}
