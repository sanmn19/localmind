import 'voice_model_paths.dart';
import 'voice_wake_word.dart';

/// Everything the voice engine needs to load its models and arm wake
/// detection.
///
/// [SherpaVoiceEngine] captures the config at construction: [VoiceEngine.start]
/// takes no arguments, so the isolate always starts from this snapshot.
class VoiceEngineConfig {
  const VoiceEngineConfig({
    required this.paths,
    this.wakeMode = defaultVoiceWakeMode,
    this.keywordsFile = '',
  });

  /// Installed model files, including the runtime copy of the keywords file.
  final VoiceModelPaths paths;

  /// How hands-free mode decides the wake phrase was spoken.
  final VoiceWakeMode wakeMode;

  /// Overrides [VoiceModelPaths.keywords] when non-empty.
  ///
  /// The keyword spotter opens this path natively, so it must be a real file
  /// rather than a Flutter asset. Callers that already copied the asset pass
  /// the destination here or record it in [paths].
  final String keywordsFile;

  /// The keywords file the engine should open.
  String get effectiveKeywordsFile =>
      keywordsFile.isNotEmpty ? keywordsFile : paths.keywords;
}
