import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localmind/features/voice_mode/data/fixture_voice_audio_source.dart';
import 'package:localmind/features/voice_mode/data/voice_engine.dart';
import 'package:localmind/features/voice_mode/data/voice_engine_config.dart';
import 'package:localmind/features/voice_mode/data/voice_model_paths.dart';
import 'package:localmind/features/voice_mode/data/voice_wake_word.dart';
import 'package:localmind/features/voice_mode/data/wav_reader.dart';

const _modelRoot = 'test/fixtures/voice/models';
const _vadModel = '$_modelRoot/vad/silero_vad.onnx';
const _asrDir = '$_modelRoot/streamingAsr';
const _kwsDir = '$_modelRoot/keywordSpotter';
const _keywordsFile = 'assets/voice/keywords.txt';
const _heyWav = 'test/fixtures/voice/hey_localmind.wav';
const _weatherWav = 'test/fixtures/voice/weather_question.wav';
const _frameSamples = 320;

const _asrFiles = [
  'encoder-epoch-99-avg-1.int8.onnx',
  'decoder-epoch-99-avg-1.int8.onnx',
  'joiner-epoch-99-avg-1.int8.onnx',
  'tokens.txt',
];

const _kwsFiles = [
  'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
  'tokens.txt',
  'bpe.model',
];

final _modelsReady =
    File(_vadModel).existsSync() &&
    _asrFiles.every((name) => File('$_asrDir/$name').existsSync()) &&
    _kwsFiles.every((name) => File('$_kwsDir/$name').existsSync()) &&
    File(_keywordsFile).existsSync() &&
    File(_heyWav).existsSync() &&
    File(_weatherWav).existsSync();

/// A test-local "Stop." clip, synthesized once at collection time.
///
/// The shared fixtures are never changed: the clips live in the system temp
/// directory and only their samples are kept. macOS `say`/`afconvert` mirror
/// the commands in `tool/voice_fixtures.sh`.
final Float32List? _stopSamples = _modelsReady
    ? _synthesizeClip('[[slnc 100]]Stop.')
    : null;

final String? _stopSkip = _stopSamples == null
    ? 'Needs macOS say/afconvert to synthesize a test-local "Stop" clip'
    : null;

void main() {
  group('wake fragment gate', () {
    test('treats known two-word wake tails as fragments', () {
      expect(stripLeadingWakeTokens('local mind'), '');
      expect(stripLeadingWakeTokens('hey local'), '');
      expect(stripLeadingWakeTokens('hey local mind'), '');
      // A bare prefix that is not a known wake run is left alone; the ASR
      // supplies the full phrase inside the 2 s pre-roll.
      expect(stripLeadingWakeTokens('y local'), isNull);
      expect(stripLeadingWakeTokens('hay local'), isNull);
    });

    test('keeps one-word commands', () {
      expect(stripLeadingWakeTokens('stop'), isNull);
      expect(stripLeadingWakeTokens('louder'), isNull);
      // `find` is only special-cased as the whole wake-segment transcript.
      expect(stripLeadingWakeTokens('find'), isNull);
      expect(stripLeadingWakeTokens('find the weather'), isNull);
    });

    test('strips the wake phrase and keeps the remainder', () {
      expect(stripLeadingWakeTokens('local mind stop'), 'stop');
      expect(stripLeadingWakeTokens('Hey LocalMind, stop'), 'stop');
      expect(
        stripLeadingWakeTokens("Y LOCAL MIND What's the weather?"),
        "What's the weather?",
      );
      expect(stripLeadingWakeTokens('Hey, local!'), '');
      expect(stripLeadingWakeTokens('what is the weather'), isNull);
    });

    test('does not consume a wake word that starts a real command', () {
      expect(stripLeadingWakeTokens('local weather'), isNull);
      expect(stripLeadingWakeTokens('mind stop'), isNull);
      // The full phrase is stripped, the following command word is kept.
      expect(
        stripLeadingWakeTokens('Hey LocalMind, local weather'),
        'local weather',
      );
      expect(
        stripLeadingWakeTokens('Hey LocalMind, mind the gap'),
        'mind the gap',
      );
    });

    test('treats an all-wake-token segment as a fragment', () {
      // A pause can split the phrase into any of these tails; none is a turn.
      expect(isWakeOnlyFragment('Y LOCAL'), isTrue);
      expect(isWakeOnlyFragment('HAY LOCAL'), isTrue);
      expect(isWakeOnlyFragment('MIND'), isTrue);
      expect(isWakeOnlyFragment('LOCAL'), isTrue);
      // The observed keyword-spotter pre-roll blip.
      expect(isWakeOnlyFragment('find'), isTrue);
      // A command word makes it a real turn, even when it starts with a wake
      // token.
      expect(isWakeOnlyFragment('local weather'), isFalse);
      expect(isWakeOnlyFragment('mind stop'), isFalse);
      expect(isWakeOnlyFragment('stop'), isFalse);
    });

    test('drops pre-wake speech from the first segment', () {
      final detector = PhraseWakeWordDetector();
      // The pinned ASR only receives a sub-second slice before the wake inside
      // the 2 s ring, so the combined side-talk fixture cannot reproduce this
      // transcript end to end. The decision is covered directly.
      expect(
        segmentTurnText(
          "WHAT'S THE WEATHER IN SAN FRANCISCO Y LOCAL MIND STOP",
          firstSegment: true,
          detector: detector,
        ),
        'STOP',
      );
      expect(
        segmentTurnText('Y LOCAL', firstSegment: true, detector: detector),
        isNull,
      );
      expect(
        segmentTurnText('stop', firstSegment: true, detector: detector),
        'stop',
      );
      // A repeated wake phrase on a later segment is not a turn either.
      expect(
        segmentTurnText(
          'Y LOCAL MIND',
          firstSegment: false,
          detector: detector,
        ),
        isNull,
      );
      // A later pause can also finalise only wake tokens. `MIND` has no full
      // phrase to strip, so without the fragment guard it would be sent as a
      // spurious turn.
      expect(
        segmentTurnText('LOCAL MIND', firstSegment: false, detector: detector),
        isNull,
      );
      expect(
        segmentTurnText('MIND', firstSegment: false, detector: detector),
        isNull,
      );
      expect(
        segmentTurnText('stop', firstSegment: false, detector: detector),
        'stop',
      );
      expect(
        segmentTurnText(
          'Y LOCAL MIND STOP',
          firstSegment: false,
          detector: detector,
        ),
        'STOP',
      );
    });
  });

  if (!_modelsReady) {
    test(
      'voice engine wakes and transcribes',
      () {},
      skip: 'Missing voice models or fixtures; run tool/fetch_voice_models.sh',
    );
    return;
  }

  for (final mode in VoiceWakeMode.values) {
    test(
      'wakes, transcribes and re-arms in ${mode.name} mode',
      () => _runEngineScenario(mode),
      timeout: const Timeout(Duration(minutes: 3)),
    );
    test(
      'keeps a continuous same-utterance question in ${mode.name} mode',
      () => _runContinuousScenario(
        mode,
        _continuousFixtureSamples(),
        expected: 'weather',
      ),
      timeout: const Timeout(Duration(minutes: 3)),
    );
    test(
      'wake hand-off stays live after four seconds of armed silence for '
      'weather in ${mode.name} mode',
      () => _runContinuousScenario(
        mode,
        _delayedWeatherSamples(),
        expected: 'weather',
      ),
      timeout: const Timeout(Duration(minutes: 3)),
    );
    test(
      'keeps a one-word continuous command in ${mode.name} mode',
      () => _runContinuousScenario(
        mode,
        _continuousStopSamples(),
        expected: 'stop',
      ),
      skip: _stopSkip,
      timeout: const Timeout(Duration(minutes: 3)),
    );
    test(
      'wake hand-off stays live after four seconds of armed silence in '
      '${mode.name} mode',
      () =>
          _runContinuousScenario(mode, _delayedStopSamples(), expected: 'stop'),
      skip: _stopSkip,
      timeout: const Timeout(Duration(minutes: 3)),
    );
    test(
      'ignores side talk before the wake in ${mode.name} mode',
      () => _runContinuousScenario(
        mode,
        _sideTalkStopSamples(mode),
        expected: 'stop',
        exact: true,
        forbidden: const ['weather', 'francisco'],
      ),
      skip: _stopSkip,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  test(
    'suppresses a wake-only first segment split by a pause and keeps the stop',
    _runSplitWakeScenario,
    skip: _stopSkip,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

Future<void> _runEngineScenario(VoiceWakeMode mode) async {
  final engine = SherpaVoiceEngine(
    config: _config(mode),
    nativeLibraryPath: _nativeLibraryDir(),
  );
  addTearDown(engine.dispose);

  final events = <VoiceEngineEvent>[];
  final errors = <String>[];
  final finalTexts = <String>[];
  final firstFinal = Completer<String>();
  final secondFinal = Completer<String>();

  final subscription = engine.events.listen((event) {
    events.add(event);
    switch (event) {
      case VoiceEngineError(:final message):
        errors.add(message);
      case TranscriptFinal(:final text):
        finalTexts.add(text);
        if (finalTexts.length == 1 && !firstFinal.isCompleted) {
          firstFinal.complete(text);
        } else if (finalTexts.length == 2 && !secondFinal.isCompleted) {
          secondFinal.complete(text);
        }
      default:
        break;
    }
  });
  addTearDown(subscription.cancel);

  await engine.start();
  await _replay(engine);

  final firstText = await firstFinal.future.timeout(
    const Duration(seconds: 90),
  );
  expect(errors, isEmpty, reason: 'the engine reported an error');
  expect(firstText.toLowerCase(), contains('weather'));

  final wakeIndex = events.indexWhere((event) => event is WakeDetected);
  final speechIndex = events.indexWhere((event) => event is SpeechStarted);
  final finalIndex = events.indexWhere(
    (event) =>
        event is TranscriptFinal &&
        event.text.toLowerCase().contains('weather'),
  );
  expect(wakeIndex, greaterThanOrEqualTo(0), reason: 'no wake was detected');
  expect(
    speechIndex,
    greaterThan(wakeIndex),
    reason: 'SpeechStarted must follow WakeDetected',
  );
  expect(
    finalIndex,
    greaterThan(speechIndex),
    reason: 'the weather transcript must follow SpeechStarted',
  );

  engine.reset();
  await _replay(engine);

  final secondText = await secondFinal.future.timeout(
    const Duration(seconds: 90),
  );
  expect(secondText.toLowerCase(), contains('weather'));
  expect(
    events.whereType<WakeDetected>().length,
    greaterThanOrEqualTo(2),
    reason: 'reset() must re-arm wake detection for a second replay',
  );
  expect(errors, isEmpty);
}

/// Replays both fixtures and appends 2 s of silence so the final segment ends.
Future<void> _replay(SherpaVoiceEngine engine) async {
  final source = FixtureVoiceAudioSource([_heyWav, _weatherWav]);
  final done = Completer<void>();
  final subscription = source.frames.listen(
    (frame) => engine.accept(frame.samples),
    onDone: done.complete,
  );
  await source.start();
  await done.future;
  await subscription.cancel();

  final silence = Float32List(_frameSamples);
  for (var i = 0; i < 100; i++) {
    engine.accept(silence);
  }
}

/// One unbroken utterance: the wake phrase runs straight into [expected].
Future<void> _runContinuousScenario(
  VoiceWakeMode mode,
  Float32List samples, {
  required String expected,
  bool exact = false,
  List<String> forbidden = const [],
}) async {
  final engine = SherpaVoiceEngine(
    config: _config(mode),
    nativeLibraryPath: _nativeLibraryDir(),
  );
  addTearDown(engine.dispose);

  final events = <VoiceEngineEvent>[];
  final errors = <String>[];
  final finalCompleter = Completer<String>();
  final subscription = engine.events.listen((event) {
    events.add(event);
    switch (event) {
      case VoiceEngineError(:final message):
        errors.add(message);
      case TranscriptFinal(:final text):
        if (!finalCompleter.isCompleted) {
          finalCompleter.complete(text);
        }
      default:
        break;
    }
  });
  addTearDown(subscription.cancel);

  await engine.start();
  _feedSamples(engine, samples);

  final text = await finalCompleter.future.timeout(const Duration(seconds: 90));
  expect(errors, isEmpty, reason: 'the engine reported an error');
  final normalized = text.toLowerCase().trim();
  if (exact) {
    expect(
      normalized,
      expected,
      reason: 'the final must hold only the command',
    );
  } else {
    expect(
      normalized,
      contains(expected),
      reason: 'the continuous command was swallowed',
    );
  }
  // The engine owns stripping, including the keyword-spotter pre-roll tail;
  // no wake token should reach the final transcript.
  expect(normalized, isNot(contains('local')));
  expect(normalized, isNot(contains('mind')));
  if (expected == 'weather') {
    // Stripping keeps the original wording, not the normalized "what s".
    expect(normalized, contains("what's"));
  }
  for (final word in forbidden) {
    expect(
      normalized,
      isNot(contains(word)),
      reason: 'pre-wake side talk leaked into the transcript',
    );
  }

  final wakeIndex = events.indexWhere((event) => event is WakeDetected);
  final speechIndex = events.indexWhere((event) => event is SpeechStarted);
  final finalIndex = events.indexWhere(
    (event) =>
        event is TranscriptFinal && event.text.toLowerCase().contains(expected),
  );
  expect(wakeIndex, greaterThanOrEqualTo(0));
  expect(speechIndex, greaterThan(wakeIndex));
  expect(finalIndex, greaterThan(speechIndex));
}

/// Keyword mode: the wake fixture cut after "Hey Local", a pause, then "Stop.".
///
/// The keyword spotter still fires on the truncated phrase inside the pause,
/// and the pause exceeds VAD's minSilenceSeconds, so the recognizer finalises a
/// wake-only first segment (`Y LOCAL`) before the command arrives. The engine
/// must suppress that segment and keep capturing; otherwise the command is
/// dropped.
Future<void> _runSplitWakeScenario() async {
  final engine = SherpaVoiceEngine(
    config: _config(VoiceWakeMode.keywordSpotter),
    nativeLibraryPath: _nativeLibraryDir(),
  );
  addTearDown(engine.dispose);

  final events = <VoiceEngineEvent>[];
  final errors = <String>[];
  final finals = <String>[];
  final finalCompleter = Completer<String>();
  final subscription = engine.events.listen((event) {
    events.add(event);
    switch (event) {
      case VoiceEngineError(:final message):
        errors.add(message);
      case TranscriptFinal(:final text):
        finals.add(text);
        if (!finalCompleter.isCompleted) {
          finalCompleter.complete(text);
        }
      default:
        break;
    }
  });
  addTearDown(subscription.cancel);

  await engine.start();
  _feedSamples(engine, _splitWakeStopSamples());

  final text = await finalCompleter.future.timeout(const Duration(seconds: 90));
  expect(errors, isEmpty, reason: 'the engine reported an error');
  expect(
    text.toLowerCase().trim(),
    'stop',
    reason: 'the wake-only segment swallowed the command',
  );

  // The pause must really split the wake phrase; otherwise this test proves
  // nothing about the wake-only gate.
  expect(
    events.whereType<SpeechEnded>().length,
    greaterThanOrEqualTo(2),
    reason: 'the pause was supposed to finalise a wake-only first segment',
  );
  final firstSegmentEnd = events.indexWhere((event) => event is SpeechEnded);
  final firstPartials = events
      .take(firstSegmentEnd)
      .whereType<TranscriptPartial>()
      .map((event) => PhraseWakeWordDetector.normalize(event.text));
  expect(
    firstPartials,
    anyElement(
      predicate<String>(
        (text) =>
            text.isNotEmpty &&
            text
                .split(' ')
                .every(
                  const {
                    'hey',
                    'hay',
                    'hi',
                    'y',
                    'local',
                    'mind',
                    'localmind',
                  }.contains,
                ),
      ),
    ),
    reason: 'the first segment should have held only wake tokens',
  );
  expect(
    finals.map((text) => text.toLowerCase().trim()).toList(),
    ['stop'],
    reason: 'the wake-only segment must not become a turn',
  );
}

/// Feeds [samples] in 20 ms frames, then 2 s of silence for the endpoint.
void _feedSamples(SherpaVoiceEngine engine, Float32List samples) {
  for (var start = 0; start < samples.length; start += _frameSamples) {
    engine.accept(
      Float32List.sublistView(
        samples,
        start,
        math.min(start + _frameSamples, samples.length),
      ),
    );
  }
  final silence = Float32List(_frameSamples);
  for (var i = 0; i < 100; i++) {
    engine.accept(silence);
  }
}

/// "Hey LocalMind" followed immediately by the weather question.
Float32List _continuousFixtureSamples() {
  final hey = readWav16kMono(File(_heyWav).readAsBytesSync()).samples;
  // Trim the weather clip's lead-in so no VAD-detectable pause separates the
  // wake phrase from the question.
  final weather = _trimSilence(
    readWav16kMono(File(_weatherWav).readAsBytesSync()).samples,
  );
  return _concat(hey, weather);
}

/// Four seconds of silence, then the wake+weather utterance.
///
/// Proves the sliding pre-roll evicts long armed silence. Uses only the shared
/// fixtures, so it runs on every host with models.
Float32List _delayedWeatherSamples() {
  final silence = Float32List(16000 * 4);
  return _concat(silence, _continuousFixtureSamples());
}

/// "Hey LocalMind" followed immediately by a one-word "Stop".
Float32List _continuousStopSamples() {
  final hey = readWav16kMono(File(_heyWav).readAsBytesSync()).samples;
  return _concat(hey, _stopSamples!);
}

/// Four seconds of armed silence, then the wake+stop utterance.
///
/// The fixture-based delayed-weather test covers eviction everywhere; this
/// STOP variant additionally needs macOS TTS for the test-local "Stop" clip.
Float32List _delayedStopSamples() {
  final silence = Float32List(16000 * 4);
  return _concat(silence, _continuousStopSamples());
}

/// "Hey, local" from the committed fixture, a pause, then "Stop.".
///
/// The wake fixture is cut where the streaming ASR finalises exactly `Y LOCAL`
/// (the observed truncated "Hey Local"); the cut point was probed against the
/// pinned model, not picked from the waveform. The pause is longer than VAD's
/// 0.5 s `minSilenceSeconds`, so the first segment ends on that wake-only
/// transcript before the command arrives, while the keyword spotter's chunk
/// lookahead still fires inside the pause.
Float32List _splitWakeStopSamples() {
  final hey = readWav16kMono(File(_heyWav).readAsBytesSync()).samples;
  final wakeOnly = Float32List.fromList(Float32List.sublistView(hey, 0, 22000));
  final pause = Float32List(16000 * 700 ~/ 1000);
  return _concat(_concat(wakeOnly, pause), _stopSamples!);
}

/// Side conversation running into the wake phrase, then "Stop".
///
/// Keyword mode uses a 0.4 s gap, below VAD's 0.5 s `minSilenceSeconds`, so the
/// side talk and the wake share one VAD segment and no armed segment end can
/// clear the ring. The engine must still emit only `STOP`.
///
/// The pinned ASR only receives the last ~0.4 s of the weather tail inside the
/// 2 s ring and drops that partial word, so this fixture cannot reproduce the
/// pre-wake transcript end to end; the anywhere-strip decision it feeds is
/// covered directly by the `segmentTurnText` test. Phrase mode cannot wake on a
/// phrase embedded in an ongoing utterance (its detector is anchored at the
/// start of the partial), so it keeps a 0.7 s gap and relies on the armed
/// transcriber reset to drop the side-talk segment.
Float32List _sideTalkStopSamples(VoiceWakeMode mode) {
  final sideTalk = _trimSilence(
    readWav16kMono(File(_weatherWav).readAsBytesSync()).samples,
  );
  final gapMilliseconds = mode == VoiceWakeMode.keywordSpotter ? 400 : 700;
  final pause = Float32List(16000 * gapMilliseconds ~/ 1000);
  return _concat(_concat(sideTalk, pause), _continuousStopSamples());
}

Float32List _concat(Float32List first, Float32List second) {
  final out = Float32List(first.length + second.length);
  out.setAll(0, first);
  out.setAll(first.length, second);
  return out;
}

/// Removes leading and trailing silence, keeping ~40 ms of context.
Float32List _trimSilence(Float32List samples) {
  var first = 0;
  while (first < samples.length && samples[first].abs() < 0.005) {
    first++;
  }
  if (first == samples.length) {
    return samples;
  }
  first = math.max(0, first - _frameSamples * 2);

  var last = samples.length - 1;
  while (last > first && samples[last].abs() < 0.005) {
    last--;
  }
  last = math.min(samples.length - 1, last + _frameSamples * 2);
  return Float32List.sublistView(samples, first, last + 1);
}

/// Synthesizes a test-local clip with the same tools as the fixture script.
/// Returns null when the tools are unavailable.
Float32List? _synthesizeClip(String text) {
  if (!Platform.isMacOS) {
    return null;
  }
  final say = File('/usr/bin/say');
  final afconvert = File('/usr/bin/afconvert');
  if (!say.existsSync() || !afconvert.existsSync()) {
    return null;
  }

  final tempDir = Directory.systemTemp.createTempSync('voice_engine_tts_');
  try {
    final aiff = '${tempDir.path}/clip.aiff';
    final wav = '${tempDir.path}/clip.wav';
    final synth = Process.runSync(say.path, [
      '-v',
      'Samantha',
      '-o',
      aiff,
      text,
    ]);
    if (synth.exitCode != 0) {
      return null;
    }
    final convert = Process.runSync(afconvert.path, [
      '-f',
      'WAVE',
      '-d',
      'LEI16@16000',
      '-c',
      '1',
      aiff,
      wav,
    ]);
    if (convert.exitCode != 0 || !File(wav).existsSync()) {
      return null;
    }
    return _trimSilence(readWav16kMono(File(wav).readAsBytesSync()).samples);
  } on Object {
    return null;
  } finally {
    try {
      tempDir.deleteSync(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup of the temp clip.
    }
  }
}

VoiceEngineConfig _config(VoiceWakeMode mode) {
  return VoiceEngineConfig(
    paths: const VoiceModelPaths(
      vad: _vadModel,
      asrEncoder: '$_asrDir/encoder-epoch-99-avg-1.int8.onnx',
      asrDecoder: '$_asrDir/decoder-epoch-99-avg-1.int8.onnx',
      asrJoiner: '$_asrDir/joiner-epoch-99-avg-1.int8.onnx',
      asrTokens: '$_asrDir/tokens.txt',
      kwsEncoder: '$_kwsDir/encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsDecoder: '$_kwsDir/decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsJoiner: '$_kwsDir/joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
      kwsTokens: '$_kwsDir/tokens.txt',
      kwsBpe: '$_kwsDir/bpe.model',
      keywords: _keywordsFile,
    ),
    wakeMode: mode,
    keywordsFile: _keywordsFile,
  );
}

/// The directory with the macOS sherpa-onnx library, or null elsewhere.
///
/// `flutter test` does not build native plugins, so the engine isolate cannot
/// resolve the library from the default plugin path.
String? _nativeLibraryDir() {
  if (!Platform.isMacOS) {
    return null;
  }
  final configFile = File('.dart_tool/package_config.json');
  final config =
      jsonDecode(configFile.readAsStringSync()) as Map<String, dynamic>;
  final packages = config['packages'] as List<dynamic>;
  final plugin = packages.cast<Map<String, dynamic>>().firstWhere(
    (package) => package['name'] == 'sherpa_onnx_macos',
  );
  final root = configFile.parent.uri.resolve(plugin['rootUri'] as String);
  final packageRoot = Directory.fromUri(root);
  final libraryDir = Directory.fromUri(packageRoot.uri.resolve('macos/'));
  return libraryDir.path;
}
