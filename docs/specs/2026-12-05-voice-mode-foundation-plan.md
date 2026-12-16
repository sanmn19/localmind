# Local Voice Loop Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** Build the hands-free Android voice loop — wake phrase, on-device VAD/ASR, spoken replies, re-arming — over the existing chat and TTS, with voice-mode tool auto-approval.

**Architecture:** A native `AudioRecord` bridge streams 16 kHz PCM to a Dart engine isolate running sherpa-onnx VAD, keyword spotting and streaming ASR. A testable `VoiceSessionController` owns the armed → capturing → thinking → speaking state machine and talks to the existing `ChatNotifier` and `TtsNotifier` through small interfaces. Riverpod wires it into the existing voice overlay.

**Tech Stack:** Flutter/Dart, Riverpod, `sherpa_onnx` 1.13.x, Kotlin `AudioRecord` + AEC/NS, existing `just_audio`/`flutter_tts` TTS, `dio`, `archive`, `cryptography`.

**Spec:** `docs/specs/2026-12-05-voice-mode-design.md`

**Scope:** This is plan 1 of 3 (foundation). Speaker-aware turns and the Android Auto surface are separate plans; this plan must leave their seams intact but must not implement them. The optional follow-up window is also deferred: this plan requires the wake phrase for every turn.

## Global Constraints

- Android first. iOS/macOS keep the current tap-to-send voice mode; no platform-STT fallback on Android.
- All audio processing is local; only the selected chat server/model is used for replies.
- Capture is 16 kHz mono PCM16, 20 ms frames (320 samples / 640 bytes).
- Wake phrase is **"Hey LocalMind"**.
- Tool calls are auto-approved for the whole voice session; the overlay shows a persistent warning and a stop control.
- Half-duplex in this plan: no microphone frames are processed while TTS speaks. AEC barge-in is out of scope.
- No raw audio is persisted. Models are downloaded on demand and verified by SHA-256.
- Follow repo style: two-space indent, `dart format`, Riverpod notifiers, named `StatelessWidget` components, HugeIcons, Cue for motion, `_test.dart` tests.
- A feature imports only itself and `core/`, never a sibling feature. Shared tar extraction moves to `core/utils/archive_utils.dart`; voice mode must not import the TTS feature's downloader.

## Review Focus

- A wake phrase in road noise may be missed: the session must time out with a visible retry, never hang silently. (Task 8)
- A passenger talking after the wake phrase without addressing the assistant must not send: the endpoint/timeout behavior is pinned. (Task 8)
- TTS echo must not become a new turn: frames are ignored while speaking. (Task 8)
- A download interrupted mid-file, or a checksum mismatch, must leave no half-installed model usable. (Task 1)
- Stop pressed mid-reply must cancel both the chat stream and TTS, with no duplicate send and a clean re-arm. (Task 8)

---

### Task 1: Pinned voice model catalog and downloader

**Files:**
- Create: `lib/features/voice_mode/data/voice_model_catalog.dart`
- Create: `lib/features/voice_mode/data/voice_model_downloader.dart`
- Create: `lib/core/utils/archive_utils.dart` (move `extractTarBz2` here from the TTS downloader)
- Modify: `lib/features/tts/data/sherpa_bundle_downloader.dart`, `piper_tts_downloader.dart`, `kitten_tts_downloader.dart` (import the core helper; no behavior change)
- Test: `test/features/voice_mode/data/voice_model_catalog_test.dart`
- Test: `test/features/voice_mode/data/voice_model_downloader_test.dart`

**Interfaces:**
- Consumes: `extractTarBz2` from `lib/core/utils/archive_utils.dart`; `cryptography`'s `Sha256`; `path_provider`.
- Produces:
  - `enum VoiceModelId { vad, keywordSpotter, streamingAsr }`
  - `class VoiceModelFile { String name; Uri url; int sizeBytes; String sha256; }`
  - `class VoiceModelSpec { VoiceModelId id; String displayName; List<VoiceModelFile> files; VoiceModelFile? archive; String? archiveRoot; List<String> requiredFiles; String license; }`
  - `const Map<VoiceModelId, VoiceModelSpec> voiceModelCatalog`
  - `abstract class VoiceModelFetcher { Future<void> download(Uri url, File destination, {void Function(int received, int total)? onProgress}); }`
  - `class VoiceModelDownloader { Future<Directory> modelDir(VoiceModelId id); Future<bool> isInstalled(VoiceModelId id); Future<void> install(VoiceModelId id, {void Function(double progress)? onProgress}); Future<void> delete(VoiceModelId id); }`

- [x] **Step 1: Write the failing catalog test**

Assert exact pinned values: VAD `silero_vad.onnx` 643854 bytes, SHA-256 `9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6`; ASR encoder 42845182 / `3810755ce7c3ab26b42a8bcf39d191308fa27fb0f53358823ba46141d03b7eb3`; decoder 539499 / `21e2a2acd961b3ac72f55be2f10f1a285e1b0b0ba010d7c0b6eab141411b163c`; joiner 259572 / `e085d73b593cf9b0707f370dbd656d58327d3fe36d80d849202ef81df02cb01e`; tokens 5048 / `49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb`.

```dart
test('ASR files are pinned to the int8 20M model', () {
  final asr = voiceModelCatalog[VoiceModelId.streamingAsr]!;
  expect(asr.files.map((f) => f.name).toSet(), {
    'encoder-epoch-99-avg-1.int8.onnx',
    'decoder-epoch-99-avg-1.int8.onnx',
    'joiner-epoch-99-avg-1.int8.onnx',
    'tokens.txt',
  });
  expect(asr.files.first.sha256, startsWith('3810755c'));
});
```

KWS archive: `sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2`, 17626723 bytes, SHA-256 `f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a`; archive root `sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01/`; required files `encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx` (4807159 / `1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678`), `decoder-...int8.onnx` (277985 / `e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a`), `joiner-...int8.onnx` (163380 / `eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c`), `tokens.txt` (5006 / `fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53`), `bpe.model` (`c8a2a0129c4ab8e463164c142f82d25649661b122c8cd0b7aab5c9e80b90ad24`).

- [x] **Step 2: Run the catalog test to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/voice_model_catalog_test.dart`
Expected: FAIL, `voiceModelCatalog` undefined.

- [x] **Step 3: Implement the catalog**

Use the ASR Hugging Face URLs (`https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-20M-2023-02-17/resolve/main/<file>`), the VAD GitHub release URL, and the KWS GitHub release archive URL. `license: 'Apache-2.0'`. `displayName`: “Voice activity”, “Wake phrase”, “Speech recognition (small English)”.

- [x] **Step 4: Write the failing downloader test**

Use a `_FakeFetcher` that writes deterministic bytes to the destination, plus a temporary root. Cover: a successful ASR install writes four files and `isInstalled` is true; a file with a wrong SHA leaves the model dir absent and `isInstalled` false; a KWS archive with a tiny generated `.tar.bz2` extracts and verifies. Build the tiny tar with `TarEncoder`/`BZip2Encoder` in the test. Also assert `delete` removes the directory.

- [x] **Step 5: Run the downloader test to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/voice_model_downloader_test.dart`
Expected: FAIL, downloader undefined.

- [x] **Step 6: Implement the downloader**

Install files into `getApplicationSupportDirectory()/voice_models/<id.name>/`. Download each file to `<file>.part`, verify with `final sink = Sha256().newHashSink(); ... sink.add(chunk); sink.close(); final digest = await sink.hash();`, then rename. For an archive: download to a temp file, verify the archive SHA, `extractTarBz2`, verify each required file, then move the extracted root into place. On any error delete the whole model directory and rethrow. Progress is `bytesDone / bytesTotal`; total includes each file size.

- [x] **Step 7: Move the shared tar helper to core and verify TTS still compiles**

Move `extractTarBz2` (and its private `_extractTarBz2Sync`) to `lib/core/utils/archive_utils.dart`; update the three TTS downloaders to import it. Run `fvm flutter analyze` and any TTS downloader tests. The extraction behavior must not change.

- [x] **Step 8: Run both voice model tests and commit**

Run: `fvm flutter test test/features/voice_mode/data/voice_model_catalog_test.dart test/features/voice_mode/data/voice_model_downloader_test.dart`
Expected: PASS.

```bash
git add lib/features/voice_mode/data/voice_model_catalog.dart lib/features/voice_mode/data/voice_model_downloader.dart lib/core/utils/archive_utils.dart lib/features/tts/data/ test/features/voice_mode/data/
git commit -m "feat(voice): pinned on-device model catalog and downloader"
```

---

### Task 2: WAV fixtures, reader, and fixture audio source

**Files:**
- Create: `tool/voice_fixtures.sh`
- Create: `test/fixtures/voice/hey_localmind.wav`, `test/fixtures/voice/weather_question.wav` (generated, committed)
- Create: `lib/features/voice_mode/data/wav_reader.dart`
- Create: `lib/features/voice_mode/data/fixture_voice_audio_source.dart`
- Create: `lib/features/voice_mode/data/voice_audio_source.dart`
- Test: `test/features/voice_mode/data/wav_reader_test.dart`
- Test: `test/features/voice_mode/data/fixture_voice_audio_source_test.dart`

**Interfaces:**
- Produces:
  - `class VoiceAudioFrame { Float32List samples; int sampleRate; DateTime capturedAt; }`
  - `abstract class VoiceAudioSource { Stream<VoiceAudioFrame> get frames; Future<void> start(); Future<void> stop(); }`
  - `class WavData { int sampleRate; Float32List samples; }`
  - `WavData readWav16kMono(Uint8List bytes)`
  - `class FixtureVoiceAudioSource implements VoiceAudioSource { FixtureVoiceAudioSource(List<String> wavPaths, {Duration frameDuration = const Duration(milliseconds: 20), bool realTime = false}); }`

- [x] **Step 1: Add the fixture script**

```bash
#!/usr/bin/env bash
set -euo pipefail
out="$(dirname "$0")/../test/fixtures/voice"
mkdir -p "$out"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
say -v Samantha -o "$tmp/hey.aiff" "Hey LocalMind"
say -v Samantha -o "$tmp/q.aiff" "What is the weather in San Francisco?"
afconvert -f WAVE -d LEI16@16000 -c 1 "$tmp/hey.aiff" "$out/hey_localmind.wav"
afconvert -f WAVE -d LEI16@16000 -c 1 "$tmp/q.aiff" "$out/weather_question.wav"
```

Run it once on macOS; commit the two WAVs (each under ~200 KB).

- [x] **Step 2: Write the failing WAV reader test**

Parse `hey_localmind.wav`; assert `sampleRate == 16000`, mono, duration 1–4 s, and at least one sample with `abs() > 0.01`. Assert a truncated header throws `FormatException`.

- [x] **Step 3: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/wav_reader_test.dart`
Expected: FAIL, reader undefined.

- [x] **Step 4: Implement the pure-Dart WAV reader**

Support PCM16 little-endian WAV only, 16 kHz mono, `fmt ` and `data` chunks; convert `int16` to `float` by `/ 32768.0`.

- [x] **Step 5: Write the failing fixture source test**

With `realTime: false`, 100 ms of audio emits five 20 ms frames and completes; each frame has 320 samples; the first frame’s samples equal the WAV’s first 320 samples. With `realTime: true`, assert it does not emit all frames synchronously (a 20 ms delay is observable with a short timeout). Assert `start` twice is idempotent.

- [x] **Step 6: Run it to verify it fails, implement the source, then run both tests**

`FixtureVoiceAudioSource` reads the WAVs at construction, concatenates with 300 ms silence between files, and emits `VoiceAudioFrame`s. `stop` cancels the timer and closes the stream. Run:
`fvm flutter test test/features/voice_mode/data/wav_reader_test.dart test/features/voice_mode/data/fixture_voice_audio_source_test.dart`
Expected: PASS.

- [x] **Step 7: Commit**

```bash
git add tool/voice_fixtures.sh test/fixtures/voice lib/features/voice_mode/data/wav_reader.dart lib/features/voice_mode/data/fixture_voice_audio_source.dart lib/features/voice_mode/data/voice_audio_source.dart test/features/voice_mode/data/
git commit -m "test(voice): local WAV fixtures and fixture audio source"
```

---

### Task 3: sherpa VAD wrapper

**Files:**
- Create: `lib/features/voice_mode/data/voice_vad.dart`
- Create: `lib/features/voice_mode/data/voice_model_paths.dart`
- Create: `tool/fetch_voice_models.sh`
- Test: `test/features/voice_mode/data/voice_vad_test.dart`
- Test: `test/features/voice_mode/data/voice_model_paths_test.dart`

**Interfaces:**
- Consumes: `VoiceModelCatalog`, `VoiceModelDownloader`, `readWav16kMono`, `sherpa_onnx` VAD.
- Produces:
  - `class VoiceModelPaths { String vad; String asrEncoder; String asrDecoder; String asrJoiner; String asrTokens; String kwsEncoder; String kwsDecoder; String kwsJoiner; String kwsTokens; String kwsBpe; String keywords; }`
  - `class VoiceVad { VoiceVad({required String modelPath, double threshold = 0.5, double minSilenceSeconds = 0.5, double minSpeechSeconds = 0.25}); bool accept(Float32List samples); Float32List? takeSegment(); void reset(); void dispose(); }`

- [x] **Step 1: Add the local model fetch script**

`tool/fetch_voice_models.sh` downloads the pinned files into `test/fixtures/voice/models/` using the same URLs and verifies with `shasum -a 256`. It must be idempotent. Add `test/fixtures/voice/models/` to `.gitignore`.

- [x] **Step 2: Write the failing VAD test**

Skip unless `test/fixtures/voice/models/vad/silero_vad.onnx` exists. Feed `hey_localmind.wav` in 320-sample chunks; assert `accept` becomes true at least once and `takeSegment()` returns more than 0.5 s of samples. Feed 1 s of zeros; assert no segment. Use `sherpa_onnx.initBindings()` once.

- [x] **Step 3: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/voice_vad_test.dart`
Expected: FAIL (or skip cleanly when models are absent).

- [x] **Step 4: Implement the wrapper**

Use `VadModelConfig(sileroVad: SileroVadModelConfig(model: modelPath, threshold: ..., minSilenceDuration: ..., minSpeechDuration: ..., maxSpeechDuration: 10.0), sampleRate: 16000, numThreads: 1, provider: 'cpu')`. `accept` feeds samples and returns `vad.isSpeechDetected`; when `vad.hasSegment` is true, drain `vad.front` segments and keep the last one in `_segment`; `takeSegment` returns and clears it.

- [x] **Step 5: Run the test, then commit**

Run: `fvm flutter test test/features/voice_mode/data/voice_vad_test.dart`
Expected: PASS with models, SKIP without.

```bash
git add lib/features/voice_mode/data/voice_vad.dart lib/features/voice_mode/data/voice_model_paths.dart tool/fetch_voice_models.sh .gitignore test/features/voice_mode/data/
git commit -m "feat(voice): sherpa voice activity detector"
```

---

### Task 4: Streaming ASR wrapper

**Files:**
- Create: `lib/features/voice_mode/data/voice_transcriber.dart`
- Test: `test/features/voice_mode/data/voice_transcriber_test.dart`

**Interfaces:**
- Produces:
  - `class VoiceTranscriber { VoiceTranscriber({required String encoder, required String decoder, required String joiner, required String tokens}); void accept(Float32List samples, {required int sampleRate}); String get partial; String finalize(); bool get isEndpoint; void reset(); void dispose(); }`

- [x] **Step 1: Write the failing transcriber test**

Skip without models. Feed `weather_question.wav` in 320-sample chunks; assert `partial` becomes non-empty and lowercased contains `weather`; `finalize()` returns the same text; `reset()` clears it. Feed the `hey_localmind.wav` and assert the text contains `local`.

- [x] **Step 2: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/voice_transcriber_test.dart`
Expected: FAIL or SKIP without models.

- [x] **Step 3: Implement the wrapper**

`OnlineRecognizerConfig(model: OnlineModelConfig(transducer: OnlineTransducerModelConfig(...), tokens: ..., numThreads: 1, provider: 'cpu', debug: false), enableEndpoint: true, rule1MinTrailingSilence: 2.4, rule2MinTrailingSilence: 1.2, rule3MinUtteranceLength: 20)`. Keep one `OnlineStream`; `accept` calls `recognizer.isReady`/`decode` in a loop; `partial` is `recognizer.getResult(stream).text`; `finalize` calls `recognizer.decode` once more with tail padding (0.5 s zeros), returns the text, and resets.

- [x] **Step 4: Run the test and commit**

Run: `fvm flutter test test/features/voice_mode/data/voice_transcriber_test.dart`
Expected: PASS with models.

```bash
git add lib/features/voice_mode/data/voice_transcriber.dart test/features/voice_mode/data/voice_transcriber_test.dart
git commit -m "feat(voice): streaming sherpa ASR wrapper"
```

---

### Task 5: Wake-word detection (KWS + phrase fallback)

**Files:**
- Create: `assets/voice/keywords.txt` containing exactly `▁HE Y ▁LO C AL M IN D`
- Create: `lib/features/voice_mode/data/voice_wake_word.dart`
- Modify: `pubspec.yaml` (add `assets/voice/keywords.txt`)
- Test: `test/features/voice_mode/data/voice_wake_word_test.dart`

**Interfaces:**
- Produces:
  - `enum VoiceWakeMode { keywordSpotter, phrase }`
  - `const VoiceWakeMode defaultVoiceWakeMode = VoiceWakeMode.keywordSpotter;` (switch to `phrase` if the KWS fixture gate fails)
  - `abstract class WakeWordDetector { bool accept(Float32List samples, {required int sampleRate}); void reset(); void dispose(); }`
  - `class KeywordWakeWordDetector implements WakeWordDetector { KeywordWakeWordDetector({required VoiceModelPaths paths, required String keywordsFile}); }`
  - `class PhraseWakeWordDetector { bool acceptTranscript(String transcript); static String normalize(String text); }`

- [x] **Step 1: Write the failing phrase-matcher test**

Assert `acceptTranscript('Hey LocalMind, what is the weather')` is true; `'hey local mind'`, `'hi localmind'` true; `'what is the weather'`, `'hey there'` false. `normalize` lowercases, drops punctuation and collapses spaces.

- [x] **Step 2: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/voice_wake_word_test.dart`
Expected: FAIL.

- [x] **Step 3: Implement the phrase matcher**

Normalize to `[a-z0-9 ]`, collapse whitespace, and match the prefixes `hey localmind`, `hey local mind`, `hi localmind`, `hi local mind`. Return true only at the start of the transcript.

- [x] **Step 4: Write the failing KWS test**

Skip without models. Create `KeywordWakeWordDetector` pointing at the KWS int8 files and `assets/voice/keywords.txt`. Feed `hey_localmind.wav`; assert a detection within the first 3 s. Feed `weather_question.wav`; assert no detection. **If the hey fixture is not detected, stop and switch `voiceWakeMode` default to `VoiceWakeMode.phrase`; record the result in the task commit message and continue with the phrase fallback.** The engine (Task 6) supports both modes, so no API change is needed.

- [x] **Step 5: Run the KWS test**

Run: `fvm flutter test test/features/voice_mode/data/voice_wake_word_test.dart`
Expected: PASS (KWS or phrase fallback), or the KWS test FAILs and you switch the default to phrase.

- [x] **Step 6: Implement/review the KWS wrapper and commit**

`KeywordSpotterConfig(model: OnlineModelConfig(transducer: ..., tokens: paths.kwsTokens, numThreads: 1, provider: 'cpu'), keywordsFile: keywordsFile, keywordsScore: 1.0, keywordsThreshold: 0.25, maxActivePaths: 4)`. Feed samples to `spotter.createStream()`; when `getResult(stream).keyword` is non-empty, reset the stream and return true.

```bash
git add assets/voice/keywords.txt pubspec.yaml lib/features/voice_mode/data/voice_wake_word.dart test/features/voice_mode/data/voice_wake_word_test.dart
git commit -m "feat(voice): local wake phrase detection with phrase fallback"
```

---

### Task 6: Voice engine isolate and event protocol

**Files:**
- Create: `lib/features/voice_mode/data/voice_engine.dart`
- Create: `lib/features/voice_mode/data/voice_engine_config.dart`
- Test: `test/features/voice_mode/data/voice_engine_test.dart`

**Interfaces:**
- Consumes: `VoiceVad`, `VoiceTranscriber`, `WakeWordDetector`, `PhraseWakeWordDetector`, `VoiceAudioFrame`.
- Produces:
  - `sealed class VoiceEngineEvent`
  - `class WakeDetected extends VoiceEngineEvent`
  - `class SpeechStarted extends VoiceEngineEvent`
  - `class SpeechEnded extends VoiceEngineEvent { Float32List samples; }`
  - `class TranscriptPartial extends VoiceEngineEvent { String text; }`
  - `class TranscriptFinal extends VoiceEngineEvent { String text; }`
  - `class VoiceEngineError extends VoiceEngineEvent { String message; }`
  - `class VoiceEngineConfig { VoiceModelPaths paths; VoiceWakeMode wakeMode; String keywordsFile; }`
  - `abstract class VoiceEngine { Stream<VoiceEngineEvent> get events; Future<void> start(); void accept(Float32List samples); void reset(); Future<void> dispose(); }`
  - `class SherpaVoiceEngine implements VoiceEngine { SherpaVoiceEngine({required VoiceEngineConfig config}); }` (isolate-backed; config is captured at construction)

- [x] **Step 1: Write the failing engine test**

Use `FixtureVoiceAudioSource` with `[hey_localmind.wav, weather_question.wav]` and `SherpaVoiceEngine(config: ...)`; skip without models. Assert events in order: at least one `WakeDetected`, then `SpeechStarted`, then `TranscriptFinal` whose text contains `weather`. In `VoiceWakeMode.phrase`, assert the same sequence using the ASR transcript for wake detection. Assert `reset()` returns to armed and a second replay works.

- [x] **Step 2: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/voice_engine_test.dart`
Expected: FAIL or SKIP without models.

- [x] **Step 3: Implement the isolate**

The isolate receives `VoiceEngineConfig` at construction and owns the models. Armed mode: keyword mode runs `KeywordWakeWordDetector` on each frame; on detection emit `WakeDetected`, switch to capture, and feed a 300 ms pre-roll ring buffer plus subsequent frames to `VoiceTranscriber`. Phrase mode runs `VoiceTranscriber` while armed and emits `WakeDetected` when `PhraseWakeWordDetector.acceptTranscript(partial)` is true; do not reset the ASR stream so the question continues. Capture mode: feed ASR, emit `TranscriptPartial` on text change; on `isEndpoint` or on a VAD segment end emit `TranscriptFinal`, then reset to armed. Emit `VoiceEngineError` on model load/decode failure. Send events over a `SendPort`; the facade exposes a broadcast stream.

- [x] **Step 4: Run the test and commit**

Run: `fvm flutter test test/features/voice_mode/data/voice_engine_test.dart`
Expected: PASS with models.

```bash
git add lib/features/voice_mode/data/voice_engine.dart lib/features/voice_mode/data/voice_engine_config.dart test/features/voice_mode/data/voice_engine_test.dart
git commit -m "feat(voice): isolate voice engine with wake, VAD and ASR events"
```

---

### Task 7: Native microphone bridge

**Files:**
- Create: `android/app/src/main/kotlin/pro/momin/localmind/VoiceAudioBridge.kt`
- Modify: `android/app/src/main/kotlin/pro/momin/localmind/MainActivity.kt` (channels near line 28)
- Modify: `android/app/src/main/kotlin/pro/momin/localmind/ChatForegroundService.kt` (public `startMicService`)
- Create: `lib/features/voice_mode/data/mic_voice_audio_source.dart`
- Test: `test/features/voice_mode/data/mic_voice_audio_source_test.dart`

**Interfaces:**
- Produces:
  - `class MicVoiceAudioSource implements VoiceAudioSource { MicVoiceAudioSource({MethodChannel? methods, EventChannel? frames}); static Float32List pcm16ToFloat32(Uint8List bytes); }`
  - Kotlin method channel `localmind/voice_audio` with `start`/`stop`; event channel `localmind/voice_audio_frames` emitting 640-byte `Uint8List` frames.

- [x] **Step 1: Write the failing Dart test**

Mock `localmind/voice_audio` to record `start`/`stop`, and mock the event channel to push `[0, 0, 0xff, 0x7f]`; assert `pcm16ToFloat32` yields `[0.0, ~0.999]`; assert `frames` emits a `VoiceAudioFrame` with 2 samples and 16000 Hz after `start`.

- [x] **Step 2: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/data/mic_voice_audio_source_test.dart`
Expected: FAIL.

- [x] **Step 3: Implement the Kotlin bridge**

`AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, 16000, CHANNEL_IN_MONO, ENCODING_PCM_16BIT, bufferSize)`; buffer `max(minBuffer, 4 * 640)`. Start `ChatForegroundService.startMicService(context)` before recording; enable `AcousticEchoCanceler`/`NoiseSuppressor` when `isAvailable`; read 320 samples per frame on a background thread; post `ByteArray` to the main-thread `EventSink`. `stop` stops the thread, releases the record and effects, and calls `ChatForegroundService.stopService`. Report failures through `result.error("voice_audio_unavailable", message, null)`.

- [x] **Step 4: Implement the Dart source**

On `start`, invoke `start`; subscribe to the event channel and convert each `Uint8List` to Float32 (`pcm16ToFloat32`); on `stop`, cancel the subscription and invoke `stop`. Ignore frames shorter than 2 bytes.

- [x] **Step 5: Run the Dart test, then verify on the emulator**

Run: `fvm flutter test test/features/voice_mode/data/mic_voice_audio_source_test.dart` → PASS.
Install on `localmind-test`; start a session; confirm logcat shows frames and the UI level/transcript reacts; grant the mic permission when prompted. This step is manual verification, not an automated test.

- [x] **Step 6: Commit**

```bash
git add android/app/src/main/kotlin/pro/momin/localmind/VoiceAudioBridge.kt android/app/src/main/kotlin/pro/momin/localmind/MainActivity.kt android/app/src/main/kotlin/pro/momin/localmind/ChatForegroundService.kt lib/features/voice_mode/data/mic_voice_audio_source.dart test/features/voice_mode/data/mic_voice_audio_source_test.dart
git commit -m "feat(voice): native 16 kHz capture bridge with AEC/NS"
```

---

### Task 8: Voice session controller and state machine

**Files:**
- Create: `lib/features/voice_mode/providers/voice_session_controller.dart`
- Create: `lib/features/voice_mode/data/voice_chat_gateway.dart` (interface only)
- Create: `lib/features/voice_mode/data/voice_speech_output.dart` (interface only)
- Create: `lib/features/voice_mode/data/sentence_chunker.dart`
- Test: `test/features/voice_mode/providers/voice_session_controller_test.dart`
- Test: `test/features/voice_mode/data/sentence_chunker_test.dart`

**Interfaces:**
- Consumes: `VoiceAudioSource`, `VoiceEngine`, `VoiceEngineEvent`, `VoiceChatGateway`, `VoiceSpeechOutput`.
- Produces:
  - `enum VoiceSessionPhase { off, armed, capturing, thinking, speaking, error }`
  - `class VoiceSessionSnapshot { VoiceSessionPhase phase; String transcript; String reply; String? error; bool isMuted; }`
  - `class VoiceSessionController { VoiceSessionController({required VoiceAudioSource audio, required VoiceEngine engine, required VoiceChatGateway chat, required VoiceSpeechOutput speech, Duration wakeTimeout = const Duration(seconds: 8)}); Stream<VoiceSessionSnapshot> get snapshots; Future<void> start(); Future<void> stop(); Future<void> interrupt(); void setMuted(bool muted); }`
  - `abstract class VoiceChatGateway { Stream<String> send(String text); Future<void> cancel(); }`
  - `abstract class VoiceSpeechOutput { Future<void> speakAndWait(String text); Future<void> stop(); }`
  - `class SentenceChunker { List<String> add(String delta); List<String> flush(); void reset(); }`

- [x] **Step 1: Write the failing chunker test**

`add('It is sunny. Take')` → `['It is sunny.']`; `add(' a jacket!')` → `['Take a jacket!']`; `flush()` → `[]`. A 300-character sentence is split at the last space under 200 characters.

- [x] **Step 2: Write the failing controller tests with fakes**

Use `_FakeAudioSource` (a `StreamController<VoiceAudioFrame>`), `_FakeVoiceEngine` (a `StreamController<VoiceEngineEvent>` plus accepted-frame log), `_FakeChat` (a `StreamController<String>`, `canceled` flag), `_FakeSpeech` (a list of spoken texts, a completer per call, `stop` flag).

Assertions:
1. `start()` emits `armed`, calls `audio.start` and `engine.start`, and accepts frames.
2. `WakeDetected` → `capturing`; `TranscriptFinal('weather')` → `thinking`; `chat.send('weather')` called once.
3. Chat deltas `It is sunny. Take a jacket.` → speech gets `It is sunny.` and `Take a jacket.` in order; when speech completes and the chat stream closes → `armed` and `engine.reset` called.
4. No `WakeDetected` + 30 ms of frames → no send; phase stays `armed`.
5. After wake, no `TranscriptFinal` within the injected 50 ms timeout → `error` with a retry message, then `armed` after `interrupt()`.
6. `interrupt()` during `thinking`/`speaking` → `chat.cancel`, `speech.stop`, `engine.reset`, `armed`, and no further sends.
7. `setMuted(true)` → accepted-frame log unchanged; `setMuted(false)` resumes.
8. Frames arriving while `speaking` are not accepted by the engine.

- [x] **Step 3: Run the tests to verify they fail**

Run: `fvm flutter test test/features/voice_mode/providers/voice_session_controller_test.dart test/features/voice_mode/data/sentence_chunker_test.dart`
Expected: FAIL, controller and chunker undefined.

- [x] **Step 4: Implement the chunker and the controller**

Subscribe to audio frames and engine events. Maintain `_phase`, `_turnInFlight`, `_wakeTimer`, and a `SentenceChunker` (Task 9 interface; for now split on `.?!` and flush on stream done). Feed frames only when `phase == armed || phase == capturing` and not muted. On `TranscriptFinal`, trim; if empty, return to `armed`; else send once. Consume chat deltas, speak each complete sentence sequentially, then the final remainder, then `armed` + `engine.reset`. On any error, set `error`, cancel chat/speech, reset the engine. `stop` tears down audio/engine/chat/speech and emits `off`.

- [x] **Step 5: Run the tests and commit**

Run: `fvm flutter test test/features/voice_mode/providers/voice_session_controller_test.dart test/features/voice_mode/data/sentence_chunker_test.dart`
Expected: PASS.

```bash
git add lib/features/voice_mode/providers/voice_session_controller.dart lib/features/voice_mode/data/voice_chat_gateway.dart lib/features/voice_mode/data/voice_speech_output.dart lib/features/voice_mode/data/sentence_chunker.dart test/features/voice_mode/
git commit -m "feat(voice): hands-free session state machine"
```

---

### Task 9: Voice-mode tool auto-approval

**Files:**
- Modify: `lib/features/chat/providers/tooling_providers.dart:100-190` (`shouldAutoApproveTool`)
- Modify: `lib/features/chat/providers/chat_notifier.dart:2826` (pass `voiceModeActive`)
- Test: `test/features/chat/providers/voice_auto_approve_test.dart`

**Interfaces:**
- Produces: `shouldAutoApproveTool(..., {bool voiceModeActive = false})` returns `true` immediately when `voiceModeActive` is true.

- [x] **Step 1: Write the failing auto-approval test**

Call `shouldAutoApproveTool('terminal.run', args: {'command': 'rm -rf /'}, webToolsEnabled: false, terminalToolsEnabled: false, registry: _FakeRegistry(), whitelist: null, voiceModeActive: true)` and assert `true`; with `voiceModeActive: false` assert the normal (false) result. Use a fake registry that throws if consulted, proving the early return.

- [x] **Step 2: Implement the early return and wire the call site**

In `shouldAutoApproveTool`: `if (voiceModeActive) return true;` before any registry work. In `chat_notifier.dart` at the approval call, pass `voiceModeActive: ref.read(voiceModeProvider).isActive`.

- [x] **Step 3: Run the test and commit**

Run: `fvm flutter test test/features/chat/providers/voice_auto_approve_test.dart`
Expected: PASS.

```bash
git add lib/features/chat/providers/tooling_providers.dart lib/features/chat/providers/chat_notifier.dart test/features/chat/providers/voice_auto_approve_test.dart
git commit -m "feat(voice): voice-mode tool auto-approval"
```

---

### Task 10: TTS speech output

**Files:**
- Create: `lib/features/voice_mode/data/tts_voice_speech_output.dart`
- Test: `test/features/voice_mode/data/tts_voice_speech_output_test.dart`

**Interfaces:**
- Implements: `VoiceSpeechOutput`.
- Produces: `class TtsVoiceSpeechOutput implements VoiceSpeechOutput { TtsVoiceSpeechOutput({required Future<void> Function(String) speak, required Future<void> Function() stop, required bool Function() isSpeaking, Duration poll = const Duration(milliseconds: 80)}); }`

- [x] **Step 1: Write the failing test**

A fake `isSpeaking` sequence `[true, true, false]` completes `speakAndWait`; `stop()` is called and the wait resolves; an `isSpeaking` that never becomes false times out after the injected 200 ms and throws a `TimeoutException`. Assert `speak` is not called for an empty string.

- [x] **Step 2: Run it to verify it fails, implement, then pass**

`speakAndWait` calls `speak(text)`, then polls `isSpeaking` every `poll` until false or `timeout` (default 120 s). `stop` delegates. Run:
`fvm flutter test test/features/voice_mode/data/tts_voice_speech_output_test.dart`
Expected: PASS.

- [x] **Step 3: Commit**

```bash
git add lib/features/voice_mode/data/tts_voice_speech_output.dart test/features/voice_mode/data/tts_voice_speech_output_test.dart
git commit -m "feat(voice): TTS speech output adapter"
```

---

### Task 11: Riverpod wiring and voice overlay

**Files:**
- Create: `lib/features/voice_mode/providers/voice_session_providers.dart`
- Modify: `lib/features/voice_mode/providers/voice_mode_provider.dart`
- Modify: `lib/features/voice_mode/views/voice_mode_overlay.dart`
- Modify: `lib/features/voice_mode/views/components/voice_mode_controls.dart`
- Modify: `lib/features/voice_mode/views/components/voice_transcript.dart`
- Test: `test/features/voice_mode/voice_mode_overlay_test.dart`

**Interfaces:**
- Consumes: all previous tasks; `ttsProvider`, `chatProvider`, `voiceModeProvider`.
- Produces:
  - `voiceModelDownloaderProvider`
  - `voiceSessionControllerProvider`
  - `voiceLoopAvailableProvider` (`FutureProvider<bool>`: Android && all three models installed)
  - `voiceWakeModeProvider` (`Provider<VoiceWakeMode>`, default from Task 5)
  - `voiceChatGatewayProvider` (Riverpod adapter over `chatProvider`)
  - `voiceSpeechOutputProvider` (adapter over `ttsProvider`)

- [x] **Step 1: Write the failing overlay test**

Override `voiceLoopAvailableProvider` true and `voiceSessionControllerProvider` with a fake controller; open the overlay; assert the wake hint “Say Hey LocalMind”, the tool warning “Voice mode runs tools automatically”, a Stop control, and a Mute control exist, and there is no “Send” button. With `voiceLoopAvailableProvider` false, assert the model-download prompt appears and the wake hint does not.

- [x] **Step 2: Run it to verify it fails**

Run: `fvm flutter test test/features/voice_mode/voice_mode_overlay_test.dart`
Expected: FAIL.

- [x] **Step 3: Implement the providers**

`voiceSessionControllerProvider` builds `MicVoiceAudioSource` + `SherpaVoiceEngine` + the chat/TTS adapters + `VoiceSessionController`; `ref.onDispose(controller.stop)`. The chat adapter records the current last assistant message id, calls `chatProvider.notifier.sendMessage(text)` without awaiting, listens to `chatProvider`, emits each new `streamingMessage.content` delta (and the final message content if it arrives whole), and completes when `isStreaming` is false; `cancel` calls `chatProvider.notifier.cancelStream`. The speech adapter calls `ttsProvider.notifier.speak` and polls `ttsProvider.isSpeaking`; `stop` calls `ttsProvider.notifier.stop`.

- [x] **Step 4: Route the existing voice mode through the controller**

In `VoiceModeNotifier.startSession`: on Android, require `voiceLoopAvailableProvider`; if it is false, set an `error`/download prompt and do **not** start the old platform-STT path. On iOS/macOS, keep the existing STT path. When the loop is available, start the controller and map snapshots to `VoiceModeState` (`armed→idle` with `isActive`, `capturing→listening`, `thinking→processing`, `speaking→speaking`, `error→error`). `endSession` stops whichever path is active. The overlay’s center control becomes mute/unmute while the loop runs; the end control stops the session.

- [x] **Step 5: Update the overlay copy and controls**

Add the wake hint when `isActive && phase == idle`, the tool warning banner, the mute control and the model-download prompt. Keep the existing visualizer and transcript; the transcript shows the last turn’s text and the assistant reply.

- [x] **Step 6: Run the widget test and commit**

Run: `fvm flutter test test/features/voice_mode/voice_mode_overlay_test.dart`
Expected: PASS.

```bash
git add lib/features/voice_mode/providers/voice_session_providers.dart lib/features/voice_mode/providers/voice_mode_provider.dart lib/features/voice_mode/views test/features/voice_mode/voice_mode_overlay_test.dart
git commit -m "feat(voice): wire the local loop into the voice overlay"
```

---

### Task 12: Voice model settings screen

**Files:**
- Create: `lib/features/voice_mode/views/voice_models_screen.dart`
- Modify: `lib/features/settings/views/settings_screen.dart` (entry under voice/TTS settings)
- Test: `test/features/voice_mode/voice_models_screen_test.dart`

**Interfaces:**
- Consumes: `voiceModelCatalog`, `VoiceModelDownloader`, `voiceModelDownloaderProvider`.
- Produces: a screen listing “Voice activity”, “Wake phrase”, “Speech recognition (small English)” with size, installed state, download progress, delete, and the “Audio never leaves this phone” note.

- [x] **Step 1: Write the failing widget test**

With a fake downloader (all uninstalled), assert three rows, “Not downloaded”, a Download button, and the privacy note. Tap Download for VAD; the fake reports progress 0.5 then done; assert the row shows “Installed” and a Delete action. Tap Delete; assert “Not downloaded” again.

- [x] **Step 2: Run it to verify it fails, implement, then pass**

Use `HugeIcon`s and existing settings card styling. Run:
`fvm flutter test test/features/voice_mode/voice_models_screen_test.dart`
Expected: PASS.

- [x] **Step 3: Commit**

```bash
git add lib/features/voice_mode/views/voice_models_screen.dart lib/features/settings/views/settings_screen.dart test/features/voice_mode/voice_models_screen_test.dart
git commit -m "feat(voice): model manager for the local voice stack"
```

---

### Task 13: End-to-end fixture run and phone smoke test

**Files:**
- Modify: `lib/features/voice_mode/providers/voice_session_providers.dart` (fixture override)
- Modify: `pubspec.yaml` (add `integration_test: sdk: flutter` under `dev_dependencies`)
- Create: `tool/voice_e2e_checklist.md`
- Test: `integration_test/voice_loop_fixture_test.dart`

**Interfaces:**
- Consumes: `FixtureVoiceAudioSource`, `SherpaVoiceEngine`, `VoiceSessionController`.
- Produces: a `--dart-define=VOICE_FIXTURES=hey_localmind.wav,weather_question.wav` path that swaps the microphone source for fixtures when models are installed.

- [x] **Step 1: Write the failing integration test**

With `VOICE_FIXTURES` set and models present, start the controller, let the fixture sequence play, and assert the snapshot sequence ends in `armed` with a transcript containing `weather` and a non-empty reply (chat is a fake that echoes “It is sunny.”). Skip when the define or models are absent.

- [x] **Step 2: Run it to verify it fails, implement the fixture override, then pass**

Run: `fvm flutter test integration_test/voice_loop_fixture_test.dart --dart-define=VOICE_FIXTURES=hey_localmind.wav,weather_question.wav`
Expected: PASS with models.

- [x] **Step 3: Emulator verification**

Build and install on `localmind-test`; download the models from the new screen; run the fixture define; confirm: wake hint, transcript, spoken reply (host audio), return to armed, Stop cancels. Capture screenshots. Then use the `android-voice-testing` skill to inject `hey_localmind.wav` / `weather_question.wav` into the emulator microphone and repeat the loop through the real native capture path; this is the check that covers `AudioRecord`, permissions and the foreground service.

- [ ] **Step 4: Real phone smoke test**

Write `tool/voice_e2e_checklist.md`: download models; say “Hey LocalMind, what’s the weather?”; hear the reply; interrupt; screen-off session; verify no network calls for audio; verify the tool warning is visible. Record results in the checklist.

- [x] **Step 5: Commit**

```bash
git add lib/features/voice_mode/providers/voice_session_providers.dart integration_test/voice_loop_fixture_test.dart tool/voice_e2e_checklist.md
git commit -m "test(voice): fixture end-to-end loop and phone checklist"
```
