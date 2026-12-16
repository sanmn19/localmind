/// Splits a streamed assistant reply into sentences for speech output.
///
/// Text is buffered across [add] calls so a sentence split over two deltas is
/// spoken once, complete. A sentence ends at `.`, `!` or `?`, including a run of
/// punctuation such as `...`. Text longer than [maxChunkLength] is split at the
/// last space that keeps the chunk within the limit, so a long reply still
/// starts speaking before the stream ends.
class SentenceChunker {
  /// Target longest chunk; longer sentences are split at a space.
  static const maxChunkLength = 200;

  static const _sentenceEnders = {'.', '!', '?'};

  final StringBuffer _buffer = StringBuffer();

  /// Adds [delta] and returns the complete sentences it finished.
  List<String> add(String delta) {
    if (delta.isEmpty) return const [];
    _buffer.write(delta);
    final chunks = <String>[];

    var text = _buffer.toString();
    var boundary = _sentenceBoundary(text);
    while (boundary != -1) {
      final chunk = text.substring(0, boundary).trim();
      text = text.substring(boundary);
      if (chunk.isNotEmpty) _appendSplit(chunk, chunks);
      boundary = _sentenceBoundary(text);
    }

    _buffer
      ..clear()
      ..write(text);
    _splitOverlong(chunks);
    return chunks;
  }

  /// Returns the unterminated remainder, if any, and clears the buffer.
  List<String> flush() {
    final chunks = <String>[];
    _splitOverlong(chunks);
    final text = _buffer.toString().trim();
    _buffer.clear();
    if (text.isNotEmpty) chunks.add(text);
    return chunks;
  }

  /// Drops buffered text without emitting it.
  void reset() {
    _buffer.clear();
  }

  /// Exclusive end index of the first sentence terminator run, or -1.
  int _sentenceBoundary(String text) {
    for (var i = 0; i < text.length; i++) {
      if (!_sentenceEnders.contains(text[i])) continue;
      var end = i + 1;
      while (end < text.length && _sentenceEnders.contains(text[end])) {
        end++;
      }
      return end;
    }
    return -1;
  }

  void _splitOverlong(List<String> chunks) {
    var text = _buffer.toString();
    while (text.length > maxChunkLength) {
      var split = text.lastIndexOf(' ', maxChunkLength);
      if (split <= 0) {
        // No usable space: a hard cut is better than never speaking the text.
        split = maxChunkLength;
      }
      final chunk = text.substring(0, split).trim();
      text = text.substring(split).trimLeft();
      if (chunk.isNotEmpty) chunks.add(chunk);
    }
    _buffer
      ..clear()
      ..write(text);
  }

  /// Appends [text], splitting a sentence that is longer than the limit.
  void _appendSplit(String text, List<String> chunks) {
    var remaining = text;
    while (remaining.length > maxChunkLength) {
      var split = remaining.lastIndexOf(' ', maxChunkLength);
      if (split <= 0) split = maxChunkLength;
      final chunk = remaining.substring(0, split).trim();
      remaining = remaining.substring(split).trimLeft();
      if (chunk.isNotEmpty) chunks.add(chunk);
    }
    if (remaining.isNotEmpty) chunks.add(remaining);
  }
}
