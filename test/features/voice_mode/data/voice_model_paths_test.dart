import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_model_paths.dart';

void main() {
  test('holds every installed model path', () {
    const paths = VoiceModelPaths(
      vad: '/models/vad/silero_vad.onnx',
      asrEncoder: '/models/asr/encoder.onnx',
      asrDecoder: '/models/asr/decoder.onnx',
      asrJoiner: '/models/asr/joiner.onnx',
      asrTokens: '/models/asr/tokens.txt',
      kwsEncoder: '/models/kws/encoder.onnx',
      kwsDecoder: '/models/kws/decoder.onnx',
      kwsJoiner: '/models/kws/joiner.onnx',
      kwsTokens: '/models/kws/tokens.txt',
      kwsBpe: '/models/kws/bpe.model',
    );

    expect(paths.vad, '/models/vad/silero_vad.onnx');
    expect(paths.asrEncoder, '/models/asr/encoder.onnx');
    expect(paths.asrDecoder, '/models/asr/decoder.onnx');
    expect(paths.asrJoiner, '/models/asr/joiner.onnx');
    expect(paths.asrTokens, '/models/asr/tokens.txt');
    expect(paths.kwsEncoder, '/models/kws/encoder.onnx');
    expect(paths.kwsDecoder, '/models/kws/decoder.onnx');
    expect(paths.kwsJoiner, '/models/kws/joiner.onnx');
    expect(paths.kwsTokens, '/models/kws/tokens.txt');
    expect(paths.kwsBpe, '/models/kws/bpe.model');
  });

  test('defaults keywords to empty until wake-word assets are wired', () {
    const paths = VoiceModelPaths(
      vad: 'vad.onnx',
      asrEncoder: 'encoder.onnx',
      asrDecoder: 'decoder.onnx',
      asrJoiner: 'joiner.onnx',
      asrTokens: 'tokens.txt',
      kwsEncoder: 'kws-encoder.onnx',
      kwsDecoder: 'kws-decoder.onnx',
      kwsJoiner: 'kws-joiner.onnx',
      kwsTokens: 'kws-tokens.txt',
      kwsBpe: 'bpe.model',
    );

    expect(paths.keywords, isEmpty);
  });
}
