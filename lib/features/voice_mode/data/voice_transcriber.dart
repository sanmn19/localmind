import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Streaming English speech recognition backed by sherpa-onnx's online
/// Zipformer transducer.
///
/// Feed 16 kHz mono float samples with [accept] and read the running
/// hypothesis from [partial]. [finalize] flushes the tail of the utterance and
/// returns the completed transcript. The native recognizer is only valid until
/// [dispose].
class VoiceTranscriber {
  VoiceTranscriber({
    required String encoder,
    required String decoder,
    required String joiner,
    required String tokens,
  }) {
    _ensureBindings();
    _recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: encoder,
            decoder: decoder,
            joiner: joiner,
          ),
          tokens: tokens,
          numThreads: 1,
          provider: 'cpu',
          debug: false,
        ),
        enableEndpoint: true,
        rule1MinTrailingSilence: _rule1MinTrailingSilence,
        rule2MinTrailingSilence: 1.2,
        rule3MinUtteranceLength: 20,
      ),
    );
    _stream = _recognizer.createStream();
  }

  static const _sampleRate = 16000;

  /// 0.5 s of zero samples appended by [finalize] so the encoder emits its
  /// last chunk and a trailing phoneme is not lost.
  static const _tailPaddingSamples = _sampleRate ~/ 2;

  static const _rule1MinTrailingSilence = 2.4;

  static bool _bindingsReady = false;

  late final sherpa.OnlineRecognizer _recognizer;
  late final sherpa.OnlineStream _stream;
  bool _disposed = false;

  /// The current hypothesis for the audio accepted so far.
  String get partial {
    if (_disposed) {
      return '';
    }
    return _recognizer.getResult(_stream).text;
  }

  /// Whether the recognizer detected an utterance boundary.
  ///
  /// The caller decides when to [reset]; the stream keeps its text until then.
  bool get isEndpoint {
    if (_disposed) {
      return false;
    }
    return _recognizer.isEndpoint(_stream);
  }

  /// Feeds 16 kHz mono [samples] and decodes everything the recognizer is
  /// ready for. [sampleRate] must be 16000.
  void accept(Float32List samples, {required int sampleRate}) {
    _ensureUsable();
    if (sampleRate != _sampleRate) {
      throw ArgumentError.value(
        sampleRate,
        'sampleRate',
        'VoiceTranscriber only accepts 16 kHz audio',
      );
    }
    if (samples.isEmpty) {
      return;
    }
    _feed(samples, sampleRate: sampleRate);
  }

  /// Flushes the utterance tail and returns the final transcript.
  ///
  /// Appends 0.5 s of silence, decodes it, then resets the stream so the
  /// transcriber is ready for the next utterance. [partial] is empty
  /// afterwards.
  String finalize() {
    _ensureUsable();
    final silence = Float32List(_tailPaddingSamples);
    _feed(silence, sampleRate: _sampleRate);
    final text = _recognizer.getResult(_stream).text;
    _recognizer.reset(_stream);
    return text;
  }

  /// Drops the current hypothesis and buffered audio.
  void reset() {
    if (_disposed) {
      return;
    }
    _recognizer.reset(_stream);
  }

  /// Releases the native recognizer and stream. Safe to call more than once.
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _stream.free();
    _recognizer.free();
  }

  void _feed(Float32List samples, {required int sampleRate}) {
    _stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
    while (_recognizer.isReady(_stream)) {
      _recognizer.decode(_stream);
    }
  }

  void _ensureUsable() {
    if (_disposed) {
      throw StateError('VoiceTranscriber has been disposed');
    }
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
