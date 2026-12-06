import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/sentence_chunker.dart';

void main() {
  group('SentenceChunker', () {
    test('splits complete sentences and keeps the trailing words buffered', () {
      final chunker = SentenceChunker();

      expect(chunker.add('It is sunny. Take'), ['It is sunny.']);
      expect(chunker.add(' a jacket!'), ['Take a jacket!']);
      expect(chunker.flush(), isEmpty);
    });

    test('flushes a partial sentence at the end of the stream', () {
      final chunker = SentenceChunker();

      expect(chunker.add('The weather is fine'), isEmpty);
      expect(chunker.flush(), ['The weather is fine']);
      expect(chunker.flush(), isEmpty);
    });

    test('splits overlong sentences at the last space under the limit', () {
      final chunker = SentenceChunker();
      final sentence = List.filled(60, 'word').join(' ');
      expect(sentence.length, 299);

      final chunks = chunker.add(sentence);

      expect(chunks, hasLength(1));
      expect(chunks.single.length, lessThanOrEqualTo(200));
      expect(chunks.single.endsWith('word'), isTrue);
      final rest = chunker.flush();
      expect(rest, hasLength(1));
      expect(rest.single.length, lessThanOrEqualTo(200));
      expect('${chunks.single} ${rest.single}', sentence);
    });

    test('splits a 300-character sentence under 200 characters', () {
      final chunker = SentenceChunker();
      final sentence = '${'a' * 150} ${'b' * 149}';
      expect(sentence.length, 300);

      final chunks = chunker.add(sentence);

      expect(chunks, hasLength(1));
      expect(chunks.single.length, lessThanOrEqualTo(200));
      expect('${chunks.single} ${chunker.flush().single}', sentence);
    });

    test('splits a punctuated sentence that exceeds the limit', () {
      final chunker = SentenceChunker();
      final sentence = '${List.filled(50, 'word').join(' ')}.';

      final chunks = chunker.add(sentence);

      expect(chunks.length, greaterThan(1));
      for (final chunk in chunks) {
        expect(chunk.length, lessThanOrEqualTo(200));
      }
      expect(chunks.last.endsWith('.'), isTrue);
      expect(chunker.flush(), isEmpty);
    });

    test('emits question and exclamation sentences', () {
      final chunker = SentenceChunker();

      expect(chunker.add('Where is it? Right here!'), [
        'Where is it?',
        'Right here!',
      ]);
    });

    test('keeps a punctuation run with the sentence it ends', () {
      final chunker = SentenceChunker();

      expect(chunker.add('Wait... what now?'), ['Wait...', 'what now?']);
    });

    test('reset drops buffered text', () {
      final chunker = SentenceChunker();
      chunker.add('Never finished');

      chunker.reset();

      expect(chunker.flush(), isEmpty);
    });
  });
}
