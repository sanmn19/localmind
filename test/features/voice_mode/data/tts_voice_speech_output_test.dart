import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/tts_voice_speech_output.dart';

void main() {
  group('TtsVoiceSpeechOutput', () {
    test('speaks and completes when playback ends', () async {
      final spoken = <String>[];
      final states = <bool>[true, true, false];
      var stateIndex = 0;
      final output = TtsVoiceSpeechOutput(
        speak: (text) async => spoken.add(text),
        stopPlayback: () async {},
        isSpeaking: () => states[stateIndex++],
        poll: const Duration(milliseconds: 5),
      );

      await output.speakAndWait('Hello there.');

      expect(spoken, ['Hello there.']);
      expect(stateIndex, 3);
    });

    test('does not speak an empty string', () async {
      var speakCalls = 0;
      var isSpeakingCalls = 0;
      final output = TtsVoiceSpeechOutput(
        speak: (text) async => speakCalls++,
        stopPlayback: () async {},
        isSpeaking: () {
          isSpeakingCalls++;
          return false;
        },
      );

      await output.speakAndWait('');

      expect(speakCalls, 0);
      expect(isSpeakingCalls, 0);
    });

    test('throws TimeoutException when playback never ends', () async {
      var speakCalls = 0;
      final output = TtsVoiceSpeechOutput(
        speak: (text) async => speakCalls++,
        stopPlayback: () async {},
        isSpeaking: () => true,
        poll: const Duration(milliseconds: 10),
        timeout: const Duration(milliseconds: 200),
      );

      await expectLater(
        output.speakAndWait('Hello.'),
        throwsA(isA<TimeoutException>()),
      );
      expect(speakCalls, 1);
    });

    test('stop resolves a waiting speakAndWait and stops playback', () async {
      var stopCalls = 0;
      final output = TtsVoiceSpeechOutput(
        speak: (text) async {},
        stopPlayback: () async => stopCalls++,
        isSpeaking: () => true,
        poll: const Duration(milliseconds: 10),
        timeout: const Duration(seconds: 5),
      );

      final wait = output.speakAndWait('Hello.');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      await output.stop();

      await expectLater(wait, completes);
      expect(stopCalls, 1);
    });

    test('a later sentence still speaks after stop', () async {
      final spoken = <String>[];
      final output = TtsVoiceSpeechOutput(
        speak: (text) async => spoken.add(text),
        stopPlayback: () async {},
        isSpeaking: () => false,
      );

      await output.stop();
      await output.speakAndWait('Again.');

      expect(spoken, ['Again.']);
    });
  });
}
