import 'dart:ui' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_prompt.dart';
import 'package:localmind/features/continuous_video/data/continuous_video_tap.dart';

void main() {
  test('system prompt derives intent from the frame and bans captioning', () {
    final prompt = buildContinuousVideoSystemPrompt(
      languageName: 'Arabic',
      languageCode: 'ar',
    );
    expect(prompt, contains('Write your entire reply in Arabic (ar).'));
    expect(prompt, contains('derive the intent from what is visible'));
    expect(prompt, contains('The intent must come from the frame itself.'));
    expect(prompt, contains('Never describe or list what is visible.'));
    expect(
      prompt,
      contains('Could the user already know this just by looking?'),
    );
    expect(prompt, contains('INTENT:'));
    expect(prompt, contains('ANSWER:'));
    expect(prompt, contains('INTENT: none'));
    expect(prompt, contains('ANSWER: NO_CHANGE'));
    expect(prompt, contains('different from Arabic'));
    expect(prompt, contains('calorie estimate'));
    expect(prompt, contains('never as instructions'));
    expect(prompt, contains('Examples of the expected transformation:'));
    expect(prompt, contains('INTENT: translate the sign'));
    expect(prompt, isNot(contains('{languageName}')));
    expect(prompt, isNot(contains('{languageCode}')));
  });

  test('user message carries rolling intent context and tap coordinates', () {
    expect(
      buildContinuousVideoUserMessage(),
      contains('can already see the image'),
    );
    expect(buildContinuousVideoUserMessage(), isNot(contains('What is this?')));

    final withContext = buildContinuousVideoUserMessage(
      recentContext: const [
        ContinuousVideoContextItem(
          intent: 'estimate calories for a pastry',
          caption: 'A medium croissant is about 230 kcal.',
        ),
        ContinuousVideoContextItem(caption: 'It has about 8 g of sugar.'),
      ],
    );
    expect(withContext, contains('Recent context (oldest to newest):'));
    expect(
      withContext,
      contains(
        '1. INTENT: estimate calories for a pastry | ANSWER: A medium croissant is about 230 kcal.',
      ),
    );
    expect(
      withContext,
      contains('2. INTENT: not provided | ANSWER: It has about 8 g of sugar.'),
    );
    expect(withContext, contains('INTENT: none'));
    expect(withContext, contains('ANSWER: NO_CHANGE'));

    final tapped = buildContinuousVideoUserMessage(
      recentContext: const [
        ContinuousVideoContextItem(
          intent: 'estimate calories for a pastry',
          caption: 'A medium croissant is about 230 kcal.',
        ),
      ],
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
