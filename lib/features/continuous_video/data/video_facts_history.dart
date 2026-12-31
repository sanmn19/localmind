import 'dart:convert';
import 'dart:io';

import 'models/video_fact.dart';

const String continuousVideoFactsFileName = 'continuous_video_facts.jsonl';

/// Append-only JSONL history of accepted continuous-video facts.
class VideoFactsHistory {
  VideoFactsHistory({
    required Future<Directory> Function() directoryProvider,
    // The named parameter stays public; the field stays private.
    // ignore: prefer_initializing_formals
  }) : _directoryProvider = directoryProvider;

  final Future<Directory> Function() _directoryProvider;

  Future<void> append(VideoFact fact) async {
    final directory = await _directoryProvider();
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final file = File(
      '${directory.path}${Platform.pathSeparator}$continuousVideoFactsFileName',
    );
    await file.writeAsString(
      '${jsonEncode(fact.toJson())}\n',
      mode: FileMode.append,
      flush: true,
    );
  }
}
