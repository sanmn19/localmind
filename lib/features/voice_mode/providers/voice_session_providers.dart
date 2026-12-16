import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../../core/logger/app_logger.dart';
import '../../../core/services/mic_permission_service.dart';
import '../../chat/data/models/message.dart';
import '../../chat/providers/chat_notifier.dart';
import '../../tts/providers/tts_providers.dart';
import '../data/fixture_voice_audio_source.dart';
import '../data/mic_voice_audio_source.dart';
import '../data/tts_voice_speech_output.dart';
import '../data/voice_audio_source.dart';
import '../data/voice_chat_gateway.dart';
import '../data/voice_engine.dart';
import '../data/voice_engine_config.dart';
import '../data/voice_model_catalog.dart';
import '../data/voice_model_downloader.dart';
import '../data/voice_model_paths.dart';
import '../data/voice_speech_output.dart';
import '../data/voice_wake_word.dart';
import 'voice_session_controller.dart';

/// The bundled wake-phrase keywords the keyword spotter opens natively.
const voiceKeywordsAsset = 'assets/voice/keywords.txt';

// The pinned model files. The catalog verifies these exact names on install,
// so a read path can name them without another directory listing.
const _vadFile = 'silero_vad.onnx';
const _asrEncoderFile = 'encoder-epoch-99-avg-1.int8.onnx';
const _asrDecoderFile = 'decoder-epoch-99-avg-1.int8.onnx';
const _asrJoinerFile = 'joiner-epoch-99-avg-1.int8.onnx';
const _asrTokensFile = 'tokens.txt';
const _kwsEncoderFile = 'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx';
const _kwsDecoderFile = 'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx';
const _kwsJoinerFile = 'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx';
const _kwsTokensFile = 'tokens.txt';
const _kwsBpeFile = 'bpe.model';

/// Installs and verifies the on-device voice models.
final voiceModelDownloaderProvider = Provider<VoiceModelDownloader>((ref) {
  return VoiceModelDownloader();
});

/// Whether this platform runs the local voice loop.
///
/// Only Android ships the native 16 kHz capture bridge and the loop UI today;
/// iOS and macOS keep the platform speech-recognition path. Tests override this
/// to exercise the Android routing on the host.
final voiceLoopSupportedProvider = Provider<bool>((ref) => Platform.isAndroid);

/// Reads and requests the RECORD_AUDIO runtime permission for the loop.
///
/// The native capture bridge dies with a platform exception when the runtime
/// grant is missing, so the notifier checks this before building a controller.
/// Injected so tests can deny the permission without a device.
final voiceMicPermissionProvider = Provider<MicPermissionClient>((ref) {
  return const MicPermissionClientImpl();
});

/// True only when the loop can run: Android plus every local model installed.
///
/// Text-to-speech is deliberately absent: voice mode uses the TTS engine the
/// user already configured, so its model is not a loop prerequisite.
final voiceLoopAvailableProvider = FutureProvider<bool>((ref) async {
  if (!ref.watch(voiceLoopSupportedProvider)) return false;
  final downloader = ref.watch(voiceModelDownloaderProvider);
  for (final id in VoiceModelId.values) {
    if (!await downloader.isInstalled(id)) return false;
  }
  return true;
});

/// How many runs of the session are used to detect the wake phrase.
final voiceWakeModeProvider = Provider<VoiceWakeMode>(
  (ref) => defaultVoiceWakeMode,
);

/// Path of the keywords file the native keyword spotter opens.
///
/// The Flutter asset bundle has no readable path, so the bundled keywords are
/// copied into application support on first use. The copy is small and refreshed
/// whenever the asset changes.
final voiceKeywordFilePathProvider = FutureProvider<String>((ref) async {
  final downloader = ref.watch(voiceModelDownloaderProvider);
  final keywordSpotterDir = await downloader.modelDir(
    VoiceModelId.keywordSpotter,
  );
  final file = File(p.join(keywordSpotterDir.parent.path, 'keywords.txt'));
  final data = await rootBundle.load(voiceKeywordsAsset);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    flush: true,
  );
  return file.path;
});

/// Absolute paths of the three installed model sets plus the copied keywords.
final voiceModelPathsProvider = FutureProvider<VoiceModelPaths>((ref) async {
  final downloader = ref.watch(voiceModelDownloaderProvider);
  final keywords = await ref.watch(voiceKeywordFilePathProvider.future);

  final vadDir = await downloader.modelDir(VoiceModelId.vad);
  final asrDir = await downloader.modelDir(VoiceModelId.streamingAsr);
  final kwsDir = await downloader.modelDir(VoiceModelId.keywordSpotter);

  return VoiceModelPaths(
    vad: p.join(vadDir.path, _vadFile),
    asrEncoder: p.join(asrDir.path, _asrEncoderFile),
    asrDecoder: p.join(asrDir.path, _asrDecoderFile),
    asrJoiner: p.join(asrDir.path, _asrJoinerFile),
    asrTokens: p.join(asrDir.path, _asrTokensFile),
    kwsEncoder: p.join(kwsDir.path, _kwsEncoderFile),
    kwsDecoder: p.join(kwsDir.path, _kwsDecoderFile),
    kwsJoiner: p.join(kwsDir.path, _kwsJoinerFile),
    kwsTokens: p.join(kwsDir.path, _kwsTokensFile),
    kwsBpe: p.join(kwsDir.path, _kwsBpeFile),
    keywords: keywords,
  );
});

/// The concrete capture source, kept outside the controller so the notifier can
/// subscribe to native capture failures, which the [VoiceAudioSource] interface
/// does not expose.
final voiceAudioSourceProvider = Provider<MicVoiceAudioSource>((ref) {
  return MicVoiceAudioSource();
});

/// Comma-separated WAV fixtures supplied with
/// `--dart-define=VOICE_FIXTURES=hey_localmind.wav,weather_question.wav`.
///
/// Empty in every normal build; the fixture path is an explicit opt-in for
/// emulator verification.
const voiceFixturesDefine = String.fromEnvironment('VOICE_FIXTURES');

/// Where committed WAV fixtures live, relative to the repository root.
const voiceFixtureDirectory = 'test/fixtures/voice';

/// Resolves [define] entries to absolute, existing fixture files.
///
/// [define] is a build-time `--dart-define`, trusted the same way as any other
/// compile-time code. Do not feed it runtime or user-controlled input.
///
/// An entry may be an absolute path (an `adb push`ed file on the emulator) or a
/// file name under [voiceFixtureDirectory]. A missing entry is a configuration
/// error, so it throws with the path that was tried rather than failing later
/// inside the audio source.
List<String> resolveVoiceFixturePaths(String define) {
  final paths = <String>[];
  for (final raw in define.split(',')) {
    final entry = raw.trim();
    if (entry.isEmpty) continue;

    final direct = File(entry);
    final candidate = direct.existsSync()
        ? direct
        : File(p.join(voiceFixtureDirectory, entry));
    final resolved = p.absolute(candidate.path);
    if (!candidate.existsSync()) {
      throw StateError(
        'VOICE_FIXTURES entry "$entry" was not found. On Android pass the '
        'absolute path of the WAV pushed to the device, for example '
        '/sdcard/Android/data/<applicationId>/files/voice_fixtures/'
        'hey_localmind.wav. On the host, place the file at $resolved.',
      );
    }
    paths.add(resolved);
  }
  if (paths.isEmpty) {
    throw StateError(
      'VOICE_FIXTURES is set but names no WAV fixtures. Expected a '
      'comma-separated list such as '
      'hey_localmind.wav,weather_question.wav.',
    );
  }
  return paths;
}

/// Returns fixture paths when the loop should replay them, or `null` for the
/// microphone.
///
/// Split out so tests can cover the Android/empty-define gating on the host,
/// where [Platform.isAndroid] is false.
List<String>? resolveVoiceFixtureOverride({
  required bool isAndroid,
  required String define,
}) {
  if (!isAndroid) return null;
  if (define.trim().isEmpty) return null;
  return resolveVoiceFixturePaths(define);
}

/// Fixture audio override, active only on Android with a non-empty define.
///
/// Null keeps the microphone path untouched, which is every production build.
final voiceFixturePathsProvider = Provider<List<String>?>(
  (ref) => resolveVoiceFixtureOverride(
    isAndroid: Platform.isAndroid,
    define: voiceFixturesDefine,
  ),
);

/// Bridges a voice turn to the app's chat notifier.
final voiceChatGatewayProvider = Provider<VoiceChatGateway>((ref) {
  return ChatVoiceGateway(ref);
});

/// Bridges spoken replies to the app's TTS notifier.
final voiceSpeechOutputProvider = Provider<VoiceSpeechOutput>((ref) {
  return TtsVoiceSpeechOutput(
    speak: (text) async {
      await ref.read(ttsProvider.notifier).speak(text);
    },
    stopPlayback: () async {
      await ref.read(ttsProvider.notifier).stop();
    },
    isSpeaking: () => ref.read(ttsProvider).isSpeaking,
  );
});

/// Builds the session controller from already-resolved dependencies.
///
/// Exposed so the provider and any retry path create the controller the same
/// way. The caller owns the audio source, engine and controller lifetimes.
VoiceSessionController buildVoiceSessionController({
  required VoiceAudioSource audio,
  required VoiceEngine engine,
  required VoiceChatGateway chat,
  required VoiceSpeechOutput speech,
  Duration wakeTimeout = const Duration(seconds: 8),
}) {
  return VoiceSessionController(
    audio: audio,
    engine: engine,
    chat: chat,
    speech: speech,
    wakeTimeout: wakeTimeout,
  );
}

/// Creates the native engine for the session controller.
///
/// A provider rather than a direct constructor call so tests can inject a fake
/// engine and observe that the controller is disposed before the engine.
typedef VoiceEngineFactory =
    VoiceEngine Function(VoiceModelPaths paths, VoiceWakeMode wakeMode);

final voiceEngineFactoryProvider = Provider<VoiceEngineFactory>((ref) {
  return (paths, wakeMode) => SherpaVoiceEngine(
    config: VoiceEngineConfig(paths: paths, wakeMode: wakeMode),
  );
});

/// Creates the controller from the resolved audio source, engine, chat and
/// speech adapters. Overridable so tests can record the controller's disposal.
typedef VoiceSessionControllerBuilder =
    VoiceSessionController Function({
      required VoiceAudioSource audio,
      required VoiceEngine engine,
      required VoiceChatGateway chat,
      required VoiceSpeechOutput speech,
    });

final voiceSessionControllerFactoryProvider =
    Provider<VoiceSessionControllerBuilder>(
      (ref) => buildVoiceSessionController,
    );

/// The hands-free session controller. Nothing starts on read; the voice-mode
/// notifier calls [VoiceSessionController.start].
///
/// The provider owns the controller and its engine. A terminal failure or an
/// invalidated model set disposes the controller first, then the engine, so a
/// retry always starts from a fresh engine.
final voiceSessionControllerProvider = FutureProvider<VoiceSessionController>((
  ref,
) async {
  final paths = await ref.watch(voiceModelPathsProvider.future);
  final wakeMode = ref.watch(voiceWakeModeProvider);
  final fixturePaths = ref.watch(voiceFixturePathsProvider);
  // In fixture mode the real microphone source is not watched here and never
  // started. The voice-mode notifier still reads voiceAudioSourceProvider for
  // its native error stream; constructing that dormant MicVoiceAudioSource is
  // intentional and harmless because it touches no platform channel until
  // start(). Fixture WAVs need a trailing silence so the VAD/endpointer closes
  // the final utterance before the wake timeout fires.
  final VoiceAudioSource audio = fixturePaths == null
      ? ref.watch(voiceAudioSourceProvider)
      : FixtureVoiceAudioSource(
          fixturePaths,
          realTime: true,
          tailSilence: const Duration(seconds: 2),
        );
  final engine = ref.watch(voiceEngineFactoryProvider)(paths, wakeMode);

  final controller = ref.watch(voiceSessionControllerFactoryProvider)(
    audio: audio,
    engine: engine,
    chat: ref.watch(voiceChatGatewayProvider),
    speech: ref.watch(voiceSpeechOutputProvider),
  );

  ref.onDispose(() async {
    await controller.dispose();
    await engine.dispose();
  });

  return controller;
});

/// Adapts [chatProvider] to the turn stream the session controller consumes.
///
/// A chat turn can span several assistant messages: a tool round finalises one
/// message and the follow-up answer arrives on a new one. The gateway therefore
/// diffs each message by id and emitted length, so preamble text and the final
/// answer are both spoken exactly once, in order.
class ChatVoiceGateway implements VoiceChatGateway {
  ChatVoiceGateway(this._ref);

  final Ref _ref;

  StreamController<String>? _output;
  ProviderSubscription<ChatState>? _subscription;
  final Map<String, int> _emittedChars = {};
  bool _sendStarted = false;
  bool _cancelled = false;
  String? _baselineError;
  var _generation = 0;

  @override
  Stream<String> send(String text) {
    _detach();
    final output = StreamController<String>();
    _output = output;
    _sendStarted = false;
    _cancelled = false;
    _emittedChars.clear();
    _baselineError = _ref.read(chatProvider).errorMessage;
    final generation = ++_generation;

    _subscription = _ref.listen<ChatState>(chatProvider, (previous, next) {
      if (generation != _generation || _cancelled) return;
      _onState(output, next);
    });

    unawaited(_send(generation, text, output));
    return output.stream;
  }

  Future<void> _send(
    int generation,
    String text,
    StreamController<String> output,
  ) async {
    try {
      await _ref.read(chatProvider.notifier).sendMessage(text);
    } catch (error) {
      if (generation == _generation && !_cancelled) {
        if (!output.isClosed) output.addError(error);
        await _close(output);
      }
      return;
    }
    if (generation != _generation || _cancelled) return;

    // sendMessage returns once the stream has been registered. If it never
    // entered streaming it refused the turn (no server, model or service);
    // complete with that error instead of leaving the session thinking forever.
    if (!_sendStarted) {
      final message =
          _ref.read(chatProvider).errorMessage ?? 'Voice turn failed to start';
      if (!output.isClosed) output.addError(StateError(message));
      await _close(output);
    }
  }

  void _onState(StreamController<String> output, ChatState state) {
    if (state.isStreaming) _sendStarted = true;

    // The finalised message replaces the streaming snapshot, but the chat
    // notifier can cancel its UI timer before the last tokens landed in
    // `streamingMessage`. Reconcile every message this turn has already seen by
    // id against `allMessages`/`messages` so the tail is still spoken exactly
    // once. Reconcile before the live snapshot so a tool-round tail lands
    // before the next continuation message's first token.
    if (_emittedChars.isNotEmpty) {
      for (final id in _emittedChars.keys.toList(growable: false)) {
        final finalised = _findMessage(state, id);
        if (finalised != null) _emitSuffix(output, finalised);
      }
    }

    final streaming = state.streamingMessage;
    if (streaming != null) {
      _emittedChars.putIfAbsent(streaming.id, () => 0);
      _emitSuffix(output, streaming);
    }

    if (!_sendStarted || state.isStreaming) return;

    final error = state.errorMessage;
    if (error != null && error != _baselineError && !output.isClosed) {
      output.addError(StateError(error));
    }
    unawaited(_close(output));
  }

  void _emitSuffix(StreamController<String> output, Message message) {
    final emitted = _emittedChars[message.id] ?? 0;
    final content = message.content;
    if (content.length <= emitted) return;
    _emittedChars[message.id] = content.length;
    final delta = content.substring(emitted);
    if (delta.isNotEmpty && !output.isClosed) output.add(delta);
  }

  Message? _findMessage(ChatState state, String id) {
    for (final message in state.allMessages) {
      if (message.id == id) return message;
    }
    for (final message in state.messages) {
      if (message.id == id) return message;
    }
    return null;
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    _generation++;
    _detach();
    try {
      await _ref.read(chatProvider.notifier).cancelStream();
    } catch (error) {
      Log.warning('Voice chat cancel failed: $error');
    }
  }

  void _detach() {
    _subscription?.close();
    _subscription = null;
    final output = _output;
    _output = null;
    if (output != null && !output.isClosed) {
      unawaited(output.close());
    }
  }

  Future<void> _close(StreamController<String> output) async {
    if (identical(_output, output)) {
      _subscription?.close();
      _subscription = null;
      _output = null;
    }
    if (!output.isClosed) await output.close();
  }
}
