import 'package:characters/characters.dart';

import 'continuous_video_prompt.dart';

const int continuousVideoMaxAnswerCharacters = 200;

/// Reduces a model reply to one short, display-ready caption sentence.
String sanitizeContinuousVideoAnswer(
  String raw, {
  int maxCharacters = continuousVideoMaxAnswerCharacters,
}) {
  var text = stripContinuousVideoThinkBlocks(raw);
  text = text.replaceAll(RegExp(r'```[^\n]*\n?'), ' ').replaceAll('```', ' ');
  for (var pass = 0; pass < 4; pass++) {
    text = text.replaceFirst(
      RegExp(r'^\s*(?:>\s*|#{1,6}\s+|[-•–—]\s+|\d+[.)]\s+)'),
      '',
    );
  }
  text = text
      .replaceAll('`', '')
      .replaceAll(RegExp(r'[*~]+'), '')
      .replaceAll('__', '')
      .replaceAll(RegExp(r'(?<![A-Za-z0-9])_+|_+(?![A-Za-z0-9])'), '')
      .trim();

  for (var pass = 0; pass < 2; pass++) {
    final before = text;
    text = text
        .replaceFirst(
          RegExp(
            r'^(?:answer|translation|result|summary|output)\s*[:\-]\s*',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
    text = _stripOuterQuotes(text);
    if (text == before) break;
  }

  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (text.isEmpty) return '';

  text = _stripOuterQuotes(_firstSentence(text).trim());
  if (text.isEmpty) return '';

  final graphemes = text.characters;
  if (graphemes.length <= maxCharacters) return text;
  if (maxCharacters <= 1) {
    return '…'.characters.take(maxCharacters).toString();
  }

  var cut = graphemes.take(maxCharacters - 1).toString();
  final lastSpace = cut.lastIndexOf(RegExp(r'\s'));
  if (lastSpace > 0) {
    cut = cut.substring(0, lastSpace);
  }
  cut = cut.replaceFirst(RegExp(r'[\s,;:，、；：]+$'), '');
  return '$cut…';
}

String _stripOuterQuotes(String input) {
  var text = input.trim();
  while (text.length >= 2) {
    final first = text[0];
    final last = text[text.length - 1];
    final pair = switch ((first, last)) {
      ('"', '"') => true,
      ("'", "'") => true,
      ('“', '”') => true,
      ('‘', '’') => true,
      ('`', '`') => true,
      _ => false,
    };
    if (!pair) break;
    text = text.substring(1, text.length - 1).trim();
  }
  return text;
}

String _firstSentence(String text) {
  final runes = text.runes.toList(growable: false);
  for (var i = 0; i < runes.length; i++) {
    final rune = runes[i];
    if (_isCjkTerminal(rune)) {
      var end = i + 1;
      while (end < runes.length &&
          (_isTerminal(runes[end]) || _isClosingBracket(runes[end]))) {
        end++;
      }
      return String.fromCharCodes(runes.sublist(0, end));
    }
    if (!_isAsciiTerminal(rune)) continue;
    if (rune == 0x2E) {
      final previousIsDigit = i > 0 && _isDigit(runes[i - 1]);
      final nextIsDigit = i + 1 < runes.length && _isDigit(runes[i + 1]);
      if (previousIsDigit && nextIsDigit) continue;
      if (i + 1 < runes.length && runes[i + 1] == 0x2E) continue;
    }
    final next = i + 1 < runes.length ? runes[i + 1] : null;
    final boundary =
        next == null ||
        _isWhitespace(next) ||
        _isClosingBracket(next) ||
        _isTerminal(next);
    if (!boundary) continue;
    var end = i + 1;
    while (end < runes.length &&
        (_isTerminal(runes[end]) || _isClosingBracket(runes[end]))) {
      end++;
    }
    return String.fromCharCodes(runes.sublist(0, end));
  }
  return text;
}

bool _isTerminal(int rune) =>
    _isAsciiTerminal(rune) || _isCjkTerminal(rune) || rune == 0x2026;

bool _isAsciiTerminal(int rune) => rune == 0x2E || rune == 0x21 || rune == 0x3F;

bool _isCjkTerminal(int rune) =>
    rune == 0x3002 || rune == 0xFF01 || rune == 0xFF1F;

bool _isClosingBracket(int rune) =>
    rune == 0x22 ||
    rune == 0x27 ||
    rune == 0x201D ||
    rune == 0x2019 ||
    rune == 0xBB ||
    rune == 0x29 ||
    rune == 0x5D ||
    rune == 0x7D ||
    rune == 0x300D ||
    rune == 0x300F ||
    rune == 0xFF09;

bool _isDigit(int rune) => rune >= 0x30 && rune <= 0x39;

bool _isWhitespace(int rune) =>
    rune == 0x20 || rune == 0x09 || rune == 0x0A || rune == 0x0D;
