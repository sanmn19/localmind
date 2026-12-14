/// UTF-16 hygiene for text that leaves the app over a JSON wire.
///
/// Dart strings are UTF-16 and `String.substring` cuts at code units, so
/// character-count truncation can split a surrogate pair (an emoji, or any
/// astral script character) in half. `jsonEncode` then emits an orphan
/// `\ud83d`-style escape, which strict JSON parsers reject — the AI rig answers
/// `400 invalid JSON request: unexpected end of hex escape`.
library;

const int _replacementChar = 0xFFFD;
const int _highSurrogateStart = 0xD800;
const int _highSurrogateEnd = 0xDBFF;
const int _lowSurrogateStart = 0xDC00;
const int _lowSurrogateEnd = 0xDFFF;

bool _isHighSurrogate(int unit) =>
    unit >= _highSurrogateStart && unit <= _highSurrogateEnd;

bool _isLowSurrogate(int unit) =>
    unit >= _lowSurrogateStart && unit <= _lowSurrogateEnd;

/// The index of the first unpaired surrogate in [value], or -1 when the string
/// is well-formed UTF-16.
int firstUnpairedSurrogate(String value) {
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (_isHighSurrogate(unit)) {
      if (i + 1 < value.length && _isLowSurrogate(value.codeUnitAt(i + 1))) {
        i++; // Valid pair: skip the low half.
        continue;
      }
      return i;
    }
    if (_isLowSurrogate(unit)) return i;
  }
  return -1;
}

/// Returns [value] with every unpaired surrogate replaced by U+FFFD.
///
/// Returns [value] itself when it is already well-formed, so the common path
/// costs one scan and no allocation.
String sanitizeUtf16(String value) {
  var bad = firstUnpairedSurrogate(value);
  if (bad < 0) return value;

  final buffer = StringBuffer();
  var start = 0;
  while (bad >= 0) {
    buffer.write(value.substring(start, bad));
    buffer.writeCharCode(_replacementChar);
    start = bad + 1;
    bad = firstUnpairedSurrogate(value.substring(start));
    if (bad >= 0) bad += start;
  }
  buffer.write(value.substring(start));
  return buffer.toString();
}

/// Truncates [value] to at most [maxChars] code units without splitting a
/// surrogate pair.
///
/// Returns [value] unchanged when it already fits.
String truncateUtf16(String value, int maxChars) {
  if (maxChars >= value.length) return value;
  if (maxChars <= 0) return '';
  var end = maxChars;
  if (_isHighSurrogate(value.codeUnitAt(end - 1))) end--;
  return value.substring(0, end);
}

/// Deep-copies a JSON-shaped body with every string run through
/// [sanitizeUtf16]. Maps and lists are copied, so the caller's body is never
/// mutated.
///
/// Wire-level safety net: message content, tool-call arguments, tool schemas
/// and integration metadata all travel through here, whichever part of the app
/// built them.
Map<String, dynamic> sanitizeJsonWire(Map<String, dynamic> body) {
  final sanitized = _sanitizeValue(body);
  return sanitized is Map<String, dynamic>
      ? sanitized
      : Map<String, dynamic>.from(sanitized as Map);
}

Object? _sanitizeValue(Object? value) {
  if (value is String) return sanitizeUtf16(value);
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        entry.key.toString(): _sanitizeValue(entry.value),
    };
  }
  if (value is Iterable) {
    return [for (final item in value) _sanitizeValue(item)];
  }
  return value;
}
