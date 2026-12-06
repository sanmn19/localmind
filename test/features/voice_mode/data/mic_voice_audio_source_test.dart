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

  test('a failed start cancels the subscription and can be retried', () async {
    var startAttempts = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'start' && ++startAttempts == 1) {
        throw PlatformException(code: 'voice_audio_unavailable');
      }
      return null;
    });

    var listens = 0;
    var cancels = 0;
    messenger.setMockStreamHandler(
      framesChannel,
      MockStreamHandler.inline(
        onListen: (arguments, sink) => listens++,
        onCancel: (arguments) => cancels++,
      ),
    );

    final source = MicVoiceAudioSource(methods: methods, frames: framesChannel);

    await expectLater(
      source.start(),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.code,
          'code',
          'voice_audio_unavailable',
        ),
      ),
    );
    await Future<void>.delayed(Duration.zero);

    expect(listens, 1);
    expect(cancels, 1);

    // The failed attempt reset the started flag, so a retry subscribes again
    // and reaches the native start.
    await source.start();
    expect(startAttempts, 2);
    expect(listens, 2);

    await source.stop();
  });

  test('a failed stop keeps the source started for a retry', () async {
    var stopAttempts = 0;
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'stop' && ++stopAttempts == 1) {
        throw PlatformException(code: 'voice_audio_unavailable');
      }
      return null;
    });
    messenger.setMockStreamHandler(
      framesChannel,
      MockStreamHandler.inline(onListen: (arguments, sink) {}),
    );

    final source = MicVoiceAudioSource(methods: methods, frames: framesChannel);
    await source.start();

    await expectLater(source.stop(), throwsA(isA<PlatformException>()));
    // Capture may still be live, so stop() must run the native stop again.
    await source.stop();

    expect(stopAttempts, 2);
  });

  test('native stream errors are forwarded to errors', () async {
    MockStreamHandlerEventSink? events;
    messenger.setMockStreamHandler(
      framesChannel,
      MockStreamHandler.inline(onListen: (arguments, sink) => events = sink),
    );

    final source = MicVoiceAudioSource(methods: methods, frames: framesChannel);
    final errors = <Object>[];
    final subscription = source.errors.listen(errors.add);
    addTearDown(subscription.cancel);

    await source.start();
    events!.error(code: 'voice_audio_unavailable', message: 'read failed');
    await Future<void>.delayed(Duration.zero);

    expect(errors, hasLength(1));
    expect(errors.single, isA<PlatformException>());

    await source.stop();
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
