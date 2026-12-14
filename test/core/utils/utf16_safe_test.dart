import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/core/utils/utf16_safe.dart';

/// The AI rig rejects any request whose JSON carries an orphan surrogate:
/// `400 invalid JSON request: unexpected end of hex escape`. Tool output is
/// truncated by character count, so a cut emoji is a real source of them.
void main() {
  const emoji = '😀'; // U+1F600, one surrogate pair.
  final cutEmoji = 'a$emoji'.substring(0, 2); // Leaves the high half only.

  group('firstUnpairedSurrogate', () {
    test('accepts well-formed text', () {
      expect(firstUnpairedSurrogate('plain ascii'), -1);
      expect(firstUnpairedSurrogate('emoji $emoji pair'), -1);
    });

    test('finds a lone high surrogate', () {
      expect(firstUnpairedSurrogate(cutEmoji), 1);
    });

    test('finds a lone low surrogate', () {
      expect(firstUnpairedSurrogate(String.fromCharCode(0xDE00)), 0);
    });
  });

  group('sanitizeUtf16', () {
    test('returns the same instance for clean text', () {
      const clean = 'already fine';
      expect(identical(sanitizeUtf16(clean), clean), isTrue);
    });

    test('replaces a split emoji with U+FFFD', () {
      expect(sanitizeUtf16(cutEmoji), 'a\uFFFD');
    });

    test('keeps valid surrogate pairs intact', () {
      expect(sanitizeUtf16('x$emoji y'), 'x$emoji y');
    });
  });

  group('truncateUtf16', () {
    test('never splits a surrogate pair', () {
      final value = 'ab$emoji';
      expect(truncateUtf16(value, 3), 'ab');
      expect(firstUnpairedSurrogate(truncateUtf16(value, 3)), -1);
    });

    test('returns the value when it already fits', () {
      expect(truncateUtf16('abc', 10), 'abc');
    });
  });

  group('sanitizeJsonWire', () {
    test('sanitizes every nested string without mutating the input', () {
      final body = <String, dynamic>{
        'model': 'm',
        'messages': [
          {'role': 'tool', 'content': cutEmoji},
          {
            'role': 'assistant',
            'tool_calls': [
              {
                'function': {'name': 'web.search', 'arguments': cutEmoji},
              },
            ],
          },
        ],
      };

      final sanitized = sanitizeJsonWire(body);
      final encoded = jsonEncode(sanitized);

      // The orphan half would have shipped as a `\ud83d` escape; the wire copy
      // carries the replacement character instead.
      expect(jsonEncode(body), contains(r'\ud83d'));
      expect(encoded, isNot(contains(r'\ud83d')));
      expect(encoded, contains('\uFFFD'));
      // The caller's body is untouched.
      expect(firstUnpairedSurrogate(body['messages'][0]['content']), 1);
    });
  });
}
