import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/models/enums.dart';
import 'package:localmind/core/services/mic_permission_service.dart';
import 'package:localmind/features/chat/providers/chat_notifier.dart';
import 'package:localmind/features/chat/providers/model_selection_providers.dart';
import 'package:localmind/features/servers/data/models/server.dart';
import 'package:localmind/features/stt/providers/stt_providers.dart';
import 'package:localmind/features/stt/utils/stt_error_messages.dart';
import 'package:localmind/features/tts/providers/tts_providers.dart';
import 'package:localmind/features/voice_mode/data/mic_voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_chat_gateway.dart';
import 'package:localmind/features/voice_mode/data/voice_engine.dart';
import 'package:localmind/features/voice_mode/data/voice_model_paths.dart';
import 'package:localmind/features/voice_mode/data/voice_speech_output.dart';
import 'package:localmind/features/voice_mode/providers/voice_mode_provider.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_controller.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';
import 'package:localmind/services/voice_feedback_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<_FakeVoiceSessionController> controllers;

  ProviderContainer buildContainer({
    FutureOr<VoiceSessionController> Function(Ref ref)? controllerFactory,
    Override? availabilityOverride,
    MicVoiceAudioSource? audioSource,
    MicPermissionClient? micPermission,
  }) {
    return ProviderContainer(
      overrides: [
        sttProvider.overrideWith(_StubSttNotifier.new),
        chatProvider.overrideWith(_StubChatNotifier.new),
        ttsProvider.overrideWith(_StubTtsNotifier.new),
        activeChatTargetProvider.overrideWithValue(_readyTarget),
        voiceFeedbackProvider.overrideWithValue(_NoopVoiceFeedbackService()),
        voiceLoopSupportedProvider.overrideWithValue(true),
        voiceMicPermissionProvider.overrideWithValue(
          micPermission ?? _FakeMicPermission(granted: true),
        ),
        availabilityOverride ??
            voiceLoopAvailableProvider.overrideWithValue(const AsyncData(true)),
        if (audioSource != null)
          voiceAudioSourceProvider.overrideWithValue(audioSource),
        voiceSessionControllerProvider.overrideWith(
          controllerFactory ?? (ref) => controllers.removeAt(0),
        ),
      ],
    );
  }

  setUp(() {
    controllers = [
      _FakeVoiceSessionController(),
      _FakeVoiceSessionController(),
    ];
  });

  test(
    'a terminal loop failure is replaced by a fresh controller on retry',
    () async {
      final container = buildContainer();
      addTearDown(container.dispose);
      final first = controllers[0];
      final second = controllers[1];
      final notifier = container.read(voiceModeProvider.notifier);

      notifier.startSession();
      await _flush();
      expect(first.startCalls, 1);
      expect(container.read(voiceModeProvider).phase, VoiceModePhase.idle);

      first.emitError(restartable: false);
      await _flush();
      expect(container.read(voiceModeProvider).phase, VoiceModePhase.error);
      expect(first.stopCalls, 1);

      await notifier.startListening();
      await _flush();

      expect(second.startCalls, 1);
      expect(container.read(voiceModeProvider).phase, VoiceModePhase.idle);
    },
  );

  test(
    'a wake timeout re-arms the same controller without a restart',
    () async {
      final container = buildContainer();
      addTearDown(container.dispose);
      final first = controllers[0];
      final second = controllers[1];
      final notifier = container.read(voiceModeProvider.notifier);

      notifier.startSession();
      await _flush();
      first.emitError(restartable: true);
      await _flush();
      expect(container.read(voiceModeProvider).phase, VoiceModePhase.error);
      expect(first.stopCalls, 0);

      await notifier.startListening();
      await _flush();

      expect(first.interruptCalls, 1);
      expect(second.startCalls, 0);
    },
  );

  test(
    'mute and end drive the loop controller, not the platform path',
    () async {
      final container = buildContainer();
      addTearDown(container.dispose);
      final first = controllers[0];
      final notifier = container.read(voiceModeProvider.notifier);

      notifier.startSession();
      await _flush();

      notifier.toggleMute();
      expect(first.muted, [true]);
      expect(container.read(voiceModeProvider).isMuted, isTrue);

      await notifier.endSession();
      expect(first.stopCalls, 1);
      expect(container.read(voiceModeProvider).isActive, isFalse);
    },
  );

  test(
    'an availability failure becomes an error instead of the wake hint',
    () async {
      final container = buildContainer(
        availabilityOverride: voiceLoopAvailableProvider.overrideWith(
          (ref) async => throw StateError('catalog offline'),
        ),
      );
      addTearDown(container.dispose);
      final notifier = container.read(voiceModeProvider.notifier);

      notifier.startSession();
      await _flush();

      final state = container.read(voiceModeProvider);
      expect(state.phase, VoiceModePhase.error);
      expect(state.isLoopSession, isTrue);
      expect(state.requiresModels, isFalse);
      expect(state.error, contains('catalog offline'));
      expect(controllers.first.startCalls, 0);
    },
  );

  test('a denied mic permission errors before the loop starts', () async {
    final mic = _FakeMicPermission(granted: false, permanent: true);
    final container = buildContainer(micPermission: mic);
    addTearDown(container.dispose);
    final notifier = container.read(voiceModeProvider.notifier);

    notifier.startSession();
    await _flush();

    final state = container.read(voiceModeProvider);
    expect(state.phase, VoiceModePhase.error);
    expect(state.error, micPermissionPermanentlyDeniedCode);
    expect(state.isActive, isTrue);
    expect(state.isLoopSession, isTrue);
    expect(state.requiresModels, isFalse);
    expect(state.autoApprovesTools, isFalse);
    expect(mic.requestCalls, 1);
    expect(controllers.first.startCalls, 0);
    expect(controllers, hasLength(2), reason: 'the controller was never read');
  });

  test('a granted mic permission after the prompt starts the loop', () async {
    final mic = _FakeMicPermission(granted: false, grantOnRequest: true);
    final container = buildContainer(micPermission: mic);
    addTearDown(container.dispose);
    final first = controllers.first;
    final notifier = container.read(voiceModeProvider.notifier);

    notifier.startSession();
    await _flush();

    final state = container.read(voiceModeProvider);
    expect(mic.requestCalls, 1);
    expect(state.phase, VoiceModePhase.idle);
    expect(state.error, isNull);
    expect(first.startCalls, 1);
  });

  test('auto-approval follows the live loop and its model guard', () async {
    expect(
      const VoiceModeState(isActive: true).autoApprovesTools,
      isTrue,
      reason: 'a live session, loop or legacy, bypasses approval',
    );
    expect(
      const VoiceModeState(
        isActive: true,
        requiresModels: true,
      ).autoApprovesTools,
      isFalse,
      reason: 'the models-missing state must not bypass tool approval',
    );
    expect(
      const VoiceModeState(
        isActive: true,
        phase: VoiceModePhase.error,
      ).autoApprovesTools,
      isFalse,
      reason: 'an errored session (e.g. permission denied) is not functional',
    );

    final container = buildContainer();
    addTearDown(container.dispose);
    final notifier = container.read(voiceModeProvider.notifier);
    notifier.startSession();
    await _flush();
    expect(container.read(voiceModeProvider).autoApprovesTools, isTrue);

    final ending = notifier.endSession();
    // The flag clears synchronously, before the teardown awaits.
    expect(container.read(voiceModeProvider).autoApprovesTools, isFalse);
    await ending;
  });

  test('missing models also disable auto-approval', () async {
    final container = buildContainer(
      availabilityOverride: voiceLoopAvailableProvider.overrideWithValue(
        const AsyncData(false),
      ),
    );
    addTearDown(container.dispose);

    container.read(voiceModeProvider.notifier).startSession();
    await _flush();

    final state = container.read(voiceModeProvider);
    expect(state.requiresModels, isTrue);
    expect(state.autoApprovesTools, isFalse);
    expect(controllers.first.startCalls, 0);
  });

  test(
    'a controller build failure invalidates the provider so retry rebuilds',
    () async {
      var attempts = 0;
      final retry = controllers.first;
      final container = buildContainer(
        controllerFactory: (ref) async {
          attempts++;
          if (attempts == 1) throw StateError('keyword copy failed');
          return retry;
        },
      );
      addTearDown(container.dispose);
      final notifier = container.read(voiceModeProvider.notifier);

      notifier.startSession();
      await _flush();
      expect(attempts, 1);
      expect(container.read(voiceModeProvider).phase, VoiceModePhase.error);
      expect(
        container.read(voiceModeProvider).error,
        contains('keyword copy failed'),
      );

      await notifier.startListening();
      await _flush();

      expect(attempts, 2);
      expect(retry.startCalls, 1);
      expect(container.read(voiceModeProvider).phase, VoiceModePhase.idle);
    },
  );

  test('a microphone error stops the loop controller and detaches', () async {
    final source = _FakeMicAudioSource();
    final container = buildContainer(audioSource: source);
    addTearDown(container.dispose);
    final first = controllers.first;
    final notifier = container.read(voiceModeProvider.notifier);

    notifier.startSession();
    await _flush();
    expect(container.read(voiceModeProvider).phase, VoiceModePhase.idle);

    source.emitError(StateError('mic dead'));
    await _flush();

    final state = container.read(voiceModeProvider);
    expect(state.phase, VoiceModePhase.error);
    expect(state.error, contains('Microphone unavailable'));
    expect(first.stopCalls, 1);
    expect(source.hasListener, isFalse);
  });

  test('a retry cannot bypass a newly unavailable model set', () async {
    var available = true;
    final container = buildContainer(
      availabilityOverride: voiceLoopAvailableProvider.overrideWith(
        (ref) async => available,
      ),
    );
    addTearDown(container.dispose);
    final first = controllers.first;
    final second = controllers[1];
    final notifier = container.read(voiceModeProvider.notifier);

    notifier.startSession();
    await _flush();
    expect(container.read(voiceModeProvider).phase, VoiceModePhase.idle);

    first.emitError(restartable: false);
    await _flush();
    expect(container.read(voiceModeProvider).phase, VoiceModePhase.error);

    available = false;
    container.invalidate(voiceLoopAvailableProvider);
    await notifier.startListening();
    await _flush();

    final state = container.read(voiceModeProvider);
    expect(state.phase, VoiceModePhase.error);
    expect(state.requiresModels, isTrue);
    expect(second.startCalls, 0);
  });

  test('disposing the notifier stops the loop controller', () async {
    final container = buildContainer();
    final first = controllers.first;
    final notifier = container.read(voiceModeProvider.notifier);

    notifier.startSession();
    await _flush();
    expect(first.startCalls, 1);

    container.dispose();
    await _flush();

    expect(first.stopCalls, 1);
  });

  test('the controller is disposed before its engine', () async {
    final log = <String>[];
    final engine = _RecordingEngine(log);
    final container = ProviderContainer(
      overrides: [
        voiceChatGatewayProvider.overrideWithValue(_FakeChatGateway()),
        voiceSpeechOutputProvider.overrideWithValue(_FakeSpeechOutput()),
        voiceModelPathsProvider.overrideWith((ref) async => _paths),
        voiceEngineFactoryProvider.overrideWithValue(
          (paths, wakeMode) => engine,
        ),
        voiceSessionControllerFactoryProvider.overrideWithValue(
          ({
            required VoiceAudioSource audio,
            required VoiceEngine engine,
            required VoiceChatGateway chat,
            required VoiceSpeechOutput speech,
          }) => _RecordingController(
            audio: audio,
            engine: engine,
            chat: chat,
            speech: speech,
            log: log,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(voiceSessionControllerProvider.future);
    container.dispose();
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    expect(log, ['controller', 'engine']);
  });
}

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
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
  var _restartable = false;
  var startCalls = 0;
  var stopCalls = 0;
  var interruptCalls = 0;
  final muted = <bool>[];

  @override
  Stream<VoiceSessionSnapshot> get snapshots => _snapshots.stream;

  @override
  VoiceSessionSnapshot get snapshot => _snapshot;

  @override
  bool get isRestartableError => _restartable;

  @override
  Future<void> start() async {
    startCalls++;
    _restartable = false;
    _snapshot = const VoiceSessionSnapshot(phase: VoiceSessionPhase.armed);
    _snapshots.add(_snapshot);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    await _snapshots.close();
  }

  @override
  Future<void> interrupt() async {
    interruptCalls++;
    _restartable = false;
    _snapshot = const VoiceSessionSnapshot(phase: VoiceSessionPhase.armed);
    _snapshots.add(_snapshot);
  }

  @override
  void setMuted(bool value) {
    muted.add(value);
    _snapshot = VoiceSessionSnapshot(phase: _snapshot.phase, isMuted: value);
    _snapshots.add(_snapshot);
  }

  void emitError({required bool restartable}) {
    _restartable = restartable;
    _snapshot = VoiceSessionSnapshot(
      phase: VoiceSessionPhase.error,
      error: restartable ? "I didn't catch that. Please try again." : 'boom',
    );
    _snapshots.add(_snapshot);
  }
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

class _StubSttNotifier extends SttNotifier {
  @override
  SttState build() => const SttState();
}

class _StubChatNotifier extends ChatNotifier {
  @override
  ChatState build() => const ChatState();

  @override
  Future<void> cancelStream() async {}
}

class _StubTtsNotifier extends TtsNotifier {
  @override
  TtsState build() => const TtsState();

  @override
  Future<void> stop() async {}
}

class _FakeMicAudioSource extends MicVoiceAudioSource {
  final _errors = StreamController<Object>.broadcast();

  @override
  Stream<Object> get errors => _errors.stream;

  @override
  Stream<VoiceAudioFrame> get frames => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  void emitError(Object error) => _errors.add(error);

  bool get hasListener => _errors.hasListener;
}

class _FakeMicPermission extends MicPermissionClient {
  _FakeMicPermission({
    required this.granted,
    this.permanent = false,
    this.grantOnRequest = false,
  });

  bool granted;
  final bool permanent;
  final bool grantOnRequest;
  var requestCalls = 0;

  @override
  Future<bool> isGranted() async => granted;

  @override
  Future<bool> isPermanentlyDenied() async => permanent;

  @override
  Future<bool> request() async {
    requestCalls++;
    if (grantOnRequest) granted = true;
    return granted;
  }
}

class _RecordingController extends VoiceSessionController {
  _RecordingController({
    required super.audio,
    required super.engine,
    required super.chat,
    required super.speech,
    required this.log,
  });

  final List<String> log;

  @override
  Future<void> dispose() async {
    log.add('controller');
    await super.dispose();
  }
}

class _RecordingEngine implements VoiceEngine {
  _RecordingEngine(this.log);

  final List<String> log;

  @override
  Stream<VoiceEngineEvent> get events => const Stream.empty();

  @override
  Future<void> start() async {}

  @override
  void accept(Float32List samples) {}

  @override
  void reset() {}

  @override
  Future<void> dispose() async {
    log.add('engine');
  }
}

const _paths = VoiceModelPaths(
  vad: 'vad',
  asrEncoder: 'asr-encoder',
  asrDecoder: 'asr-decoder',
  asrJoiner: 'asr-joiner',
  asrTokens: 'asr-tokens',
  kwsEncoder: 'kws-encoder',
  kwsDecoder: 'kws-decoder',
  kwsJoiner: 'kws-joiner',
  kwsTokens: 'kws-tokens',
  kwsBpe: 'kws-bpe',
  keywords: 'keywords',
);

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
