import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'voice_audio_source.dart';
import 'wav_reader.dart';

/// A [VoiceAudioSource] that replays committed WAV fixtures.
///
/// Every file is read and validated at construction. The files are
/// concatenated with 300 ms of silence between them, followed by [tailSilence],
/// and cut into frames of [frameDuration]. A trailing partial frame is dropped.
///
/// [tailSilence] defaults to zero so frame-count tests stay exact. Real engine
/// runs pass ~2 s: the VAD and the streaming recognizer need trailing silence to
/// close the last utterance, otherwise the session stays capturing and hits the
/// wake timeout.
class FixtureVoiceAudioSource implements VoiceAudioSource {
  FixtureVoiceAudioSource(
    List<String> wavPaths, {
    Duration frameDuration = const Duration(milliseconds: 20),
    Duration tailSilence = Duration.zero,
    bool realTime = false,
  }) : _frameDuration = frameDuration,
       // ignore: prefer_initializing_formals
       _realTime = realTime,
       _samplesPerFrame = _samplesPerFrameFor(frameDuration),
       _samples = _load(wavPaths, tailSilence);

  static const _sampleRate = 16000;
  static const _silenceBetweenFiles = Duration(milliseconds: 300);

  final Duration _frameDuration;
  final bool _realTime;
  final int _samplesPerFrame;
  final Float32List _samples;

  final _controller = StreamController<VoiceAudioFrame>();

  Timer? _timer;
  DateTime? _captureStart;
  var _emittedFrames = 0;
  var _started = false;
  var _stopped = false;

  int get _frameCount => _samples.length ~/ _samplesPerFrame;

  @override
  Stream<VoiceAudioFrame> get frames => _controller.stream;

  static int _samplesPerFrameFor(Duration frameDuration) {
    final micros = frameDuration.inMicroseconds;
    if (micros <= 0) {
      throw ArgumentError.value(
        frameDuration,
        'frameDuration',
        'must be positive',
      );
    }
    final samples = _sampleRate * micros;
    if (samples % Duration.microsecondsPerSecond != 0) {
      throw ArgumentError.value(
        frameDuration,
        'frameDuration',
        'must describe a whole number of samples at $_sampleRate Hz',
      );
    }
    return samples ~/ Duration.microsecondsPerSecond;
  }

  static Float32List _load(List<String> wavPaths, Duration tailSilence) {
    if (tailSilence.isNegative) {
      throw ArgumentError.value(
        tailSilence,
        'tailSilence',
        'must not be negative',
      );
    }
    final wavs = [
      for (final path in wavPaths) readWav16kMono(File(path).readAsBytesSync()),
    ];
    if (wavs.isEmpty) return Float32List(0);

    final silenceSamples =
        _sampleRate * _silenceBetweenFiles.inMilliseconds ~/ 1000;
    final tailSamples =
        _sampleRate *
        tailSilence.inMicroseconds ~/
        Duration.microsecondsPerSecond;
    final totalSamples =
        wavs.fold<int>(0, (sum, wav) => sum + wav.samples.length) +
        silenceSamples * (wavs.length - 1) +
        tailSamples;

    final samples = Float32List(totalSamples);
    var offset = 0;
    for (var i = 0; i < wavs.length; i++) {
      if (i > 0) offset += silenceSamples;
      final wavSamples = wavs[i].samples;
      samples.setRange(offset, offset + wavSamples.length, wavSamples);
      offset += wavSamples.length;
    }
    return samples;
  }

  @override
  Future<void> start() async {
    if (_stopped) {
      throw StateError('A stopped FixtureVoiceAudioSource cannot restart.');
    }
    if (_started) return;
    _started = true;
    _captureStart = DateTime.now();

    if (_realTime) {
      _timer = Timer.periodic(_frameDuration, (_) => _emitNextFrame());
    } else {
      for (var i = 0; i < _frameCount && !_controller.isClosed; i++) {
        _emitNextFrame();
      }
      _finish();
    }
  }

  void _emitNextFrame() {
    if (_emittedFrames >= _frameCount) {
      _finish();
      return;
    }

    final start = _emittedFrames * _samplesPerFrame;
    _controller.add(
      VoiceAudioFrame(
        samples: _samples.sublist(start, start + _samplesPerFrame),
        sampleRate: _sampleRate,
        capturedAt: _captureStart!.add(_frameDuration * _emittedFrames),
      ),
    );
    _emittedFrames++;

    if (_emittedFrames >= _frameCount) {
      _finish();
    }
  }

  void _finish() {
    _timer?.cancel();
    _timer = null;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }

  @override
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
