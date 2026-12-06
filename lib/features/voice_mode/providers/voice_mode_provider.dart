import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logger/app_logger.dart';
import '../../../core/providers/chat_background_service_provider.dart';
import '../../../services/voice_feedback_service.dart';
import '../../chat/providers/chat_providers.dart';
import '../../stt/providers/stt_providers.dart';
import '../../stt/utils/stt_error_messages.dart';
import '../../tts/providers/tts_providers.dart';
import 'voice_session_controller.dart';
import 'voice_session_providers.dart';

/// The phase of the voice-to-voice conversation loop.
enum VoiceModePhase {
  /// Overlay is open but idle — waiting for the user to start.
  idle,

  /// Actively listening for user speech via STT.
  listening,

  /// User speech captured; the composed message is being sent.
  processing,

  /// Transitional: retained for palette rendering compatibility. The local
  /// loop speaks through its session controller; the legacy platform path
  /// hands the message to the chat without speaking inline.
  speaking,

  /// The message was handed to the chat. The overlay closes and the user
  /// lands in the conversation thread.
  sent,

  /// An error occurred in one of the phases.
  error,
}

class VoiceModeState {
  final bool isActive;
  final VoiceModePhase phase;
  final String transcript;
  final String response;
  final bool isMuted;
  final String? error;

  /// Live microphone input level in 0..1, set from the STT
  /// `onSoundLevelChange` callback. 0 when not listening.
  final double micLevel;

  /// An assistant screen snapshot is waiting to be attached to the next
  /// voice send.
  final bool screenshotPending;

  /// When a snapshot is pending, the user can exclude it from the next
  /// send entirely.
  final bool excludeScreenshot;

  /// True when this session runs the local hands-free loop instead of the
  /// platform speech recognizer.
  final bool isLoopSession;

  /// True when the Android loop cannot run because its models are not
  /// installed. The overlay shows the download prompt instead of the wake hint.
  final bool requiresModels;

  const VoiceModeState({
    this.isActive = false,
    this.phase = VoiceModePhase.idle,
    this.transcript = '',
    this.response = '',
    this.isMuted = false,
    this.error,
    this.micLevel = 0,
    this.screenshotPending = false,
    this.excludeScreenshot = false,
    this.isLoopSession = false,
    this.requiresModels = false,
  });

  /// True while a live session can bypass the tool-approval dialog.
  ///
  /// The overlay's tool warning must use the same condition, so a session that
  /// stopped auto-approving (e.g. the models-missing or permission-denied
  /// state) also stops claiming that tools run automatically. Legacy iOS/macOS
  /// sessions keep `requiresModels == false` and stay out of the error phase, so
  /// they keep their auto-approval.
  bool get autoApprovesTools =>
      isActive && !requiresModels && phase != VoiceModePhase.error;

  VoiceModeState copyWith({
    bool? isActive,
    VoiceModePhase? phase,
    String? transcript,
    String? response,
    bool? isMuted,
    String? error,
    bool clearError = false,
    double? micLevel,
    bool? screenshotPending,
    bool? excludeScreenshot,
    bool? isLoopSession,
    bool? requiresModels,
  }) {
    return VoiceModeState(
      isActive: isActive ?? this.isActive,
      phase: phase ?? this.phase,
      transcript: transcript ?? this.transcript,
      response: response ?? this.response,
      isMuted: isMuted ?? this.isMuted,
      error: clearError ? null : (error ?? this.error),
      micLevel: micLevel ?? this.micLevel,
      screenshotPending: screenshotPending ?? this.screenshotPending,
      excludeScreenshot: excludeScreenshot ?? this.excludeScreenshot,
      isLoopSession: isLoopSession ?? this.isLoopSession,
      requiresModels: requiresModels ?? this.requiresModels,
    );
  }
}

final voiceModeProvider = NotifierProvider<VoiceModeNotifier, VoiceModeState>(
  () {
    return VoiceModeNotifier();
  },
);

class VoiceModeNotifier extends Notifier<VoiceModeState> {
  /// Tracks whether we are currently orchestrating a voice session so
  /// listeners don't fire after the session has been torn down.
  bool _active = false;
  bool _isSendingTranscript = false;
  int _listenAttempt = 0;
  String? _assistantScreenshotPath;

  /// True while the session runs the local hands-free loop.
  bool _loopSession = false;
  int _loopAttempt = 0;
  VoiceSessionController? _controller;
  StreamSubscription<VoiceSessionSnapshot>? _snapshotSubscription;
  StreamSubscription<Object>? _audioErrorSubscription;

  bool get _loopSupported => ref.read(voiceLoopSupportedProvider);

  /// Ensures RECORD_AUDIO is granted before the loop opens the microphone.
  ///
  /// Returns true when capture may proceed. A denied request sets the overlay's
  /// error (permanent denial is distinguished so the view can offer the OS
  /// settings jump) and returns false. A broken permission channel is not
  /// fatal: the native bridge still reports its own failure, so the check is
  /// skipped and the old flow continues.
  Future<bool> _ensureLoopMicPermission() async {
    final client = ref.read(voiceMicPermissionProvider);
    bool granted;
    try {
      granted = await client.isGranted();
      if (!granted) granted = await client.request();
    } catch (error) {
      Log.error('Voice loop mic permission check failed: $error');
      return true;
    }
    if (granted) return true;

    var code = micPermissionDeniedCode;
    try {
      if (await client.isPermanentlyDenied()) {
        code = micPermissionPermanentlyDeniedCode;
      }
    } catch (error) {
      Log.warning('Voice loop permanent-denial check failed: $error');
    }
    if (!_active || !ref.mounted) return false;
    state = state.copyWith(
      isActive: true,
      phase: VoiceModePhase.error,
      isLoopSession: true,
      requiresModels: false,
      error: code,
      micLevel: 0,
    );
    ref.read(voiceFeedbackProvider).playDisconnected();
    return false;
  }

  @override
  VoiceModeState build() {
    // A server or genuinely loaded model can become available while the voice
    // overlay is open. Resume automatically instead of leaving the user on a
    // stale selection error.
    ref.listen<ActiveChatTarget>(activeChatTargetProvider, (previous, next) {
      final waitingForTarget =
          state.phase == VoiceModePhase.error &&
          (state.error == modelSelectionRequiredMessage ||
              state.error == 'No server connected');
      if (_active && waitingForTarget && next.isReady) {
        unawaited(startListening());
      }
    });

    // Listen to STT errors and show them directly on the voice screen. The
    // raw code is kept in state and localized by the view. The local loop has
    // its own failures through the session snapshots.
    ref.listen<String?>(sttProvider.select((s) => s.error), (previous, next) {
      if (!_active || _loopSupported || next == null) return;
      state = state.copyWith(phase: VoiceModePhase.error, error: next);
      ref.read(voiceFeedbackProvider).playDisconnected();
    });

    // The notifier can outlive the overlay while a loop controller is still
    // hot (hot reload, provider invalidation). Drop its listeners and stop the
    // controller; the session controller provider owns actual disposal.
    ref.onDispose(_disposeLoopListeners);

    return const VoiceModeState();
  }

  void _disposeLoopListeners() {
    _active = false;
    _snapshotSubscription?.cancel();
    _snapshotSubscription = null;
    _audioErrorSubscription?.cancel();
    _audioErrorSubscription = null;
    final controller = _controller;
    _controller = null;
    if (controller != null) unawaited(controller.stop());
  }

  // ──────────────────────────────────────────────────────
  // Public API
  // ──────────────────────────────────────────────────────

  /// Begin the voice mode session. Called when the overlay opens.
  ///
  /// [assistantScreenshotPath] points at a screen snapshot captured on the
  /// Android assistant invocation. It is only attached when the message is
  /// actually sent — and can be excluded for the session by the user — so
  /// sending without speech submits the screenshot alone in a fresh thread
  /// when the active model can see images.
  void startSession({String? assistantScreenshotPath}) {
    _active = true;
    _assistantScreenshotPath = assistantScreenshotPath;
    final loopSession = _loopSupported;
    _loopSession = loopSession;
    state = VoiceModeState(
      isActive: true,
      phase: VoiceModePhase.idle,
      screenshotPending: assistantScreenshotPath != null,
      isLoopSession: loopSession,
    );

    if (loopSession) {
      // Re-check on every open so a model installed since the last session is
      // picked up instead of serving a cached "not available" result.
      ref.invalidate(voiceLoopAvailableProvider);
      unawaited(_startLoopSession());
      return;
    }

    if (!_ensureChatTarget()) return;
    ref.read(voiceFeedbackProvider).playConnected();
    // Auto-start listening.
    startListening();
  }

  /// Attach or drop the pending assistant snapshot for the next send.
  void toggleExcludeScreenshot() {
    state = state.copyWith(excludeScreenshot: !state.excludeScreenshot);
  }

  /// Start listening for user speech.
  Future<void> startListening() async {
    if (!_active || !ref.mounted) return;
    if (_loopSupported) {
      await _startLoopListening();
      return;
    }
    final attempt = ++_listenAttempt;
    if (!_ensureChatTarget()) return;

    _isSendingTranscript = false;
    state = state.copyWith(
      isActive: true,
      phase: VoiceModePhase.listening,
      transcript: '',
      response: '',
      micLevel: 0,
      clearError: true,
    );

    ref.read(voiceFeedbackProvider).playListening();

    final stt = ref.read(sttProvider.notifier);
    final available = await stt.initSpeech();
    if (!_isCurrentListenAttempt(attempt)) return;
    if (!available) {
      // Distinguish a missing recognizer (#100) from a microphone permission
      // that is genuinely missing or refused. A plain `false` with no code
      // follows the plugin's own permission signal and stays a permission
      // problem, matching the model-guard spec.
      final code = ref.read(sttProvider).error;
      final noRecognizer = code == sttUnavailableCode;
      state = state.copyWith(
        phase: VoiceModePhase.error,
        error: noRecognizer
            ? sttUnavailableCode
            : 'Microphone permission is required for voice mode.',
        micLevel: 0,
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }

    // Hold a microphone-typed foreground service so that voice capture
    // survives when the app is backgrounded on Android 14+. Must run
    // after permission has been granted and while this activity is visible.
    final background = ref.read(chatBackgroundServiceProvider);
    final micStarted = await background.startMic();
    if (!_isCurrentListenAttempt(attempt)) {
      if (micStarted) await background.stopMic();
      return;
    }
    if (!micStarted) {
      state = state.copyWith(
        phase: VoiceModePhase.error,
        error:
            'Could not start microphone access. Open LocalMind and try again.',
        micLevel: 0,
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }

    await stt.startListening(
      onResult: (words) {
        if (!_active || !ref.mounted) return;
        if (words.isNotEmpty) {
          state = state.copyWith(transcript: words);
        }
      },
      onFinal: (finalWords) async {
        if (!_active || !ref.mounted) return;
        if (_isSendingTranscript) return;
        final text = finalWords.trim().isNotEmpty
            ? finalWords
            : state.transcript;
        // Silence alone never fires a send; the user taps Send (or an
        // attached screenshot makes it meaningful).
        if (text.trim().isEmpty) return;
        _isSendingTranscript = true;
        await stopListeningAndSend();
      },
      onSoundLevelChange: (level) {
        if (!_active || !ref.mounted) return;
        // Skip the rebuild when the value hasn't materially changed
        // (riverpod notifies listeners on every distinct copyWith).
        if ((state.micLevel - level).abs() < 0.01) return;
        state = state.copyWith(micLevel: level);
      },
    );
  }

  /// Stop listening and hand the composed message (transcript and/or the
  /// assistant's screen snapshot) to the chat. The overlay transitions to
  /// the conversation thread once this runs.
  Future<void> stopListeningAndSend() async {
    // The hands-free loop owns its turns; only the platform recognizer path
    // hands a composed message to the chat here.
    if (_loopSupported || _loopSession) return;
    if (!_active || !ref.mounted) return;
    _listenAttempt++;

    final stt = ref.read(sttProvider.notifier);
    await stt.stopListening();
    // Release the microphone-typed foreground service as soon as capture
    // is done. The transcript is in hand and the LLM will be polled by
    // the inference FGS path, not the mic one.
    await ref.read(chatBackgroundServiceProvider).stopMic();
    if (!_active || !ref.mounted) return;

    final transcript = state.transcript.trim();
    final attachments = <File>[];
    final screenshot = _assistantScreenshotPath;
    if (screenshot != null &&
        !state.excludeScreenshot &&
        _activeModelSupportsVision()) {
      attachments.add(File(screenshot));
      // The snapshot opens its own fresh thread so the conversation starts
      // from the screen the assistant was fired on.
      try {
        await ref.read(chatProvider.notifier).startNewConversation();
      } catch (e) {
        if (!_active || !ref.mounted) return;
        Log.error('Voice mode thread creation error: $e');
        state = state.copyWith(
          phase: VoiceModePhase.error,
          error: e.toString(),
        );
        return;
      }
    }

    if (transcript.isEmpty && attachments.isEmpty) {
      // Nothing was recognized and there is nothing to attach — a sendless
      // send is not allowed.
      state = state.copyWith(
        phase: VoiceModePhase.error,
        error: 'No speech recognized. Tap to try again.',
        micLevel: 0,
      );
      return;
    }

    state = state.copyWith(
      phase: VoiceModePhase.processing,
      response: '',
      micLevel: 0,
    );

    try {
      await ref
          .read(chatProvider.notifier)
          .sendMessage(
            transcript,
            attachments: attachments.isEmpty ? null : attachments,
          );
    } catch (e) {
      if (!_active || !ref.mounted) return;
      Log.error('Voice mode send error: $e');
      state = state.copyWith(phase: VoiceModePhase.error, error: e.toString());
      return;
    }
    if (!_active || !ref.mounted) return;
    state = state.copyWith(phase: VoiceModePhase.sent);
  }

  /// Toggle mute (pause listening without ending session).
  void toggleMute() {
    if (_loopSession) {
      final muted = !state.isMuted;
      _controller?.setMuted(muted);
      state = state.copyWith(isMuted: muted);
      return;
    }
    state = state.copyWith(isMuted: !state.isMuted);
  }

  /// Abandon the loop's current reply and return to listening (armed).
  ///
  /// The overlay's orb uses this while the loop is thinking or speaking. A
  /// terminal controller failure cannot be interrupted; that flow is handled by
  /// [startListening], which rebuilds the controller.
  Future<void> interruptLoop() async {
    if (!_loopSession || !_active || !ref.mounted) return;
    final controller = _controller;
    if (controller == null) return;
    await controller.interrupt();
  }

  /// End the entire voice session and reset everything.
  Future<void> endSession() async {
    final wasLoop = _loopSession;
    _active = false;
    _loopSession = false;
    // Clear the active flag synchronously, before any teardown await: chat tool
    // approvals read it on every call, so a session that is closing must stop
    // auto-approving immediately, not once audio is released.
    if (ref.mounted) {
      state = state.copyWith(isActive: false);
    }
    _loopAttempt++;
    _listenAttempt++;
    _isSendingTranscript = false;

    if (wasLoop) {
      await _endLoopSession();
    } else {
      await _endLegacySession();
    }

    _deleteAssistantScreenshot();
    if (ref.mounted) {
      state = const VoiceModeState();
    }
  }

  Future<void> _endLegacySession() async {
    // Cancel speech recognition before releasing the microphone service so
    // the recognizer never continues using an already-stopped FGS.
    try {
      if (ref.mounted) {
        final stt = ref.read(sttProvider.notifier);
        await stt.cancelListening();
      }
    } catch (e) {
      Log.error('Voice mode STT cancel error: $e');
    }

    // Always release the mic FGS, even if listening never started cleanly.
    try {
      await ref.read(chatBackgroundServiceProvider).stopMic();
    } catch (e) {
      Log.error('Voice mode mic service stop error: $e');
    }

    if (ref.mounted) {
      ref.read(voiceFeedbackProvider).playDisconnected();
    }

    // Stop TTS if something is still speaking.
    try {
      if (ref.mounted) {
        final tts = ref.read(ttsProvider.notifier);
        await tts.stop();
      }
    } catch (e) {
      Log.error('Voice mode TTS stop error: $e');
    }
  }

  Future<void> _endLoopSession() async {
    await _teardownLoop();
    if (ref.mounted) {
      ref.read(voiceFeedbackProvider).playDisconnected();
    }
  }

  // ──────────────────────────────────────────────────────
  // Local hands-free loop
  // ──────────────────────────────────────────────────────

  Future<void> _startLoopSession() async {
    // A second startSession without endSession still begins from a clean
    // controller and engine.
    if (_controller != null || _snapshotSubscription != null) {
      await _teardownLoop(releaseTts: false);
    }
    if (!_active || !ref.mounted) return;

    if (!await _ensureLoopMicPermission()) return;
    if (!_active || !ref.mounted) return;

    final bool available;
    try {
      available = await ref.read(voiceLoopAvailableProvider.future);
    } catch (error) {
      // A failed availability check must not leave the overlay on the wake
      // hint with no microphone and no explanation.
      if (!_active || !ref.mounted) return;
      state = state.copyWith(
        isActive: true,
        phase: VoiceModePhase.error,
        requiresModels: false,
        isLoopSession: true,
        error: 'Could not check voice mode models: $error',
        micLevel: 0,
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }
    if (!_active || !ref.mounted) return;
    if (!available) {
      state = state.copyWith(
        isActive: true,
        phase: VoiceModePhase.error,
        requiresModels: true,
        isLoopSession: true,
        error: 'Download voice models to use hands-free mode.',
        micLevel: 0,
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }

    if (!_ensureChatTarget()) return;
    if (!_active || !ref.mounted) return;
    ref.read(voiceFeedbackProvider).playConnected();
    await _ensureLoopControllerAndStart();
  }

  Future<void> _startLoopListening() async {
    if (!_active || !ref.mounted) return;
    _loopSession = true;

    if (!await _ensureLoopMicPermission()) return;
    if (!_active || !ref.mounted) return;

    // A retry (orb tap, programmatic startListening) must re-check availability
    // instead of trusting a cached result from before the models were removed.
    final bool available;
    try {
      available = await ref.read(voiceLoopAvailableProvider.future);
    } catch (error) {
      if (!_active || !ref.mounted) return;
      state = state.copyWith(
        isActive: true,
        phase: VoiceModePhase.error,
        requiresModels: false,
        isLoopSession: true,
        error: 'Could not check voice mode models: $error',
        micLevel: 0,
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }
    if (!_active || !ref.mounted) return;
    if (!available) {
      if (_controller != null || _snapshotSubscription != null) {
        await _teardownLoop(releaseTts: false);
      }
      if (!_active || !ref.mounted) return;
      state = state.copyWith(
        isActive: true,
        phase: VoiceModePhase.error,
        requiresModels: true,
        isLoopSession: true,
        error: 'Download voice models to use hands-free mode.',
        micLevel: 0,
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }

    final controller = _controller;
    if (controller != null) {
      if (controller.isRestartableError) {
        // A wake timeout leaves the mic running; re-arm the same controller.
        state = state.copyWith(
          phase: VoiceModePhase.listening,
          clearError: true,
          isLoopSession: true,
          requiresModels: false,
        );
        await controller.interrupt();
        return;
      }
      final phase = controller.snapshot.phase;
      if (phase != VoiceSessionPhase.off && phase != VoiceSessionPhase.error) {
        return;
      }
      await _discardLoopController();
    }

    if (!_ensureChatTarget()) return;
    await _ensureLoopControllerAndStart();
  }

  Future<void> _ensureLoopControllerAndStart() async {
    final attempt = ++_loopAttempt;
    state = state.copyWith(
      isActive: true,
      phase: VoiceModePhase.idle,
      transcript: '',
      response: '',
      micLevel: 0,
      isLoopSession: true,
      requiresModels: false,
      clearError: true,
    );

    final VoiceSessionController controller;
    try {
      controller = await ref.read(voiceSessionControllerProvider.future);
    } catch (error) {
      if (!_isCurrentLoopAttempt(attempt)) return;
      // The provider cached a failed build. Invalidate it so the retry builds
      // a fresh controller and engine instead of reusing the errored future.
      ref.invalidate(voiceSessionControllerProvider);
      state = state.copyWith(
        phase: VoiceModePhase.error,
        error: 'Voice engine unavailable: $error',
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      return;
    }
    if (!_isCurrentLoopAttempt(attempt)) return;

    _controller = controller;
    // Subscribe before start so every phase, including a failed model load,
    // is observed.
    _snapshotSubscription = controller.snapshots.listen(_onLoopSnapshot);
    await _audioErrorSubscription?.cancel();
    _audioErrorSubscription = ref
        .read(voiceAudioSourceProvider)
        .errors
        .listen((error) => _onLoopAudioError(attempt, controller, error));

    ref.read(voiceFeedbackProvider).playListening();
    try {
      await controller.start();
    } catch (error) {
      if (!_isCurrentLoopAttempt(attempt)) return;
      state = state.copyWith(
        phase: VoiceModePhase.error,
        error: 'Could not start voice mode: $error',
      );
      ref.read(voiceFeedbackProvider).playDisconnected();
      await _discardLoopController();
    }
  }

  void _onLoopSnapshot(VoiceSessionSnapshot snapshot) {
    if (!_active || !_loopSession || !ref.mounted) return;
    // Off is teardown, not a state the overlay should render; endSession
    // resets the whole voice state itself.
    if (snapshot.phase == VoiceSessionPhase.off) return;

    state = state.copyWith(
      isActive: true,
      phase: _phaseForSnapshot(snapshot.phase),
      transcript: snapshot.transcript,
      response: snapshot.reply,
      isMuted: snapshot.isMuted,
      error: snapshot.error,
      clearError: snapshot.error == null,
      requiresModels: false,
      micLevel: 0,
    );

    if (snapshot.phase == VoiceSessionPhase.error) {
      ref.read(voiceFeedbackProvider).playDisconnected();
      final controller = _controller;
      if (controller != null && !controller.isRestartableError) {
        // A terminal failure cannot be re-armed. Drop it now so the retry
        // builds a fresh controller and engine; the error stays on screen.
        unawaited(_discardLoopController());
      }
    }
  }

  void _onLoopAudioError(
    int attempt,
    VoiceSessionController controller,
    Object error,
  ) {
    // A native error can arrive after the controller was discarded and a new
    // attempt started. Only the attempt/controller that owns this subscription
    // may fail the session.
    if (attempt != _loopAttempt || !identical(_controller, controller)) return;
    if (!_active || !_loopSession || !ref.mounted) return;
    Log.error('Voice loop microphone error: $error');
    state = state.copyWith(
      phase: VoiceModePhase.error,
      error: 'Microphone unavailable. Stop and try again.',
      micLevel: 0,
    );
    ref.read(voiceFeedbackProvider).playDisconnected();
    unawaited(_discardLoopController());
  }

  VoiceModePhase _phaseForSnapshot(VoiceSessionPhase phase) {
    switch (phase) {
      case VoiceSessionPhase.armed:
        return VoiceModePhase.idle;
      case VoiceSessionPhase.capturing:
        return VoiceModePhase.listening;
      case VoiceSessionPhase.thinking:
        return VoiceModePhase.processing;
      case VoiceSessionPhase.speaking:
        return VoiceModePhase.speaking;
      case VoiceSessionPhase.error:
        return VoiceModePhase.error;
      case VoiceSessionPhase.off:
        return VoiceModePhase.idle;
    }
  }

  /// Stops and drops the current controller so the next start builds both a
  /// fresh controller and a fresh engine through [voiceSessionControllerProvider].
  Future<void> _discardLoopController() async {
    final controller = _controller;
    _controller = null;
    _loopAttempt++;
    await _snapshotSubscription?.cancel();
    _snapshotSubscription = null;
    await _audioErrorSubscription?.cancel();
    _audioErrorSubscription = null;
    try {
      await controller?.stop();
    } catch (error) {
      Log.warning('Voice loop controller stop failed: $error');
    }
    if (ref.mounted) {
      // The provider disposes the controller and then its engine.
      ref.invalidate(voiceSessionControllerProvider);
    }
  }

  /// Ends the loop, releases its subscriptions, TTS and the mic-owned engine.
  Future<void> _teardownLoop({bool releaseTts = true}) async {
    _loopAttempt++;
    final controller = _controller;
    _controller = null;
    await _snapshotSubscription?.cancel();
    _snapshotSubscription = null;
    await _audioErrorSubscription?.cancel();
    _audioErrorSubscription = null;

    try {
      await controller?.stop();
    } catch (error) {
      Log.warning('Voice loop stop failed: $error');
    }
    if (ref.mounted) {
      // The provider disposes the controller and then its engine.
      ref.invalidate(voiceSessionControllerProvider);
    }

    if (releaseTts) {
      try {
        if (ref.mounted) {
          await ref.read(ttsProvider.notifier).stop();
        }
      } catch (error) {
        Log.error('Voice mode TTS stop error: $error');
      }
    }
  }

  bool _isCurrentLoopAttempt(int attempt) {
    return _active && _loopSession && ref.mounted && attempt == _loopAttempt;
  }

  // ──────────────────────────────────────────────────────
  // Internal helpers
  // ──────────────────────────────────────────────────────

  /// True when the model picked for this session accepts image input.
  bool _activeModelSupportsVision() {
    return ref.read(activeChatTargetProvider).selectedModel?.supportsVision ??
        false;
  }

  void _deleteAssistantScreenshot() {
    final path = _assistantScreenshotPath;
    _assistantScreenshotPath = null;
    if (path == null) return;
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } catch (e) {
      Log.error('Assistant screenshot cleanup failed: $e');
    }
  }

  bool _ensureChatTarget() {
    final target = ref.read(activeChatTargetProvider);
    if (target.isReady) return true;

    _isSendingTranscript = false;
    state = state.copyWith(
      isActive: true,
      phase: VoiceModePhase.error,
      error: target.server == null
          ? 'No server connected'
          : modelSelectionRequiredMessage,
      micLevel: 0,
    );
    return false;
  }

  bool _isCurrentListenAttempt(int attempt) {
    return _active && ref.mounted && attempt == _listenAttempt;
  }
}
