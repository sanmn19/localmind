import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_chat_gateway.dart';
import 'package:localmind/features/voice_mode/data/voice_engine.dart';
import 'package:localmind/features/voice_mode/data/voice_speech_output.dart';
import 'package:localmind/features/voice_mode/providers/voice_session_controller.dart';

const _defaultWakeTimeout = Duration(seconds: 5);

void main() {
  group('VoiceSessionController', () {
    test(
      'start arms the session, starts audio and engine, and accepts frames',
      () async {
        final harness = _harness();
        await harness.controller.start();

        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
        expect(harness.audio.startCalls, 1);
        expect(harness.engine.startCalls, 1);

        harness.audio.addFrame();
        await _pump();

        expect(harness.engine.accepted, hasLength(1));
      },
    );

    test(
      'wake and final move to thinking and send the transcript once',
      () async {
        final harness = _harness();
        await harness.controller.start();

        harness.engine.emit(const WakeDetected());
        expect(harness.snapshot.phase, VoiceSessionPhase.capturing);

        harness.engine.emit(const TranscriptFinal('weather'));
        await _pump();

        expect(harness.snapshot.phase, VoiceSessionPhase.thinking);
        expect(harness.chat.sends, ['weather']);

        // A second final before the turn ends must not send again.
        harness.engine.emit(const TranscriptFinal('weather'));
        await _pump();
        expect(harness.chat.sends, ['weather']);
      },
    );

    test(
      'speaks streamed sentences in order then re-arms when chat closes',
      () async {
        final harness = _harness();
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        harness.engine.emit(const TranscriptFinal('weather'));
        await _pump();

        harness.chat.addDelta('It is sunny. Take a jacket.');
        await _pump();

        expect(harness.speech.spoken, ['It is sunny.']);
        expect(harness.snapshot.phase, VoiceSessionPhase.speaking);

        harness.speech.complete(0);
        await _pump();

        expect(harness.speech.spoken, ['It is sunny.', 'Take a jacket.']);

        harness.speech.complete(1);
        await _pump();
        await harness.chat.closeTurn();
        await _pump();

        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
        expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
      },
    );

    test('frames without a wake never send a turn', () async {
      final harness = _harness();
      await harness.controller.start();

      for (var i = 0; i < 3; i++) {
        harness.audio.addFrame();
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(harness.chat.sends, isEmpty);
      expect(harness.snapshot.phase, VoiceSessionPhase.armed);
      expect(harness.engine.accepted, hasLength(3));
    });

    test(
      'a wake with only the synthetic speech event still times out',
      () async {
        // The engine emits SpeechStarted for the wake phrase itself and the
        // first partial is the wake text. Those must reset, not cancel, the
        // no-speech timer, so walking away after the wake still expires.
        final harness = _harness(wakeTimeout: const Duration(milliseconds: 50));
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        harness.engine.emit(const SpeechStarted());
        harness.engine.emit(const TranscriptPartial('Y LOCAL'));

        await Future<void>.delayed(const Duration(milliseconds: 120));
        await _pump();

        expect(harness.snapshot.phase, VoiceSessionPhase.error);
        expect(harness.snapshot.error, contains('try again'));
        expect(harness.controller.isRestartableError, isTrue);
        expect(harness.audio.stopCalls, 0);
        expect(harness.chat.sends, isEmpty);

        await harness.controller.interrupt();
        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
      },
    );

    test(
      'a partial resets the no-speech deadline for a long utterance',
      () async {
        final harness = _harness(
          wakeTimeout: const Duration(milliseconds: 120),
        );
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        harness.engine.emit(const SpeechStarted());

        await Future<void>.delayed(const Duration(milliseconds: 80));
        harness.engine.emit(const TranscriptPartial('what is the weather'));

        // Past the original deadline but inside the deadline reset by the partial.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          harness.snapshot.phase,
          VoiceSessionPhase.capturing,
          reason: 'a non-empty partial must reset the no-speech timer',
        );

        harness.engine.emit(const TranscriptFinal('weather'));
        await _pump();

        expect(harness.snapshot.phase, VoiceSessionPhase.thinking);
        expect(harness.snapshot.error, isNull);
        expect(harness.chat.sends, ['weather']);
      },
    );

    test(
      'a wake without a final errors with a retry and interrupt re-arms',
      () async {
        // Single-use source: the wake timeout must not stop it, or interrupt
        // could not re-arm without restarting a source that refuses restart.
        final harness = _harness(
          wakeTimeout: const Duration(milliseconds: 50),
          restartable: false,
        );
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        expect(harness.snapshot.phase, VoiceSessionPhase.capturing);

        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(harness.snapshot.phase, VoiceSessionPhase.error);
        expect(harness.snapshot.error, contains('try again'));
        expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
        expect(harness.audio.stopCalls, 0);

        await harness.controller.interrupt();

        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
        expect(harness.snapshot.error, isNull);
        expect(harness.audio.startCalls, 1);
        expect(harness.audio.stopCalls, 0);
      },
    );

    test(
      'interrupt from a synchronous error listener re-arms after a wake timeout',
      () async {
        final harness = _harness(
          wakeTimeout: const Duration(milliseconds: 50),
          restartable: false,
        );
        await harness.controller.start();
        var interrupted = false;
        final listener = harness.controller.snapshots.listen((snapshot) {
          if (snapshot.phase == VoiceSessionPhase.error && !interrupted) {
            interrupted = true;
            unawaited(harness.controller.interrupt());
          }
        });
        addTearDown(listener.cancel);

        harness.engine.emit(const WakeDetected());
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await _pump();

        expect(interrupted, isTrue);
        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
        expect(harness.snapshot.error, isNull);
        expect(harness.audio.startCalls, 1);
        expect(harness.audio.stopCalls, 0);
      },
    );

    test(
      'interrupt during thinking cancels the turn and ignores late deltas',
      () async {
        final harness = _harness();
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        harness.engine.emit(const TranscriptFinal('weather'));
        await _pump();
        expect(harness.snapshot.phase, VoiceSessionPhase.thinking);

        await harness.controller.interrupt();

        expect(harness.chat.canceled, isTrue);
        expect(harness.speech.stopped, isTrue);
        expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
        expect(harness.snapshot.phase, VoiceSessionPhase.armed);

        harness.chat.addDelta('A late answer.');
        await _pump();

        expect(harness.chat.sends, ['weather']);
        expect(harness.speech.spoken, isEmpty);
        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
      },
    );

    test('interrupt during speaking stops the queue and re-arms', () async {
      final harness = _harness();
      await harness.controller.start();
      harness.engine.emit(const WakeDetected());
      harness.engine.emit(const TranscriptFinal('weather'));
      await _pump();
      harness.chat.addDelta('It is sunny.');
      await _pump();
      expect(harness.speech.spoken, ['It is sunny.']);
      expect(harness.snapshot.phase, VoiceSessionPhase.speaking);

      await harness.controller.interrupt();
      harness.speech.complete(0);
      await _pump();

      expect(harness.speech.spoken, ['It is sunny.']);
      expect(harness.chat.sends, ['weather']);
      expect(harness.snapshot.phase, VoiceSessionPhase.armed);
    });

    test('muting drops frames while armed and unmuting resumes', () async {
      final harness = _harness();
      await harness.controller.start();

      harness.audio.addFrame();
      await _pump();
      expect(harness.engine.accepted, hasLength(1));

      harness.controller.setMuted(true);
      expect(harness.snapshot.isMuted, isTrue);
      harness.audio.addFrame();
      await _pump();

      expect(harness.engine.accepted, hasLength(1));
      expect(harness.snapshot.phase, VoiceSessionPhase.armed);

      harness.controller.setMuted(false);
      harness.audio.addFrame();
      await _pump();

      expect(harness.engine.accepted, hasLength(2));
    });

    test('frames arriving while speaking are not accepted', () async {
      final harness = _harness();
      await harness.controller.start();
      harness.engine.emit(const WakeDetected());
      harness.engine.emit(const TranscriptFinal('weather'));
      await _pump();
      harness.chat.addDelta('It is sunny.');
      await _pump();
      expect(harness.snapshot.phase, VoiceSessionPhase.speaking);
      final acceptedBefore = harness.engine.accepted.length;

      harness.audio.addFrame();
      await _pump();

      expect(harness.engine.accepted, hasLength(acceptedBefore));
    });

    test('an engine error surfaces, cancels the turn and resets', () async {
      final harness = _harness();
      await harness.controller.start();

      harness.engine.emit(const VoiceEngineError('model exploded'));
      await _pump();

      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.snapshot.error, contains('model exploded'));
      expect(harness.chat.canceled, isTrue);
      expect(harness.speech.stopped, isTrue);
      expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
      // The microphone must not stay hot while frames are being dropped.
      expect(harness.audio.stopCalls, 1);

      // A repeated engine error must not re-run the teardown.
      harness.engine.emit(const VoiceEngineError('second failure'));
      await _pump();

      expect(harness.snapshot.error, contains('model exploded'));
      expect(harness.audio.stopCalls, 1);
    });

    test('a chat stream error cancels the turn and resets', () async {
      final harness = _harness();
      await harness.controller.start();
      harness.engine.emit(const WakeDetected());
      harness.engine.emit(const TranscriptFinal('weather'));
      await _pump();

      harness.chat.addError(StateError('network down'));
      await _pump();

      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.snapshot.error, contains('network down'));
      expect(harness.speech.stopped, isTrue);
      expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
    });

    test(
      'a speech error keeps the reply and re-arms instead of ending',
      () async {
        final harness = _harness();
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        harness.engine.emit(const TranscriptFinal('weather'));
        await _pump();
        harness.speech.failWith = StateError('speaker unavailable');

        harness.chat.addDelta('It is sunny.');
        await _pump();

        // A failed speaker is not a dead microphone: keep the reply on screen and
        // go back to listening so the next wake can try again.
        expect(harness.snapshot.phase, VoiceSessionPhase.armed);
        expect(harness.snapshot.error, isNull);
        expect(harness.snapshot.reply, contains('It is sunny.'));
        expect(harness.chat.canceled, isTrue);
        expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
        expect(harness.audio.stopCalls, 0);

        // The controller is still usable, not terminal.
        harness.engine.emit(const WakeDetected());
        harness.engine.emit(const TranscriptFinal('time'));
        await _pump();

        expect(harness.chat.sends, ['weather', 'time']);
        expect(harness.snapshot.phase, VoiceSessionPhase.thinking);
      },
    );

    test('an engine start failure surfaces as an error', () async {
      final harness = _harness();
      harness.engine.failStart = StateError('no models');

      await harness.controller.start();

      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.snapshot.error, contains('no models'));

      await harness.controller.interrupt();

      // Nothing was loaded, so there is no listening state to return to.
      expect(harness.snapshot.phase, VoiceSessionPhase.error);
    });

    test(
      'an event-style engine load failure keeps its error message',
      () async {
        final harness = _harness();
        harness.engine.startError = const VoiceEngineError(
          'failed to load models',
        );

        await harness.controller.start();
        await _pump();

        expect(harness.snapshot.phase, VoiceSessionPhase.error);
        expect(harness.snapshot.error, contains('failed to load models'));
        await expectLater(harness.controller.start(), throwsStateError);
      },
    );

    test('a failed start cannot be retried on the same controller', () async {
      final harness = _harness();
      harness.engine.failStart = StateError('no models');

      await harness.controller.start();
      expect(harness.snapshot.phase, VoiceSessionPhase.error);

      await expectLater(harness.controller.start(), throwsStateError);

      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.engine.startCalls, 1);
    });

    test('an audio start failure surfaces and does not re-arm', () async {
      final harness = _harness();
      harness.audio.failStart = StateError('microphone busy');

      await harness.controller.start();

      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.snapshot.error, contains('microphone busy'));

      await harness.controller.interrupt();

      // Audio never came up: re-arming would be a silently deaf session.
      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.audio.startCalls, 1);

      await expectLater(harness.controller.start(), throwsStateError);
      expect(harness.audio.startCalls, 1);
    });

    test('a fatal error stops a single-use source and cannot re-arm', () async {
      final harness = _harness(restartable: false);
      await harness.controller.start();
      harness.engine.emit(const VoiceEngineError('model exploded'));
      await _pump();

      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.audio.stopCalls, 1);

      await harness.controller.interrupt();

      // The source must not be started again after it stopped.
      expect(harness.snapshot.phase, VoiceSessionPhase.error);
      expect(harness.snapshot.error, contains('model exploded'));
      expect(harness.audio.startCalls, 1);
      expect(harness.audio.stopCalls, 1);
    });

    test(
      'a terminal error after a wake timeout stops audio and blocks re-arm',
      () async {
        final harness = _harness(
          wakeTimeout: const Duration(milliseconds: 50),
          restartable: false,
        );
        await harness.controller.start();
        harness.engine.emit(const WakeDetected());
        await Future<void>.delayed(const Duration(milliseconds: 120));

        expect(harness.snapshot.phase, VoiceSessionPhase.error);
        expect(harness.audio.stopCalls, 0);

        harness.engine.emit(const VoiceEngineError('model died'));
        await _pump();

        // The terminal error upgrades the restartable timeout.
        expect(harness.snapshot.phase, VoiceSessionPhase.error);
        expect(harness.snapshot.error, contains('model died'));
        expect(harness.audio.stopCalls, 1);

        await harness.controller.interrupt();
        expect(harness.snapshot.phase, VoiceSessionPhase.error);
        expect(harness.audio.startCalls, 1);

        // A stop/start cycle must not resurrect the dead engine either.
        await harness.controller.stop();
        expect(harness.snapshot.phase, VoiceSessionPhase.off);
        await expectLater(harness.controller.start(), throwsStateError);
      },
    );

    test('frames arriving while thinking are not accepted', () async {
      final harness = _harness();
      await harness.controller.start();
      harness.engine.emit(const WakeDetected());
      harness.engine.emit(const TranscriptFinal('weather'));
      await _pump();
      expect(harness.snapshot.phase, VoiceSessionPhase.thinking);
      final acceptedBefore = harness.engine.accepted.length;

      harness.audio.addFrame();
      await _pump();

      expect(harness.engine.accepted, hasLength(acceptedBefore));
    });

    test('an empty reply returns to armed without speaking', () async {
      final harness = _harness();
      await harness.controller.start();
      harness.engine.emit(const WakeDetected());
      harness.engine.emit(const TranscriptFinal('weather'));
      await _pump();

      await harness.chat.closeTurn();
      await _pump();

      expect(harness.snapshot.phase, VoiceSessionPhase.armed);
      expect(harness.speech.spoken, isEmpty);
      expect(harness.engine.resetCalls, greaterThanOrEqualTo(1));
    });

    test('stop mid-turn cancels chat and speech', () async {
      final harness = _harness();
      await harness.controller.start();
      harness.engine.emit(const WakeDetected());
      harness.engine.emit(const TranscriptFinal('weather'));
      await _pump();
      harness.chat.addDelta('It is sunny.');
      await _pump();
      expect(harness.snapshot.phase, VoiceSessionPhase.speaking);

      await harness.controller.stop();

      expect(harness.chat.canceled, isTrue);
      expect(harness.speech.stopped, isTrue);
      expect(harness.audio.stopCalls, 1);
      expect(harness.snapshot.phase, VoiceSessionPhase.off);
    });

    test('dispose stops the session and closes snapshots', () async {
      final harness = _harness();
      await harness.controller.start();

      await harness.controller.dispose();
      await harness.controller.dispose();
      await _pump();

      expect(harness.snapshotsClosed, isTrue);
      expect(harness.audio.stopCalls, 1);
      expect(harness.snapshot.phase, VoiceSessionPhase.off);
    });

    test('stop tears down to off and ignores further engine events', () async {
      final harness = _harness();
      await harness.controller.start();

      await harness.controller.stop();

      expect(harness.audio.stopCalls, 1);
      expect(harness.snapshot.phase, VoiceSessionPhase.off);

      harness.engine.emit(const WakeDetected());
      harness.audio.addFrame();
      await _pump();

      expect(harness.snapshot.phase, VoiceSessionPhase.off);
      expect(harness.chat.sends, isEmpty);
    });
  });
}

Future<void> _pump() => pumpEventQueue(times: 20);

_Harness _harness({
  Duration wakeTimeout = _defaultWakeTimeout,
  bool restartable = true,
}) {
  final harness = _Harness(wakeTimeout: wakeTimeout, restartable: restartable);
  addTearDown(harness.dispose);
  return harness;
}

class _Harness {
  _Harness({required Duration wakeTimeout, required bool restartable})
    : audio = _FakeAudioSource(restartable: restartable),
      engine = _FakeVoiceEngine(),
      chat = _FakeChat(),
      speech = _FakeSpeech() {
    controller = VoiceSessionController(
      audio: audio,
      engine: engine,
      chat: chat,
      speech: speech,
      wakeTimeout: wakeTimeout,
    );
    subscription = controller.snapshots.listen(
      states.add,
      onDone: () => snapshotsClosed = true,
    );
  }

  final _FakeAudioSource audio;
  final _FakeVoiceEngine engine;
  final _FakeChat chat;
  final _FakeSpeech speech;
  final states = <VoiceSessionSnapshot>[];
  var snapshotsClosed = false;

  late final VoiceSessionController controller;
  late final StreamSubscription<VoiceSessionSnapshot> subscription;

  VoiceSessionSnapshot get snapshot => states.last;

  Future<void> dispose() async {
    await controller.dispose();
    await subscription.cancel();
    await audio.close();
    await engine.close();
    await chat.closeAll();
  }
}

class _FakeAudioSource implements VoiceAudioSource {
  _FakeAudioSource({this.restartable = true});

  final bool restartable;
  final _frames = StreamController<VoiceAudioFrame>.broadcast(sync: true);
  var startCalls = 0;
  var stopCalls = 0;
  Object? failStart;

  @override
  Stream<VoiceAudioFrame> get frames => _frames.stream;

  @override
  Future<void> start() async {
    startCalls++;
    if (!restartable && stopCalls > 0) {
      throw StateError('voice source cannot restart after stop');
    }
    final failure = failStart;
    if (failure != null) throw failure;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  void addFrame() {
    _frames.add(
      VoiceAudioFrame(
        samples: Float32List(320),
        sampleRate: 16000,
        capturedAt: DateTime.now(),
      ),
    );
  }

  Future<void> close() async {
    if (!_frames.isClosed) await _frames.close();
  }
}

class _FakeVoiceEngine implements VoiceEngine {
  final _events = StreamController<VoiceEngineEvent>.broadcast(sync: true);
  final accepted = <Float32List>[];
  var startCalls = 0;
  var resetCalls = 0;
  Object? failStart;
  VoiceEngineEvent? startError;

  @override
  Stream<VoiceEngineEvent> get events => _events.stream;

  @override
  Future<void> start() async {
    startCalls++;
    final failure = failStart;
    if (failure != null) {
      failStart = null;
      throw failure;
    }
    final event = startError;
    if (event != null) {
      startError = null;
      _events.add(event);
    }
  }

  @override
  void accept(Float32List samples) {
    accepted.add(samples);
  }

  @override
  void reset() {
    resetCalls++;
  }

  @override
  Future<void> dispose() async {
    if (!_events.isClosed) await _events.close();
  }

  void emit(VoiceEngineEvent event) {
    _events.add(event);
  }

  Future<void> close() async {
    if (!_events.isClosed) await _events.close();
  }
}

class _FakeChat implements VoiceChatGateway {
  final sends = <String>[];
  final _turns = <StreamController<String>>[];
  var canceled = false;

  StreamController<String> get current => _turns.last;

  @override
  Stream<String> send(String text) {
    sends.add(text);
    final controller = StreamController<String>();
    _turns.add(controller);
    return controller.stream;
  }

  @override
  Future<void> cancel() async {
    canceled = true;
  }

  void addDelta(String delta) {
    current.add(delta);
  }

  void addError(Object error) {
    current.addError(error);
  }

  Future<void> closeTurn() => current.close();

  Future<void> closeAll() async {
    for (final turn in _turns) {
      if (!turn.isClosed) await turn.close();
    }
  }
}

class _FakeSpeech implements VoiceSpeechOutput {
  final spoken = <String>[];
  final _pending = <Completer<void>>[];
  var stopped = false;
  Object? failWith;

  @override
  Future<void> speakAndWait(String text) {
    spoken.add(text);
    final failure = failWith;
    if (failure != null) {
      failWith = null;
      return Future<void>.error(failure);
    }
    final completer = Completer<void>();
    _pending.add(completer);
    return completer.future;
  }

  @override
  Future<void> stop() async {
    stopped = true;
  }

  void complete(int index) {
    final completer = _pending[index];
    if (!completer.isCompleted) completer.complete();
  }
}
