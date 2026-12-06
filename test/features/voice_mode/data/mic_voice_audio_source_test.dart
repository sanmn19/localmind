import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/mic_voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_audio_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methods = MethodChannel('localmind/voice_audio');
  const framesChannel = EventChannel('localmind/voice_audio_frames');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(methods, (call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockStreamHandler(framesChannel, null);
  });

  test('pcm16ToFloat32 converts little-endian samples to -1..1', () {
    final samples = MicVoiceAudioSource.pcm16ToFloat32(
      Uint8List.fromList([0, 0, 0xff, 0x7f]),
    );

    expect(samples, hasLength(2));
    expect(samples[0], 0.0);
    expect(samples[1], closeTo(0.999969, 0.000001));
  });

  test('pcm16ToFloat32 maps the negative full scale to -1', () {
    final samples = MicVoiceAudioSource.pcm16ToFloat32(
      Uint8List.fromList([0x00, 0x80]),
    );

    expect(samples.single, -1.0);
  });

  test('start invokes the method channel and emits converted frames', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call.method);
      return null;
    });

    MockStreamHandlerEventSink? events;
    messenger.setMockStreamHandler(
      framesChannel,
      MockStreamHandler.inline(onListen: (arguments, sink) => events = sink),
    );

    final source = MicVoiceAudioSource(methods: methods, frames: framesChannel);
    final received = <VoiceAudioFrame>[];
    final subscription = source.frames.listen(received.add);
    addTearDown(subscription.cancel);

    await source.start();
    expect(calls, ['start']);
    expect(events, isNotNull);

    events!.success(Uint8List.fromList([0, 0, 0xff, 0x7f]));
    await Future<void>.delayed(Duration.zero);

    expect(received, hasLength(1));
    expect(received.single.samples, hasLength(2));
    expect(received.single.sampleRate, 16000);
    expect(received.single.samples[0], 0.0);
    expect(received.single.samples[1], closeTo(0.999969, 0.000001));

    await source.stop();
    expect(calls, ['start', 'stop']);
  });

  test('start is idempotent and stop is safe twice', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call.method);
      return null;
    });
    messenger.setMockStreamHandler(
      framesChannel,
      MockStreamHandler.inline(onListen: (arguments, sink) {}),
    );

    final source = MicVoiceAudioSource(methods: methods, frames: framesChannel);
    await source.start();
    await source.start();
    await source.stop();
    await source.stop();

    expect(calls, ['start', 'stop']);
  });

  test('ignores frames shorter than one sample', () async {
    messenger.setMockStreamHandler(
      framesChannel,
      MockStreamHandler.inline(
        onListen: (arguments, sink) {
          sink.success(Uint8List.fromList([0]));
        },
      ),
    );

    final source = MicVoiceAudioSource(methods: methods, frames: framesChannel);
    final received = <VoiceAudioFrame>[];
    final subscription = source.frames.listen(received.add);
    addTearDown(subscription.cancel);

    await source.start();
    await Future<void>.delayed(Duration.zero);

    expect(received, isEmpty);
  });
}
