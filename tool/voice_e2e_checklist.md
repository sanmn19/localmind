# Voice mode end-to-end checklist

Verification for the local hands-free loop. Two emulator builds cover different
halves of the path, then the same loop is repeated on a physical phone.

- **Fixture build** (`VOICE_FIXTURES` set): real engine, KWS, VAD, ASR, chat
  bridge, overlay and TTS; only the microphone/capture source is replaced by
  WAV replay. Covers the UI state machine and the provider wiring.
- **Production build** (no define): real `AudioRecord`, permission flow and
  foreground service. This is the only build that can prove live capture.

**Scope note:** the emulator never exercises room acoustics, a real mic, echo,
Bluetooth headsets or far-field pickup. It also cannot prove that injected audio
is recognised when the app uses a processed capture source (see rows 15-17). A
physical-phone smoke test (rows 20-25) is still required before release.

## Builds and setup

Recorded run: 2026-12-06, AVD `localmind-test` (`emulator-5554`), Android 16
API 36, emulator 37.2.12, commit `02f5e5c` (fixture loop first proved at
`c58f7f5`; permission/idle-copy/mute rows re-verified at `02f5e5c`). Models were copied into the app
sandbox instead of downloaded through the UI: the ten fixture files under
`test/fixtures/voice/models/` were pushed to `/data/local/tmp/voice_models` and
copied with `run-as pro.momin.localmind cp -r` into
`files/voice_models/{vad,keywordSpotter,streamingAsr}`. Chat target: local
OpenAI-compatible stub on `10.0.2.2:8766`, server name `VoiceTest`, model
`default`, replying `It is sunny.`.

### A. Fixture build

```bash
# Push the WAVs into the app sandbox. On this API 36 image
# /sdcard/Android/data/<package> is not readable by the app process, so use the
# internal path. The integration test also installs the APK, which wipes the
# external app-specific directory.
adb push test/fixtures/voice/hey_localmind.wav /data/local/tmp/
adb push test/fixtures/voice/weather_question.wav /data/local/tmp/
adb shell run-as pro.momin.localmind mkdir -p files/voice_fixtures
adb shell run-as pro.momin.localmind cp /data/local/tmp/hey_localmind.wav \
  files/voice_fixtures/
adb shell run-as pro.momin.localmind cp /data/local/tmp/weather_question.wav \
  files/voice_fixtures/

fvm flutter build apk --debug --target-platform android-arm64 \
  --dart-define=VOICE_FIXTURES=/data/user/0/pro.momin.localmind/files/voice_fixtures/hey_localmind.wav,/data/user/0/pro.momin.localmind/files/voice_fixtures/weather_question.wav
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

The fixture source is **single-shot**: opening the overlay plays the wake clip,
then the command clip, then 2 s of tail silence. A new overlay session rebuilds
the controller and replays them.

Integration test (same fixture source, fake chat/TTS, real engine):

```bash
fvm flutter test integration_test/voice_loop_fixture_test.dart -d emulator-5554 \
  --dart-define=VOICE_FIXTURES=/data/user/0/pro.momin.localmind/files/voice_fixtures/hey_localmind.wav,/data/user/0/pro.momin.localmind/files/voice_fixtures/weather_question.wav
```

Result at `c58f7f5`: `00:06 +1: All tests passed!` (log:
`/tmp/voice_e2e/integration_fixed_internal.log`). Re-run at `02f5e5c`: also
`00:06 +1: All tests passed!` (log: `/tmp/voice_e2e/integration_head.log`). The documented
`/sdcard/Android/data/<package>/...` path is not usable on this image; it is
removed by the test install and is unreadable from the app process.

### B. Production / microphone build

```bash
fvm flutter build apk --debug --target-platform android-arm64
adb install -r build/app/outputs/flutter-apk/app-debug.apk
adb shell pm grant pro.momin.localmind android.permission.RECORD_AUDIO
```

With no `VOICE_FIXTURES`, the app uses `MicVoiceAudioSource` and the real
`AudioRecord` bridge.

## Emulator rows — fixture build (loop/UI state)

| # | Check | How | Pass looks like | Result | Evidence |
|---|---|---|---|---|---|
| 1 | Install and launch | Install fixture APK, launch | Normal app UI, no crash | PASS | `/tmp/voice_e2e/40_fixture_launch.png`, `49_home_ready.png` |
| 2 | Models installed | Copy ten files into `files/voice_models`; open voice mode | Overlay shows the armed hint, not the download prompt | PASS | `run-as ... ls files/voice_models` shows all three sets; overlay armed |
| 3 | Chat target | Add `VoiceTest`, host `10.0.2.2`, port `8766`; activate it | Server shows Connected; overlay footer reads `VoiceTest • Default model` | PASS | `/tmp/voice_e2e/45_server_saved.png`; stub log has `GET /v1/models` |
| 4 | Overlay armed + loop copy | Open voice mode | Wake hint `Say Hey LocalMind`, `READY`, and idle copy `Listening for "Hey LocalMind"` (not `Tap to start speaking`) | PASS | `50_loop_16.png` (pre-copy), `71_head_loop_1.png` (HEAD idle copy) |
| 5 | Fixture wake + command | Let the single-shot fixture play | Transcript contains `weather` | PASS | `71_head_loop_14.png`: `WHAT'S THE WEATHER IN SAN FRANCISCO` |
| 6 | Reply | Wait for chat + TTS | Reply `It is sunny.` | PASS | `71_head_loop_6.png` (SPEAKING), `71_head_loop_14.png` |
| 7 | Speaking then armed | Let the turn finish | Badge `SPEAKING`, then returns to `READY`/armed | PASS | `71_head_loop_6.png` → `71_head_loop_14.png` |
| 8 | Stop returns to chat | Tap **Stop** after the turn | Overlay closes to the conversation thread, no error | PASS | `/tmp/voice_e2e/73_head_stop_chat.png` |
| 9 | Tool warning | Open the overlay | Amber `Voice mode runs tools automatically` banner for the session | PASS | Visible in rows 4-7 screenshots |
| 10 | No audio leaves the device | Inspect stub request log during rows 5-7 | Chat request carries text only, no audio field/binary | PASS | Stub body: `{"messages":[{"role":"user","content":"WHAT'S THE WEATHER IN SAN FRANCISCO"}],...}`; title/suggestion requests are text too |
| 11 | Integration parity | Run the fixture integration test | Real engine/KWS/VAD/ASR + fake chat `It is sunny.` + fake speech, ends armed | PASS | `00:06 +1: All tests passed!` at `c58f7f5` and again at `02f5e5c` (`integration_head.log`) |

## Emulator rows — production/microphone build (capture path)

| # | Check | How | Pass looks like | Result | Evidence |
|---|---|---|---|---|---|
| 12 | RECORD_AUDIO + AudioRecord opens | Grant permission, open voice mode | `AudioFlinger` shows an active 16 kHz mono input thread, `AUDIO_SOURCE_VOICE_COMMUNICATION`, frames increasing; no `LocalMindVoiceAudio` error | PASS | `/tmp/voice_e2e/af_final.txt`; input thread `AudioIn_2E`, source 7, `Frames read` increasing |
| 13 | Capture foreground service | Open voice mode | `VoiceCaptureService` starts as a microphone FGS | PASS | logcat: `Background started FGS ... pro.momin.localmind/.VoiceCaptureService` |
| 14 | Stop releases capture | Tap **Stop** | Overlay closes to chat; no active input thread; mic FGS gone | PASS | `/tmp/voice_e2e/34_after_stop.png`; `dumpsys` after stop has no active input thread |
| 15 | Injected wake phrase | Inject `hey_localmind.wav` via the `android-voice-testing` skill after the app is armed | Wake fires and overlay enters capturing | **BLOCKED** | Injected audio does not reach the app's processed source: probe `MIC peak=24000 avgAbs=7640` vs `VOICE_COMMUNICATION peak=8`; overlay stayed `READY` through repeated wake, concatenated and tone injections |
| 16 | Injected command | Inject `weather_question.wav` after wake | Transcript contains `weather` | **BLOCKED** | Same cause as row 15; no transcript produced |
| 17 | Spoken reply / speaking | Let the injected turn run | Reply `It is sunny.`, `SPEAKING`, return to armed | **BLOCKED** | No turn start, so no reply or TTS |
| 18 | Mute / screen-off via injection | Start listening, mute or screen off, inject | Wake does not fire (muted) / still works (screen off) | **BLOCKED** | Depends on row 15; not run |
| 19 | No audio upload via injection | Watch stub during injected rows | No audio on the wire | **NOT PROVEN** | No request occurred because no turn started; fixture row 10 covers text-only behaviour |

Injection probe (independent `AudioRecord` app, same 440 Hz tone):

```
MIC                  peak=24000 frames=96000 avgAbs=7640
VOICE_COMMUNICATION  peak=8     frames=95680 avgAbs=4
VOICE_RECOGNITION    peak=8     frames=95680 avgAbs=4
```

Log: `/tmp/voice_e2e/mic_probe_logcat.txt`. This isolates the blocker to the
emulator's processed capture sources; it is not evidence of an app defect, but
it means the live wake/transcript/TTS path must be proven on hardware.

## Physical-phone smoke test (real microphone)

| # | Check | How | Pass looks like | Result | Notes |
|---|---|---|---|---|---|
| 20 | Models installed on phone | Voice models screen | All three models installed | | |
| 21 | Wake and ask | Say "Hey LocalMind, what's the weather?" | Wake hint, then a transcript that contains `weather` | | |
| 22 | Hear the reply | Wait for the turn | Reply is spoken aloud and the session returns to armed | | |
| 23 | Interrupt | Say the wake phrase again, then **Stop** during the reply | Playback stops; session returns to armed/off without an error | | |
| 24 | Screen-off and pocket test | Start listening, lock the phone, repeat row 21 | The loop still completes; foreground service stays alive | | |
| 25 | Tool warning and network check | Repeat rows 9-10 on the phone | Warning visible; no captured audio uploaded | | |

## Fresh-install and backup checks

| # | Check | How | Pass looks like | Result | Notes |
|---|---|---|---|---|---|
| 26 | Fresh-install microphone permission | Install production APK, `pm revoke pro.momin.localmind android.permission.RECORD_AUDIO`, force-stop/launch, open voice mode | OS dialog `Allow LocalMind to record audio?`; after **While using the app** the loop arms and captures without restarting | **PASS** | `61_permission_dialog.png`; logcat `GrantPermissionsActivity`, clickedButton=4; `RECORD_AUDIO: granted=true`; `62_permission_granted_armed.png`; `VoiceCaptureService` FGS started immediately after Allow |
| 27 | Auto Backup excludes voice models | On a connected device with backup enabled, run `adb shell bmgr backupnow pro.momin.localmind` after models are installed, then inspect `bmgr list transfers`/logcat and the backup size | `bmgr backupnow` succeeds; no ~62 MB `voice_models/` payload; `backup_rules.xml` / `data_extraction_rules.xml` apply (needs runtime check, not verified in code) | **NOT RUN** | Follow-up: run `bmgr backupnow` and confirm both legacy full backup and Android 12+ cloud/device-transfer exclusions |
| 28 | Loop idle copy at HEAD | Open voice mode in fixture and mic builds while armed | Idle copy is `Listening for "Hey LocalMind"`, never `Tap to start speaking` | PASS | `71_head_loop_1.png` (fixture), `62_permission_granted_armed.png`, `64_unmuted.png` (mic) |
| 29 | Muted copy at HEAD | Tap the orb while armed, then tap again | Wake hint disappears; transcript reads `Microphone muted — tap to unmute`; button becomes **Unmute**; unmute restores the hint | PASS | `63_muted.png`, `64_unmuted.png`; in the fixture build with a completed turn the previous exchange stays visible while muted (`72_fixture_muted.png`), which is expected |

## Sign-off

- Build/commit tested on device: `02f5e5c`
- Host-only follow-ups after the device run: `2ff5ec9` (no-speech timer reset,
  auto-approval error-state narrowing)
- Checklist commit: `f88b3c8`
- Device(s): `emulator-5554` (AVD `localmind-test`); phone pending
- Emulator fixture pass: `PASS` — 2026-12-06 (integration and overlay at
  `02f5e5c`)
- Emulator permission pass: `PASS` — 2026-12-06 (dialog appears after revoke;
  Allow arms the loop without restart)
- Emulator capture pass: `PARTIAL` — `AudioRecord`/FGS/teardown PASS, injected
  wake/command BLOCKED by processed-source injection (2026-12-06)
- Phone pass: `PENDING`
- Remaining issues / follow-ups: prove live wake/transcript/TTS on a physical
  phone; run `bmgr backupnow` for the Auto Backup exclusions; the no-speech
  timer, settings gating and auto-approval narrowing were host-tested but not
  separately exercised on device; re-check the fixture UI after any overlay
  change; keep the `FixtureVoiceAudioSource` tail silence (2 s) when editing
  fixtures.
