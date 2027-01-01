import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_reply.dart';

void main() {
  test('parses intent and answer from the structured reply', () {
    final reply = parseContinuousVideoReply(
      'INTENT: translate a Spanish menu for an English speaker\n'
      'ANSWER: The grilled fish is sea bass with garlic and olive oil.',
    );
    expect(reply.intent, 'translate a Spanish menu for an English speaker');
    expect(
      reply.answer,
      'The grilled fish is sea bass with garlic and olive oil.',
    );
  });

  test('tolerates markdown, bold labels, and multiline answers', () {
    final reply = parseContinuousVideoReply(
      '**INTENT:** estimate calories for a pastry\n'
      '**ANSWER:** A medium croissant is about 230 kcal.\n'
      'It costs 3 euros.',
    );
    expect(reply.intent, 'estimate calories for a pastry');
    expect(reply.answer, contains('A medium croissant is about 230 kcal.'));
    expect(reply.answer, contains('It costs 3 euros.'));
  });

  test('falls back to plain text when structured fields are missing', () {
    final reply = parseContinuousVideoReply(
      'A medium croissant is about 230 kcal.',
    );
    expect(reply.intent, isNull);
    expect(reply.answer, 'A medium croissant is about 230 kcal.');
  });

  test('strips think blocks and handles intent without an answer label', () {
    final reply = parseContinuousVideoReply(
      '<think>look at the dial</think>\n'
      'INTENT: read a thermostat\n'
      'Heating is on at 18°C; press + to raise it.',
    );
    expect(reply.intent, 'read a thermostat');
    expect(reply.answer, 'Heating is on at 18°C; press + to raise it.');
  });

  test('keeps underscores inside answer text', () {
    final reply = parseContinuousVideoReply(
      'INTENT: read the API field\nANSWER: Set snake_case to true.',
    );
    expect(reply.answer, 'Set snake_case to true.');
  });

  test('parses a structured no-change reply', () {
    final reply = parseContinuousVideoReply('INTENT: none\nANSWER: NO_CHANGE');
    expect(reply.intent, 'none');
    expect(reply.answer, 'NO_CHANGE');
  });
}
