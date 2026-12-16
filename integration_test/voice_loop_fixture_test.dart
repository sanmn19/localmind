import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:localmind/features/voice_mode/data/voice_chat_gateway.dart';
import 'package:localmind/features/voice_mode/data/voice_engine.dart';
import 'package:localmind/features/voice_mode/data/voice_engine_config.dart';
import 'package:localmind/features/voice_mode/data/voice_model_catalog.dart';
import 'package:localmind/features/voice_mode/data/voice_model_downloader.dart';
import 'package:localmind/features/voice_mode/data/voice_speech_output.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_controller.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';

/// Runs one complete wake -> transcript -> reply -> armed loop from committed
/// WAVs, with the real sherpa-onnx engine and fake chat/TTS boundaries.
///
/// Android only: the engine resolves its native library through the plugin and
/// the model directories come from `path_provider`, neither of which exists on
/// the host test runner. Run it on the emulator or a phone with all three
/// models installed:
///
/// ```bash
/// adb push test/fixtures/voice/hey_localmind.wav \
///   /sdcard/Android/data/pro.momin.localmind/files/voice_fixtures/
/// adb push test/fixtures/voice/weather_question.wav \
///   /sdcard/Android/data/pro.momin.localmind/files/voice_fixtures/
/// fvm flutter test integration_test/voice_loop_fixture_test.dart \
///   --dart-define=VOICE_FIXTURES=/sdcard/Android/data/pro.momin.localmind/files/voice_fixtures/hey_localmind.wav,/sdcard/Android/data/pro.momin.localmind/files/voice_fixtures/weather_question.wav
/// ```
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final skipReason = _registrationSkipReason();
  if (skipReason != null) {
    debugPrint('Skipping voice fixture loop: $skipReason');
  }

  testWidgets(
    'fixtures drive wake -> transcript -> spoken reply -> armed',
    (tester) async {
      final missing = <String>[];
      final downloader = VoiceModelDownloader();
      for (final id in VoiceModelId.values) {
        if (!await downloader.isInstalled(id)) {
          missing.add(id.name);
        }
      }
      if (missing.isNotEmpty) {
        markTestSkipped(
          'Voice models are not installed (${missing.join(', ')}). '
          'Download all three from the Voice models screen, then rerun.',
        );
        return;
      }

      final chat = _FakeChatGateway();
      final speech = _RecordingSpeechOutput();
      SherpaVoiceEngine? engine;

      final container = ProviderContainer(
        overrides: [
          voiceChatGatewayProvider.overrideWithValue(chat),
          voiceSpeechOutputProvider.overrideWithValue(speech),
          voiceEngineFactoryProvider.overrideWithValue((paths, wakeMode) {
            final created = SherpaVoiceEngine(
              config: VoiceEngineConfig(paths: paths, wakeMode: wakeMode),
            );
            engine = created;
            return created;
          }),
        ],
      );

      VoiceSessionController? controller;
      addTearDown(() async {
        await controller?.dispose();
        await engine?.dispose();
        container.dispose();
      });

      // The provider resolves the models + keywords and swaps in the fixture
      // audio source because VOICE_FIXTURES is set.
      final loop = await container.read(voiceSessionControllerProvider.future);
      controller = loop;

      final snapshots = <VoiceSessionSnapshot>[];
      final finished = Completer<void>();
      var heardWeather = false;
      var heardReply = false;
      var spokeReply = false;

      final subscription = loop.snapshots.listen((snapshot) {
        snapshots.add(snapshot);
        if (snapshot.transcript.toLowerCase().contains('weather')) {
          heardWeather = true;
        }
        if (snapshot.reply.toLowerCase().contains('sunny')) {
          heardReply = true;
        }
        if (snapshot.phase == VoiceSessionPhase.speaking) {
          spokeReply = true;
        }

        if (finished.isCompleted) return;
        if (snapshot.phase == VoiceSessionPhase.error) {
          finished.completeError(
            StateError('Voice session failed: ${snapshot.error}'),
          );
          return;
        }
        if (heardWeather &&
            heardReply &&
            spokeReply &&
            snapshot.phase == VoiceSessionPhase.armed) {
          finished.complete();
        }
      });
      addTearDown(subscription.cancel);

      await loop.start();
      await finished.future.timeout(const Duration(seconds: 90));

      expect(
        heardWeather,
        isTrue,
        reason: 'no final transcript with "weather"',
      );
      expect(
        heardReply,
        isTrue,
        reason: 'no non-empty reply containing "sunny"',
      );
      expect(spokeReply, isTrue, reason: 'the reply was never spoken');
      expect(
        snapshots.where(
          (snapshot) => snapshot.phase == VoiceSessionPhase.error,
        ),
        isEmpty,
        reason: 'the session ended in an error',
      );
      expect(loop.snapshot.phase, VoiceSessionPhase.armed);
      expect(chat.sentTexts, hasLength(1));
      expect(chat.sentTexts.single.toLowerCase(), contains('weather'));
      expect(
        chat.sentTexts.single.toLowerCase(),
        isNot(contains('local')),
        reason: 'the wake strip must keep wake tokens out of the sent turn',
      );
      expect(speech.spoken, isNotEmpty);
      expect(
        speech.spoken.every((text) => text.toLowerCase().contains('sunny')),
        isTrue,
        reason: 'spoken text was ${speech.spoken}',
      );
    },
    skip: skipReason != null,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

String? _registrationSkipReason() {
  if (!Platform.isAndroid) {
    return 'Android-only: the engine needs the plugin native library and '
        'on-device model paths.';
  }
  if (voiceFixturesDefine.trim().isEmpty) {
    return 'Set --dart-define=VOICE_FIXTURES=<wav paths> to replay fixtures.';
  }
  return null;
}

class _FakeChatGateway implements VoiceChatGateway {
  final sentTexts = <String>[];

  @override
  Stream<String> send(String text) async* {
    sentTexts.add(text);
    yield 'It is sunny.';
  }

  @override
  Future<void> cancel() async {}
}

class _RecordingSpeechOutput implements VoiceSpeechOutput {
  final spoken = <String>[];

  @override
  Future<void> speakAndWait(String text) async {
    spoken.add(text);
  }

  @override
  Future<void> stop() async {}
}
