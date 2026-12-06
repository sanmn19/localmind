# Voice mode end-to-end checklist

Manual verification for the local hands-free loop. Run the emulator pass first,
then repeat the smoke test on a physical phone. Record `PASS` / `FAIL` and notes
for every row.

**Scope note:** the emulator rows inject WAV fixtures into the emulator
microphone with the `android-voice-testing` skill. That exercises `AudioRecord`,
the permission flow, the foreground service and the real engine, but it does
**not** exercise room acoustics, a real mic, echo or far-field pickup. A physical
phone smoke test (rows 11-17) is still required before release.

## Test build

Use a debug/profile build with the fixture define so the loop can replay committed
audio without a working host microphone:

```bash
# AVD localmind-test; this is the same build used by the fixture integration test.
fvm flutter build apk --debug --target-platform android-arm64 \
  --dart-define=GOOGLE_SERVER_CLIENT_ID=<web-client-id> \
  --dart-define=VOICE_FIXTURES=/sdcard/Android/data/<package>/files/voice_fixtures/hey_localmind.wav,/sdcard/Android/data/<package>/files/voice_fixtures/weather_question.wav

bash .agents/skills/android-emulator-testing/scripts/emulator.sh start
bash .agents/skills/android-emulator-testing/scripts/emulator.sh install
adb shell mkdir -p /sdcard/Android/data/<package>/files/voice_fixtures
adb push test/fixtures/voice/hey_localmind.wav \
  /sdcard/Android/data/<package>/files/voice_fixtures/
adb push test/fixtures/voice/weather_question.wav \
  /sdcard/Android/data/<package>/files/voice_fixtures/
bash .agents/skills/android-emulator-testing/scripts/emulator.sh launch
```

Replace `<package>` with the application id from `android/app/build.gradle.kts`
(currently `pro.momin.localmind`). When `VOICE_FIXTURES` is omitted the app uses
the real microphone; the define swaps in `FixtureVoiceAudioSource` only on
Android.

## Emulator rows (injected audio)

| # | Check | How | Pass looks like | Result | Notes |
|---|---|---|---|---|---|
| 1 | Install on `localmind-test` | `emulator.sh install` then `emulator.sh launch` | App launches to the normal first screen; no crash in logcat | | |
| 2 | Grant RECORD_AUDIO | `adb shell pm grant <package> android.permission.RECORD_AUDIO` | `pm list permissions` shows the grant; starting voice mode does not show a permission dialog | | |
| 3 | Download all three models | Voice overlay -> model prompt -> **Voice models**; download VAD, wake phrase and speech recognition | Every row shows installed; sizes/digests verified; no error banner | | |
| 4 | Overlay prompt clears | Return from Voice models; start voice mode | "Download models" prompt is gone; session starts listening | | |
| 5 | Configure a chat target | Settings/server screen; select a reachable model | Voice mode no longer shows the "configure chat" error; a typed message gets a reply | | |
| 6 | Inject the wake phrase | `android-voice-testing` skill: inject `hey_localmind.wav` after the app has been listening ~8 s | Logcat shows wake detection; overlay switches from idle listening to capturing; "Say Hey LocalMind" hint is visible while armed | | |
| 7 | Inject the command | Inject `weather_question.wav` immediately after row 6 | Overlay shows a transcript containing `weather` (variants such as "S THE WEATHER..." are acceptable) | | |
| 8 | Spoken reply | Let the turn run | Overlay shows a non-empty assistant reply and enters speaking, then returns to armed/listening | | |
| 9 | Stop mid-reply | Start another turn, press **Stop** while speaking | Speech stops immediately; no further sentences; session ends cleanly (`off`), no terminal error | | |
| 10 | Mute | Start a session, tap mute, inject `hey_localmind.wav` | Wake does not fire and no turn is sent; unmuting restores wake detection | | |
| 11 | Screen-off session | Start listening, turn the screen off, inject both clips | Wake, transcript and reply still occur; foreground service notification is present; no crash or process death | | |
| 12 | No audio leaves the device | Capture traffic (proxy or logcat network logs) during rows 6-8 | No request carries raw or compressed captured audio; the chat request carries text only. TTS traffic from a remote TTS engine is expected; local ASR/KWS audio upload is a failure | | |
| 13 | Tool warning visible | Open the voice overlay | Amber banner reads "Voice mode runs tools automatically" for the whole session | | |

## Physical-phone smoke test (real microphone)

| # | Check | How | Pass looks like | Result | Notes |
|---|---|---|---|---|---|
| 14 | Models installed on phone | Voice models screen | All three models installed | | |
| 15 | Wake and ask | Say "Hey LocalMind, what's the weather?" | Wake hint, then a transcript that contains `weather` | | |
| 16 | Hear the reply | Wait for the turn | Reply is spoken aloud and the session returns to armed | | |
| 17 | Interrupt | Say the wake phrase again, then **Stop** or interrupt during the reply | Playback stops; session returns to armed/off without an error | | |
| 18 | Screen-off and pocket test | Start listening, lock the phone, repeat row 15 | The loop still completes; foreground service stays alive | | |
| 19 | Tool warning and network check | Repeat rows 12-13 on the phone | Warning visible; no captured audio uploaded | | |

## Sign-off

- Build/commit: `________________`
- Device(s): `________________`
- Emulator pass: `PASS / FAIL`  Date: `__________`
- Phone pass: `PASS / FAIL`  Date: `__________`
- Remaining issues / follow-ups: `________________`
