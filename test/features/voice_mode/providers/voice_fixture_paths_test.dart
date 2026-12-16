import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';
import 'package:path/path.dart' as p;

void main() {
  test('provider stays off the mic path on the host', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(voiceFixturePathsProvider), isNull);
  });

  test('override is off when fixtures are not requested', () {
    expect(resolveVoiceFixtureOverride(isAndroid: true, define: ''), isNull);
    expect(resolveVoiceFixtureOverride(isAndroid: true, define: '   '), isNull);
  });

  test('override is off on non-Android platforms even with a define', () {
    expect(
      resolveVoiceFixtureOverride(
        isAndroid: false,
        define: 'hey_localmind.wav',
      ),
      isNull,
    );
  });

  test('override resolves the define on Android', () {
    final paths = resolveVoiceFixtureOverride(
      isAndroid: true,
      define: 'hey_localmind.wav',
    );

    expect(paths, hasLength(1));
    expect(File(paths!.single).existsSync(), isTrue);
  });

  test('resolves committed fixture names relative to the repo root', () {
    final paths = resolveVoiceFixturePaths(
      'hey_localmind.wav, weather_question.wav',
    );

    expect(paths, hasLength(2));
    expect(p.isAbsolute(paths.first), isTrue);
    expect(p.basename(paths.first), 'hey_localmind.wav');
    expect(File(paths.first).existsSync(), isTrue);
    expect(p.basename(paths.last), 'weather_question.wav');
    expect(File(paths.last).existsSync(), isTrue);
  });

  test('keeps an existing absolute path unchanged', () {
    final temp = Directory.systemTemp.createTempSync('voice_fixtures_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final file = File(p.join(temp.path, 'custom.wav'))..writeAsBytesSync([]);

    final paths = resolveVoiceFixturePaths(file.path);

    expect(paths, [p.absolute(file.path)]);
  });

  test('reports the resolved path for a missing fixture', () {
    expect(
      () => resolveVoiceFixturePaths('missing_fixture.wav'),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          allOf(
            contains('missing_fixture.wav'),
            contains(
              p.absolute(p.join(voiceFixtureDirectory, 'missing_fixture.wav')),
            ),
          ),
        ),
      ),
    );
  });

  test('rejects a define with no entries', () {
    expect(
      () => resolveVoiceFixturePaths(' , '),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('names no WAV fixtures'),
        ),
      ),
    );
  });
}
