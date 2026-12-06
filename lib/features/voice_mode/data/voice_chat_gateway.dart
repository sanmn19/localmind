/// Sends a hands-free turn to the chat and streams the assistant reply.
///
/// The voice session owns the turn lifecycle; the gateway only talks to the
/// chat layer. Implementations bridge the active conversation, including tool
/// calls and auto-approval, and emit text deltas as the reply grows.
abstract class VoiceChatGateway {
  /// Sends [text] as a user turn and streams the assistant reply deltas.
  ///
  /// The stream closes when the reply is complete. An error event means the
  /// turn failed.
  Stream<String> send(String text);

  /// Cancels an in-flight turn and releases its resources.
  ///
  /// Safe to call when no turn is running.
  Future<void> cancel();
}
