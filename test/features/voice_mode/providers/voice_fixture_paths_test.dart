import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_providers.dart';
import 'package:path/path.dart' as p;

void main() {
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
