import 'dart:typed_data';

/// One block of mono audio captured from a [VoiceAudioSource].
class VoiceAudioFrame {
  const VoiceAudioFrame({
    required this.samples,
    required this.sampleRate,
    required this.capturedAt,
  });

  /// Normalised mono samples in the range -1.0..1.0.
  final Float32List samples;

  final int sampleRate;

  /// Wall-clock time at which the block started.
  final DateTime capturedAt;

  Duration get duration =>
      Duration(microseconds: samples.length * 1000000 ~/ sampleRate);
}

/// A source of 16 kHz mono PCM16 audio, split into short frames.
///
/// Implementations produce frames only while [start] has run and stop after
/// [stop]. Android ships [MicVoiceAudioSource], which wraps the native 16 kHz
/// capture bridge; tests and desktop demos replay fixtures with
/// `FixtureVoiceAudioSource`.
abstract class VoiceAudioSource {
  Stream<VoiceAudioFrame> get frames;

  Future<void> start();

  Future<void> stop();
}
