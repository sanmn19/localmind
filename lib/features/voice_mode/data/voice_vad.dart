import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Thin wrapper around sherpa-onnx's Silero voice activity detector.
///
/// Feed 16 kHz mono float samples with [accept]. Whenever the detector
/// completes a speech segment it is retained until [takeSegment] returns it.
/// The native detector is only valid until [dispose].
class VoiceVad {
  VoiceVad({
    required String modelPath,
    double threshold = 0.5,
    double minSilenceSeconds = 0.5,
    double minSpeechSeconds = 0.25,
  }) {
    _ensureBindings();
    _vad = sherpa.VoiceActivityDetector(
      config: sherpa.VadModelConfig(
        sileroVad: sherpa.SileroVadModelConfig(
          model: modelPath,
          threshold: threshold,
          minSilenceDuration: minSilenceSeconds,
          minSpeechDuration: minSpeechSeconds,
          maxSpeechDuration: 10.0,
        ),
        sampleRate: _sampleRate,
        numThreads: 1,
        provider: 'cpu',
        debug: false,
      ),
      bufferSizeInSeconds: 30,
    );
  }

  static const _sampleRate = 16000;

  static bool _bindingsReady = false;

  late final sherpa.VoiceActivityDetector _vad;
  Float32List? _segment;
  bool _disposed = false;

  /// Feeds [samples] and returns whether speech is currently detected.
  ///
  /// Completed segments are queued internally; only the most recent one is
  /// kept for [takeSegment].
  bool accept(Float32List samples) {
    if (_disposed) {
      throw StateError('VoiceVad has been disposed');
    }
    _vad.acceptWaveform(samples);
    while (!_vad.isEmpty()) {
      _segment = _vad.front().samples;
      _vad.pop();
    }
    return _vad.isDetected();
  }

  /// Returns the newest completed speech segment, or `null` if none is queued.
  Float32List? takeSegment() {
    final segment = _segment;
    _segment = null;
    return segment;
  }

  /// Drops buffered audio, queued segments and any pending result.
  void reset() {
    if (_disposed) {
      return;
    }
    _vad.reset();
    _vad.clear();
    _segment = null;
  }

  /// Releases the native detector. Safe to call more than once.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _segment = null;
    _vad.free();
  }

  /// Loads the native bindings once per process.
  static void _ensureBindings() {
    if (_bindingsReady) {
      return;
    }
    sherpa.initBindings();
    _bindingsReady = true;
  }
}
