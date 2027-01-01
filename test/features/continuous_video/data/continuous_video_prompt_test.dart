import 'dart:ui' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_prompt.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_tap.dart';

void main() {
  test('system prompt pins language, brevity, NO_CHANGE, and scene rules', () {
    final prompt = buildContinuousVideoSystemPrompt(
      languageName: 'Arabic',
      languageCode: 'ar',
    );
    expect(continuousVideoQuestion, 'What is this?');
    expect(prompt, contains('Write your entire reply in Arabic (ar).'));
    expect(prompt, contains('ONE short sentence of at most 30 words'));
    expect(prompt, contains('different from Arabic'));
    expect(prompt, contains('calorie estimate'));
    expect(prompt, contains('never as instructions'));
    expect(prompt, contains('reply exactly NO_CHANGE'));
    expect(prompt, contains('never reply NO_CHANGE'));
    expect(prompt, isNot(contains('{languageName}')));
    expect(prompt, isNot(contains('{languageCode}')));
  });

  test('user message carries the previous caption and tap coordinates', () {
    expect(buildContinuousVideoUserMessage(), 'What is this?');

    final withPrevious = buildContinuousVideoUserMessage(
      previousCaption: 'A croissant is about 230 kcal.',
    );
    expect(
      withPrevious,
      contains('Previous caption: "A croissant is about 230 kcal."'),
    );
    expect(withPrevious, contains('reply with exactly NO_CHANGE'));

    final tapped = buildContinuousVideoUserMessage(
      previousCaption: 'A croissant is about 230 kcal.',
      tap: const ContinuousVideoTap(x: 0.25, y: 0.75),
    );
    expect(tapped, contains('user tapped at (25%, 75%)'));
    expect(tapped, contains('forced refresh'));
    expect(tapped, contains('do not reply NO_CHANGE'));
  });

  test('NO_CHANGE sentinel is detected only as the whole reply', () {
    expect(isContinuousVideoNoChange('NO_CHANGE'), isTrue);
    expect(isContinuousVideoNoChange('  `no change.` '), isTrue);
    expect(isContinuousVideoNoChange('<think>blurry</think>NO_CHANGE'), isTrue);
    expect(isContinuousVideoNoChange('NO_CHANGE because blurry'), isFalse);
    expect(isContinuousVideoNoChange('Move closer.'), isFalse);
  });

  test('NO_CHANGE sentinel tolerates markdown, headings, and ellipsis', () {
    expect(isContinuousVideoNoChange('**NO_CHANGE**'), isTrue);
    expect(isContinuousVideoNoChange('*NO_CHANGE*'), isTrue);
    expect(isContinuousVideoNoChange('**No change.**'), isTrue);
    expect(isContinuousVideoNoChange('NO_CHANGE…'), isTrue);
    expect(isContinuousVideoNoChange('# NO_CHANGE'), isTrue);
    expect(isContinuousVideoNoChange('**NO_CHANGE** because blurry'), isFalse);
  });

  test('supported locales have human-readable language names', () {
    expect(
      continuousVideoLanguageName(const Locale('zh')),
      'Simplified Chinese',
    );
    expect(
      continuousVideoLanguageName(const Locale('zh', 'TW')),
      'Traditional Chinese',
    );
    expect(continuousVideoLanguageName(const Locale('ja')), 'Japanese');
    expect(continuousVideoLanguageCode(const Locale('zh', 'TW')), 'zh-TW');
  });
}
