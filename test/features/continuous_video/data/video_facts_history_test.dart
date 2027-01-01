import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/data/models/video_fact.dart';
import 'package:localmind/features/continuous_video/data/video_facts_history.dart';

void main() {
  test('appends one JSON line per fact and round-trips tap metadata', () async {
    final dir = await Directory.systemTemp.createTemp('cv_facts_test');
    addTearDown(() => dir.delete(recursive: true));
    final history = VideoFactsHistory(directoryProvider: () async => dir);
    final first = VideoFact(
      capturedAt: DateTime.utc(2026, 12, 31, 15),
      caption: 'A croissant is about 230 kcal.',
      languageCode: 'en',
      serverId: 's1',
      modelId: 'vision',
      source: VideoFactSource.auto,
    );
    final second = VideoFact(
      capturedAt: DateTime.utc(2026, 12, 31, 15, 1),
      caption: 'The almond croissant on the left is about 310 kcal.',
      languageCode: 'en',
      serverId: 's1',
      modelId: 'vision',
      source: VideoFactSource.tap,
      intent: 'identify the item nearest the tap',
      tapX: 0.25,
      tapY: 0.75,
    );

    await history.append(first);
    await history.append(second);

    final file = File(
      '${dir.path}${Platform.pathSeparator}$continuousVideoFactsFileName',
    );
    final lines = await file.readAsLines();
    expect(lines, hasLength(2));
    final decoded = jsonDecode(lines.first) as Map<String, dynamic>;
    expect(decoded['caption'], 'A croissant is about 230 kcal.');
    expect(decoded['source'], 'auto');
    final tapDecoded = jsonDecode(lines.last) as Map<String, dynamic>;
    expect(tapDecoded['source'], 'tap');
    expect(tapDecoded['intent'], 'identify the item nearest the tap');
    expect(tapDecoded['tapX'], 0.25);
    final restored = VideoFact.fromJson(tapDecoded)!;
    expect(restored.caption, second.caption);
    expect(restored.intent, 'identify the item nearest the tap');

    final legacy = Map<String, dynamic>.from(tapDecoded)..remove('intent');
    expect(VideoFact.fromJson(legacy)!.intent, isNull);
  });
}
