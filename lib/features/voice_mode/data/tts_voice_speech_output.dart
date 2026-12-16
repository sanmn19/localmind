import 'dart:async';

import 'voice_speech_output.dart';

/// Speaks through the app TTS notifier and reports when playback ends.
///
/// The TTS notifier starts playback and returns, exposing completion through
/// [isSpeaking]. This adapter polls that flag so the voice session controller
/// can await one sentence at a time.
class TtsVoiceSpeechOutput implements VoiceSpeechOutput {
  TtsVoiceSpeechOutput({
    required this._speak,
    required this._stopPlayback,
    required this._isSpeaking,
    this.poll = const Duration(milliseconds: 80),
    this.timeout = const Duration(seconds: 120),
  });

  final Future<void> Function(String) _speak;
  final Future<void> Function() _stopPlayback;
  final bool Function() _isSpeaking;

  /// How often [isSpeaking] is checked while waiting for playback.
  final Duration poll;

  /// How long to wait for playback before reporting a [TimeoutException].
  final Duration timeout;

  Completer<void>? _activeWait;

  @override
  Future<void> speakAndWait(String text) async {
    if (text.trim().isEmpty) return;

    // A new sentence replaces any earlier wait so a stale caller cannot hang.
    _completeActiveWait();
    await _speak(text);

    final wait = Completer<void>();
    _activeWait = wait;
    final deadline = DateTime.now().add(timeout);
    try {
      while (_isSpeaking()) {
        if (DateTime.now().isAfter(deadline)) {
          throw TimeoutException('TTS playback did not finish', timeout);
        }
        await Future.any<void>([Future<void>.delayed(poll), wait.future]);
        if (wait.isCompleted) return;
      }
    } finally {
      if (identical(_activeWait, wait)) _activeWait = null;
    }
  }

  @override
  Future<void> stop() async {
    _completeActiveWait();
    await _stopPlayback();
  }

  void _completeActiveWait() {
    final wait = _activeWait;
    _activeWait = null;
    if (wait != null && !wait.isCompleted) wait.complete();
  }
}
