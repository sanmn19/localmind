import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../../core/logger/app_logger.dart';
import 'voice_audio_source.dart';

/// Microphone [VoiceAudioSource] backed by the Android `AudioRecord` bridge.
///
/// Native capture runs at 16 kHz mono PCM16 on the main engine:
/// `localmind/voice_audio` starts/stops capture and
/// `localmind/voice_audio_frames` pushes fixed 20 ms (320-sample / 640-byte)
/// little-endian frames. This wrapper converts every frame to normalised
/// Float32 samples for the voice engine.
class MicVoiceAudioSource implements VoiceAudioSource {
  MicVoiceAudioSource({MethodChannel? methods, EventChannel? frames})
    : _methods = methods ?? const MethodChannel(methodsChannel),
      _events = frames ?? const EventChannel(framesChannel);

  static const methodsChannel = 'localmind/voice_audio';
  static const framesChannel = 'localmind/voice_audio_frames';
  static const sampleRate = 16000;

  final MethodChannel _methods;
  final EventChannel _events;
  final _controller = StreamController<VoiceAudioFrame>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  StreamSubscription<Object?>? _subscription;
  var _started = false;

  @override
  Stream<VoiceAudioFrame> get frames => _controller.stream;

  /// Native capture failures pushed over the event channel (for example a
  /// failed `AudioRecord.read`). Forwarded so the controlling provider can
  /// surface an error instead of silently losing the microphone.
  Stream<Object> get errors => _errors.stream;

  /// Converts little-endian signed 16-bit PCM to samples in -1.0..1.0.
  ///
  /// A trailing odd byte is ignored: it cannot complete a sample.
  static Float32List pcm16ToFloat32(Uint8List bytes) {
    final count = bytes.length ~/ 2;
    final samples = Float32List(count);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < count; i++) {
      samples[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return samples;
  }

  @override
  Future<void> start() async {
    if (_started) return;
    _started = true;

    // Subscribe before asking the native side to start: the EventChannel's
    // listen installs the sink, so no frame emitted right after start() is
    // dropped (and native start refuses to run without a sink).
    _subscription = _events.receiveBroadcastStream().listen(
      _onPlatformFrame,
      onError: (Object error, StackTrace stack) {
        Log.warning('Voice audio stream error: $error');
        _errors.add(error);
      },
    );

    try {
      await _methods.invokeMethod<void>('start');
    } catch (_) {
      await _subscription?.cancel();
      _subscription = null;
      _started = false;
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    if (!_started) return;

    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();

    // Keep `_started` true when the native stop call fails: capture may still
    // be running, so a later stop() must retry instead of pretending it is
    // already released.
    try {
      await _methods.invokeMethod<void>('stop');
    } catch (error) {
      Log.warning('Voice audio stop failed: $error');
      rethrow;
    }
    _started = false;
  }

  void _onPlatformFrame(Object? event) {
    final Uint8List bytes;
    if (event is Uint8List) {
      bytes = event;
    } else if (event is List<int>) {
      bytes = Uint8List.fromList(event);
    } else {
      return;
    }
    if (bytes.length < 2) return;

    _controller.add(
      VoiceAudioFrame(
        samples: pcm16ToFloat32(bytes),
        sampleRate: sampleRate,
        capturedAt: DateTime.now(),
      ),
    );
  }
}
