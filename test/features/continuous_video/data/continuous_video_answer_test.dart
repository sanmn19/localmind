import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_answer.dart';

void main() {
  test('takes the first sentence and strips quotes, labels, and markdown', () {
    expect(
      sanitizeContinuousVideoAnswer('  "Exit is to your left."  '),
      'Exit is to your left.',
    );
    expect(
      sanitizeContinuousVideoAnswer(
        'Answer: About 3.5 g of sugar per serving. It is low.',
      ),
      'About 3.5 g of sugar per serving.',
    );
    expect(
      sanitizeContinuousVideoAnswer(
        '**Translation:** Open daily 9–5.\nIt is a shop sign.',
      ),
      'Open daily 9–5.',
    );
  });

  test('handles CJK punctuation and think blocks', () {
    expect(
      sanitizeContinuousVideoAnswer('これは抹茶ラテです。約190 kcalです。'),
      'これは抹茶ラテです。',
    );
    expect(
      sanitizeContinuousVideoAnswer(
        '<think>maybe 300 kcal</think>A croissant is about 230 kcal.',
      ),
      'A croissant is about 230 kcal.',
    );
  });

  test('clamps long answers and returns empty for blank input', () {
    final out = sanitizeContinuousVideoAnswer(
      List.filled(60, 'word').join(' '),
    );
    expect(out.length, lessThanOrEqualTo(200));
    expect(out.endsWith('…'), isTrue);
    expect(sanitizeContinuousVideoAnswer('   '), '');
  });

  test('strips single emphasis, headings, blockquotes, and unclosed think', () {
    expect(
      sanitizeContinuousVideoAnswer('*Open daily 9–5.*'),
      'Open daily 9–5.',
    );
    expect(
      sanitizeContinuousVideoAnswer('_Open daily 9–5._'),
      'Open daily 9–5.',
    );
    expect(sanitizeContinuousVideoAnswer('> Exit is left.'), 'Exit is left.');
    expect(sanitizeContinuousVideoAnswer('# Opening hours'), 'Opening hours');
    expect(sanitizeContinuousVideoAnswer('<think>unclosed Exit is left.'), '');
  });

  test('keeps a leading minus on negative values', () {
    expect(sanitizeContinuousVideoAnswer('-5°C is cold.'), '-5°C is cold.');
  });
}
