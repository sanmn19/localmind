import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/providers/storage_providers.dart';
import 'package:localmind/core/services/mic_permission_service.dart';
import 'package:localmind/features/chat/providers/chat_notifier.dart';
import 'package:localmind/features/chat/providers/model_selection_providers.dart';
import 'package:localmind/features/servers/data/models/server.dart';
import 'package:localmind/features/tts/providers/tts_providers.dart';
import 'package:localmind/features/voice_mode/data/voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_chat_gateway.dart';
import 'package:localmind/features/voice_mode/data/voice_engine.dart';
import 'package:localmind/features/voice_mode/data/voice_model_catalog.dart';
import 'package:localmind/features/voice_mode/data/voice_model_downloader.dart';
import 'package:localmind/features/voice_mode/data/voice_speech_output.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_controller.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';
import 'package:localmind/features/voice_mode/views/components/voice_visualizer.dart';
import 'package:localmind/features/voice_mode/views/voice_mode_overlay.dart';
import 'package:localmind/l10n/app_localizations.dart';
import 'package:localmind/services/voice_feedback_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_FakeVoiceSessionController> pumpOverlay(
    WidgetTester tester, {
    required bool available,
    _LoopAvailability? availability,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final controller = _FakeVoiceSessionController();
    final loop = availability ?? _LoopAvailability(available);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          voiceLoopSupportedProvider.overrideWithValue(true),
          voiceMicPermissionProvider.overrideWithValue(
            const _GrantedMicPermission(),
          ),
          voiceLoopAvailableProvider.overrideWith((ref) async => loop.value),
          voiceModelDownloaderProvider.overrideWithValue(
            _FakeVoiceModelDownloader(),
          ),
          voiceSessionControllerProvider.overrideWithValue(
            AsyncValue.data(controller),
          ),
          activeChatTargetProvider.overrideWithValue(_readyTarget),
          chatProvider.overrideWith(_StubChatNotifier.new),
          ttsProvider.overrideWith(_StubTtsNotifier.new),
          voiceFeedbackProvider.overrideWithValue(_NoopVoiceFeedbackService()),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const VoiceModeOverlay(),
        ),
      ),
    );

    // The overlay starts the session from a post-frame callback and the loop
    // resolves its availability future before starting the controller. Pump
    // in short slices: the visualizer repeats forever, so settling is not an
    // option.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    // Let the idle text's AnimatedSwitcher finish so the outgoing legacy copy
    // is not still fading out during assertions.
    await tester.pump(const Duration(milliseconds: 400));
    return controller;
  }

  testWidgets(
    'the loop overlay shows the wake hint, tool warning, stop and mute without send',
    (tester) async {
      final controller = await pumpOverlay(tester, available: true);

      expect(controller.startCalls, 1);
      expect(find.text('Say Hey LocalMind'), findsOneWidget);
      expect(find.text('Listening for "Hey LocalMind"'), findsOneWidget);
      expect(find.text('Tap to start speaking'), findsNothing);
      expect(find.text('Voice mode runs tools automatically'), findsOneWidget);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.text('Mute'), findsOneWidget);
      expect(find.text('Send'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('missing models show the download prompt and no wake hint', (
    tester,
  ) async {
    final controller = await pumpOverlay(tester, available: false);

    expect(controller.startCalls, 0);
    expect(
      find.text('Download voice models to use hands-free mode'),
      findsOneWidget,
    );
    expect(find.text('Say Hey LocalMind'), findsNothing);
    expect(find.text('Mute'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('installing models from the prompt restarts the loop on return', (
    tester,
  ) async {
    final loop = _LoopAvailability(false);
    final controller = await pumpOverlay(
      tester,
      available: false,
      availability: loop,
    );

    expect(
      find.text('Download voice models to use hands-free mode'),
      findsOneWidget,
    );
    expect(controller.startCalls, 0);

    // The prompt button sits under the orb in the 600px test viewport, so drive
    // its callback directly rather than through a possibly-clipped hit test.
    final openButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, 'Open voice models'),
    );
    openButton.onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Voice models'), findsOneWidget);

    // The user installs the missing models while the manager is open.
    loop.value = true;

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // Returning re-checks availability and restarts the loop instead of
    // leaving the prompt and its inert orb behind.
    expect(controller.startCalls, 1);
    expect(
      find.text('Download voice models to use hands-free mode'),
      findsNothing,
    );
    expect(find.text('Say Hey LocalMind'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the loop orb retries once the models become available', (
    tester,
  ) async {
    final loop = _LoopAvailability(false);
    final controller = await pumpOverlay(
      tester,
      available: false,
      availability: loop,
    );

    expect(
      find.text('Download voice models to use hands-free mode'),
      findsOneWidget,
    );
    expect(controller.startCalls, 0);

    // The missing models were installed elsewhere; the orb re-checks instead of
    // staying inert behind the prompt.
    loop.value = true;
    await tester.tap(find.byType(VoiceVisualizer));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(controller.startCalls, 1);
    expect(
      find.text('Download voice models to use hands-free mode'),
      findsNothing,
    );
    expect(find.text('Say Hey LocalMind'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the loop orb toggles mute while armed', (tester) async {
    final controller = await pumpOverlay(tester, available: true);

    await tester.tap(find.byType(VoiceVisualizer));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump(const Duration(milliseconds: 400));

    expect(controller.muted, [true]);
    expect(find.text('Unmute'), findsOneWidget);
    expect(find.text('Microphone muted — tap to unmute'), findsOneWidget);
    expect(find.text('Say Hey LocalMind'), findsNothing);
    expect(find.text('Listening for "Hey LocalMind"'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the loop orb interrupts a reply', (tester) async {
    final controller = await pumpOverlay(tester, available: true);

    controller.emitPhase(VoiceSessionPhase.thinking);
    await tester.pump();

    await tester.tap(find.byType(VoiceVisualizer));
    await tester.pump(const Duration(milliseconds: 20));

    expect(controller.interruptCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the mute pill shares the stop control center line', (
    tester,
  ) async {
    await pumpOverlay(tester, available: true);

    final stop = tester.getCenter(
      find.byKey(const ValueKey('voice-stop-control')),
    );
    final mute = tester.getCenter(
      find.byKey(const ValueKey('voice-loop-mute-control')),
    );

    expect((stop.dy - mute.dy).abs(), lessThan(1.0));
    expect(tester.takeException(), isNull);
  });
}

/// Mutable stand-in for the availability future, so a test can model the user
/// installing the models while the manager screen is open.
class _LoopAvailability {
  _LoopAvailability(this.value);

  bool value;
}

/// Keeps the manager screen off the real filesystem when the prompt is opened.
class _FakeVoiceModelDownloader extends VoiceModelDownloader {
  @override
  Future<bool> isInstalled(VoiceModelId id) async => false;

  @override
  Future<void> install(
    VoiceModelId id, {
    void Function(double progress)? onProgress,
  }) async {}

  @override
  Future<void> delete(VoiceModelId id) async {}
}

final _readyTarget = ActiveChatTarget(
  server: Server(
    id: 'remote',
    name: 'Remote',
    type: ServerType.ollama,
    host: '127.0.0.1',
    port: 11434,
    createdAt: DateTime.utc(2026, 8, 13),
    lastConnectedAt: DateTime.utc(2026, 8, 13),
    status: ConnectionStatus.connected,
  ),
  selectedModel: null,
  effectiveModelId: 'default',
  modelLabel: 'Default model',
);

class _FakeVoiceSessionController extends VoiceSessionController {
  _FakeVoiceSessionController()
    : super(
        audio: _FakeAudioSource(),
        engine: _FakeVoiceEngine(),
        chat: _FakeChatGateway(),
        speech: _FakeSpeechOutput(),
      );

  final _snapshots = StreamController<VoiceSessionSnapshot>.broadcast(
    sync: true,
  );
  var _snapshot = const VoiceSessionSnapshot(phase: VoiceSessionPhase.armed);
  var startCalls = 0;
  var interruptCalls = 0;
  final muted = <bool>[];

  @override
  Stream<VoiceSessionSnapshot> get snapshots => _snapshots.stream;

  @override
  VoiceSessionSnapshot get snapshot => _snapshot;

  @override
  bool get isRestartableError => false;

  @override
  Future<void> start() async {
    startCalls++;
    _snapshot = const VoiceSessionSnapshot(phase: VoiceSessionPhase.armed);
    _snapshots.add(_snapshot);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    await _snapshots.close();
  }

  @override
  Future<void> interrupt() async {
    interruptCalls++;
    emitPhase(VoiceSessionPhase.armed);
  }

  @override
  void setMuted(bool value) {
    muted.add(value);
    _snapshot = VoiceSessionSnapshot(
      phase: _snapshot.phase,
      transcript: _snapshot.transcript,
      reply: _snapshot.reply,
      error: _snapshot.error,
      isMuted: value,
    );
    _snapshots.add(_snapshot);
  }

  void emitPhase(VoiceSessionPhase phase) {
    _snapshot = VoiceSessionSnapshot(phase: phase, isMuted: _snapshot.isMuted);
    _snapshots.add(_snapshot);
  }
}

class _GrantedMicPermission implements MicPermissionClient {
  const _GrantedMicPermission();

  @override
  Future<bool> isGranted() async => true;

  @override
  Future<bool> isPermanentlyDenied() async => false;

  @override
  Future<bool> request() async => true;
}

class _FakeAudioSource implements VoiceAudioSource {
  @override
  Stream<VoiceAudioFrame> get frames => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}
}

class _FakeVoiceEngine implements VoiceEngine {
  @override
  Stream<VoiceEngineEvent> get events => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  void accept(Float32List samples) {}

  @override
  void reset() {}

  @override
  Future<void> dispose() async {}
}

class _FakeChatGateway implements VoiceChatGateway {
  @override
  Stream<String> send(String text) => const Stream.empty();

  @override
  Future<void> cancel() async {}
}

class _FakeSpeechOutput implements VoiceSpeechOutput {
  @override
  Future<void> speakAndWait(String text) async {}

  @override
  Future<void> stop() async {}
}

class _StubChatNotifier extends ChatNotifier {
  @override
  ChatState build() => const ChatState();
}

class _StubTtsNotifier extends TtsNotifier {
  @override
  TtsState build() => const TtsState();
}

class _NoopVoiceFeedbackService implements VoiceFeedbackService {
  @override
  Future<void> dispose() async {}

  @override
  Future<void> playConnected() async {}

  @override
  Future<void> playDisconnected() async {}

  @override
  Future<void> playGenerating() async {}

  @override
  Future<void> playListening() async {}

  @override
  Future<void> preload() async {}
}
