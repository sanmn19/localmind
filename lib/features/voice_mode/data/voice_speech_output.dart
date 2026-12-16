/// Speaks assistant text and reports completion.
///
/// The session controller awaits each sentence so replies are spoken in order
/// and the turn only returns to listening after the last sentence finishes.
abstract class VoiceSpeechOutput {
  /// Speaks [text] to completion.
  ///
  /// Completes when playback ends. Throws when speech fails.
  Future<void> speakAndWait(String text);

  /// Stops playback and releases the output.
  ///
  /// Safe to call when nothing is speaking.
  Future<void> stop();
}
