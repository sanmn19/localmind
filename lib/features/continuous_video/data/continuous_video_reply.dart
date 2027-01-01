import 'continuous_video_prompt.dart';

/// The model's free-form, frame-derived intent and the answer it produced.
class ContinuousVideoReply {
  const ContinuousVideoReply({this.intent, required this.answer});

  /// Derived from the frame contents; null when a model returns plain text.
  final String? intent;
  final String answer;
}

final RegExp _answerMarker = RegExp(
  r'(?:^|\n)[ \t]*(?:[-*+•]\s*)?(?:#{1,6}\s*)?(?:>\s*)?'
  r'[*_`~]*ANSWER[*_`~]*[ \t]*[:：][ \t]*[*_`~]*',
  caseSensitive: false,
);

final RegExp _intentMarker = RegExp(
  r'(?:^|\n)[ \t]*(?:[-*+•]\s*)?(?:#{1,6}\s*)?(?:>\s*)?'
  r'[*_`~]*INTENT[*_`~]*[ \t]*[:：][ \t]*[*_`~]*',
  caseSensitive: false,
);

/// Parses the optional `INTENT:` / `ANSWER:` fields. Plain captions (no
/// fields) are returned as the answer with a null intent so smaller models
/// still work.
ContinuousVideoReply parseContinuousVideoReply(String raw) {
  final cleaned = stripContinuousVideoThinkBlocks(raw)
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(RegExp(r'```[^\n]*\n?'), '\n')
      .replaceAll('```', '')
      .trim();

  final answerMatch = _answerMarker.firstMatch(cleaned);
  final intentMatch = _intentMarker.firstMatch(cleaned);

  if (answerMatch != null) {
    final answer = cleaned.substring(answerMatch.end).trim();
    String? intent;
    if (intentMatch != null && intentMatch.start < answerMatch.start) {
      intent = _cleanIntent(
        cleaned.substring(intentMatch.end, answerMatch.start),
      );
    } else if (intentMatch != null) {
      final lineEnd = cleaned.indexOf('\n', intentMatch.end);
      intent = _cleanIntent(
        cleaned.substring(
          intentMatch.end,
          lineEnd == -1 ? cleaned.length : lineEnd,
        ),
      );
    }
    return ContinuousVideoReply(intent: intent, answer: answer);
  }

  if (intentMatch != null) {
    final lineEnd = cleaned.indexOf('\n', intentMatch.end);
    final intentEnd = lineEnd == -1 ? cleaned.length : lineEnd;
    final intent = _cleanIntent(cleaned.substring(intentMatch.end, intentEnd));
    final before = cleaned.substring(0, intentMatch.start);
    final after = lineEnd == -1 ? '' : cleaned.substring(lineEnd + 1);
    return ContinuousVideoReply(
      intent: intent,
      answer: '$before\n$after'.trim(),
    );
  }

  return ContinuousVideoReply(answer: cleaned);
}

String? _cleanIntent(String value) {
  var intent = value
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp('^[*_`~"\'“”‘’]+|[*_`~"\'“”‘’]+\$'), '')
      .trim();
  if (intent.length > 160) {
    intent = '${intent.substring(0, 159).trimRight()}…';
  }
  return intent.isEmpty ? null : intent;
}
