# Hands-free voice mode: wake phrase, local recognition, speaker-aware turns

Date: 2026-12-05
Status: draft for approval
Branch: docs/voice-mode-design

## Intent

Localmind's voice mode today is tap-to-send: it listens, shows a transcript, and
hands one message to the chat. The requested mode is a hands-free loop:
**"Hey LocalMind" → speak → silence → spoken answer → listen again.** It is used
in a car and with friends in the same room, so it must ignore side conversations,
survive road noise, never send audio to a cloud, and be able to tell speakers
apart when a task needs names — the quiz where the assistant is quizmaster,
asks the questions, and attributes each answer.

## Locked decisions (from the conversation)

- Wake phrase: **"Hey LocalMind"**.
- Everything runs **on the phone**: wake word, speech recognition, voice activity,
  speaker recognition and text-to-speech. No audio leaves the device.
- Speaker identity is **contextual, not always-on**. It is switched on only when a
  task needs it, and enrollment happens by asking each person to speak
  individually.
- In the quiz example **the assistant is the quizmaster**.
- The loop is autonomous: no tap between turns.

## Goals

1. A true hands-free loop that keeps the voice overlay open across turns instead
   of closing after one send.
2. Wake-phrase gating so ordinary group conversation is ignored until someone
   addresses it.
3. Reliable end-of-turn detection in a noisy car, with a visible transcript of
   what it heard.
4. Spoken replies through the phone's current audio route (speaker, car
   Bluetooth), interruptible.
5. Contextual speaker-aware mode: enroll named voices on request, label turns by
   speaker, and use those labels in the model context.
6. Hands-free start/stop and screen-off operation, with one obvious stop control.
7. Reuse the existing voice overlay, TTS engines, chat notifier and model-download
   patterns.

## Non-goals

- Cloud speech recognition or cloud TTS, including "fallback when offline".
- An always-on hotword while voice mode is off.
- Voice approval of tool calls in v1; approvals stay on screen.
- Diarizing arbitrary meetings of unenrolled speakers.
- Music ducking beyond normal audio focus.
- A dedicated quiz UI; the quiz is prompt/tool driven.

## Anti-goals

- Answering a side conversation because a pause looked like an end of turn.
- Retaining raw audio, even briefly beyond the in-memory recognizer buffer.
- Waking up on television, road noise or its own voice.

## Calls I made (override any of these)

- **Android first** (phone in a car). iOS/macOS follow the same pipeline later.
- Voice mode is an **explicit session** started from the UI or the Android
  assistant; it is not a 24/7 listener.
- The wake phrase is required **each turn** by default. A setting can open a short
  follow-up window (default off) for solo use.
- Voice profiles are **per conversation and persisted**, so a rematch reuses them;
  a "Forget voices" action and conversation deletion remove them.
- Enrollment is 3–5 seconds per person, up to 8 people, 16 kHz mono.
- **Half-duplex first**: the mic is muted while TTS speaks; the stop button (or
  tapping the orb) interrupts. Acoustic-echo-cancelled wake-phrase barge-in is a
  later milestone, gated on device support.
- Default ASR is the small streaming English model for latency; an "accurate"
  tier can be downloaded.
- Voice turns append to the **active chat** as normal messages. Speaker-aware
  turns are labelled in the text (`[Alice] Paris`) and by a chip in the UI.

## Architecture

### Audio capture

A new Android `VoiceCaptureService` (Kotlin) captures **16 kHz mono PCM16** with
`AudioRecord`, `MediaRecorder.AudioSource.VOICE_COMMUNICATION`, enabling
`AcousticEchoCanceler` and `NoiseSuppressor` when the device reports them. It
streams 20 ms frames over an `EventChannel` and runs under the existing
microphone-typed foreground service (`startForegroundMic`). It keeps a 300 ms
pre-roll ring buffer so the first word after the wake phrase is not clipped.

Dart owns the pipeline behind a `VoiceAudioSource` interface with two
implementations: the mic service and a fixture source that replays WAV files for
deterministic tests.

### Models (downloaded on demand, never bundled)

| Purpose | Model | Approx. size |
| --- | --- | --- |
| Voice activity | Silero VAD (`silero_vad.onnx`) | ~2 MB |
| Wake phrase | Sherpa KWS Zipformer 3.3M + keywords file | ~15 MB |
| Streaming ASR | Sherpa streaming Zipformer English, int8 | ~80–120 MB |
| Speaker embedding | NeMo TitaNet-small or 3D-Speaker CAM++ | ~30–50 MB |
| TTS | Existing Piper / Kitten voices | existing |

Stored under the app support directory in `voice_models/`, with checksums and a
delete action. Licences and attribution are shown in the model screen. If the
custom wake phrase proves unreliable with the KWS model, the fallback is
continuous streaming ASR with phrase matching while the session is active; this
is validated by the first milestone spike before the UI work depends on it.

`pubspec.yaml` already depends on `sherpa_onnx` (1.13.x), which exposes
`VoiceActivityDetector`, `KeywordSpotter`, `OnlineRecognizer` and
`SpeakerEmbeddingExtractor`/`Manager`. TTS already runs sherpa in a worker
isolate; the new engines follow the same pattern (one isolate each, frame in,
result out).

### Turn state machine

Phases: `off → armed → capturing → thinking → speaking → armed`, plus
`enrolling` and `error`.

- **armed**: only KWS + VAD run. No ASR, which keeps battery use down.
- **wake**: a short earcon, switch to capturing; strip the wake phrase from the
  transcript; keep the pre-roll.
- **capturing**: streaming ASR; endpoint when VAD reports ~900 ms of silence and
  the decoder endpoint fires, with a 300 ms minimum utterance.
- **thinking**: send the transcript through `ChatNotifier.sendMessage`; watch the
  assistant stream and split it into speakable sentences.
- **speaking**: synthesize and play sentence chunks through the existing
  `TtsNotifier`; mic is muted (or AEC-gated in milestone 3).
- **after speaking**: back to armed; optional follow-up window.
- **interrupt**: stop cancels both the LLM stream and TTS; a wake phrase during
  playback does the same once AEC barge-in is validated.
- **answer window**: a voice-only model tool `voice.arm_answer_window` lets the
  assistant open a short no-wake listening window after asking a quiz question,
  so players answer naturally. The next endpoint utterance is attributed.

Failure paths are explicit: no speech after wake ("I didn't catch that"), empty
ASR (show the transcript and offer retry), missing model (download prompt), mic
busy (phone call; pause and resume), TTS failure (keep the text on screen and
re-arm).

### Addressed detection

In base mode the wake phrase is the only address signal: it must appear at the
start of an utterance, with fuzzy matching for "hey local mind", "hi localmind"
and "hey local". Anyone in the group may use it. No identity is needed.

In speaker-aware mode, enrolled players can answer inside an armed answer window
without repeating the wake phrase; the assistant is expected to have just asked
the question.

### Speaker-aware mode

- Switched on by the **Speakers** toggle in the overlay, or when the assistant
  proposes it and calls a voice-only tool `voice.enroll_speakers` after the user
  agrees.
- Enrollment asks one person at a time to say a sentence (3–5 s), extracts an
  embedding, confirms the name, and allows a retry. Each speaker is shown as a
  chip while the session runs.
- Matching is cosine similarity against enrolled embeddings with a tuned
  threshold; below it the label is "Unknown" and the assistant can ask who spoke.
- Turns are labelled in the LLM context and in the transcript UI. Profiles are
  stored per conversation, never as raw audio, and are deleted with the
  conversation or via "Forget voices".

### Chat integration

Voice turns are ordinary messages in the active chat, so history, search,
export and cloud-sync rules are unchanged. The reply streams into the chat while
its sentences are spoken. Markdown/code is stripped by the existing TTS text
processor. Tool calls keep the current on-screen approval flow; the overlay
shows the card and speaks a short summary. Voice approval of tools is out of
scope for v1.

### UI

- The existing full-screen overlay gains: a state line ("Listening for ‘Hey
  LocalMind’", "Listening", "Thinking", "Speaking"), the live transcript, the
  spoken reply, a wake-phrase hint, speaker chips, a **Speakers** toggle, mute,
  stop and end.
- Enrollment is a sheet with a name field, a level meter, a 5-second capture,
  confirm/retry, and a list of enrolled people.
- Settings: voice model manager, follow-up window, wake sensitivity, barge-in
  availability, forget voices, and a privacy note ("audio never leaves this
  phone").
- A persistent notification shows the session and offers Stop.

### Permissions and OS behaviour

- `RECORD_AUDIO`, microphone foreground-service type, notifications. Request
  while the activity is visible.
- `audio_session` focus for speech; respect Bluetooth/car routing; pause on phone
  calls and resume afterwards.
- Screen-off sessions rely on the mic foreground service. No wakelock while
  armed; the CPU is woken by audio frames.
- Android 14+ foreground-service rules are already handled by the existing mic
  service; extend it rather than adding a second service.

### Data

A new ObjectBox entity `VoiceProfileEntity` (id, conversationId, name, embedding
bytes, dimensions, createdAt) with a uniqueness rule on `(conversationId, name)`.
Embeddings are extracted from memory buffers; raw samples are discarded
immediately. Conversation deletion cascades to its profiles. ObjectBox codegen is
required; this is the only schema change.

## Testing

- **Unit, fixture-driven**: WAV fixtures through `VoiceAudioSource`; state machine
  (wake, endpoint, no-speech, send, reply, re-arm, interrupt), wake-phrase fuzzy
  matching, speaker cosine thresholds, enrollment retries, answer windows.
- **Widget**: overlay states, speaker chips, enrollment sheet, settings.
- **Emulator**: UI and fixture playback; the emulator cannot judge AEC or road
  noise.
- **Real phone / car**: 20-turn loop with screen off; side conversation ignored;
  four-player quiz with enrollment; airplane mode to prove no network; Bluetooth
  route; interruption; phone call.
- **Targets**: wake→first audio under 2.5 s on a mid-range phone with the small
  model; fewer than one false wake per hour in a car; quiz-answer word error rate
  under 15 %; enrolled-speaker identification above 90 % at 1–2 m.

## Milestones

1. **Loop foundation** — capture service, VAD, wake phrase, streaming ASR, state
   machine, spoken replies, half-duplex stop, model manager, fixture tests.
   Validate the wake-phrase approach on the real phone before building further.
2. **Speaker-aware turns** — enrollment, embeddings, labels, answer window,
   per-conversation persistence, overlay/settings UI, quiz flow test.
3. **Barge-in and tuning** — AEC-based wake phrase during playback where the
   device supports it; noise/latency tuning; car validation; docs and privacy
   copy.

## Risks

- Custom wake-phrase accuracy with an off-the-shelf KWS model; fallback is ASR
  phrase matching, which costs battery.
- Acoustic echo cancellation is device-dependent; half-duplex is the guaranteed
  behaviour.
- Far-field noisy ASR accuracy; the model tier and optional denoiser are the
  levers.
- Speaker identification degrades with distance and noise; enrollment quality and
  threshold tuning matter, and unknown speakers must be handled gracefully.
- Continuous audio capture and ASR generate heat and battery drain; KWS-only
  armed state and VAD gating are the mitigations.
- Model size and download time; all models are optional downloads with progress
  and checksums.
- Latency stacks LLM time-to-first-token with TTS; sentence-level streaming is
  required to feel conversational.
