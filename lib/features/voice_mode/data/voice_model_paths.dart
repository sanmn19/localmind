/// Absolute paths of the installed voice-mode model files.
///
/// [keywords] is the runtime copy of the bundled wake-word keywords file. The
/// Flutter asset bundle has no readable file path, so the caller copies
/// `assets/voice/keywords.txt` into application support storage and records
/// the destination here. It stays empty until that copy exists.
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
