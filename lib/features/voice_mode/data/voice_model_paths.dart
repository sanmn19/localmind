/// Absolute paths of the installed voice-mode model files.
///
/// [keywords] stays empty until the wake-word asset is added with the other
/// bundled voice resources.
class VoiceModelPaths {
  const VoiceModelPaths({
    required this.vad,
    required this.asrEncoder,
    required this.asrDecoder,
    required this.asrJoiner,
    required this.asrTokens,
    required this.kwsEncoder,
    required this.kwsDecoder,
    required this.kwsJoiner,
    required this.kwsTokens,
    required this.kwsBpe,
    this.keywords = '',
  });

  final String vad;
  final String asrEncoder;
  final String asrDecoder;
  final String asrJoiner;
  final String asrTokens;
  final String kwsEncoder;
  final String kwsDecoder;
  final String kwsJoiner;
  final String kwsTokens;
  final String kwsBpe;
  final String keywords;
}
