#!/usr/bin/env bash
# Regenerates the committed ASR fixtures with macOS text-to-speech.
#
# The clips are tuned to the pinned 20M streaming Zipformer's actual output,
# not just to their text. Isolation runs with a fresh recognizer (320-sample
# chunks, 0.5 s tail padding) observed:
#   "What is the weather in San Francisco?" + 0.5 s lead -> ""
#   "What's the weather in San Francisco?"  + 0.5 s lead -> "S THE WEATHER IN SAN FRANCISCO"
#   "Hey LocalMind"                         + 1.0 s lead -> "AL MIND" (no "local")
#   "Hey, local mind."                      + 0.5 s lead -> "Y LOCAL MIND"
# Both the contraction and the lead-in are needed to keep a decodable
# keyword; the model still drops the first phoneme, so tests assert
# substrings rather than exact phrases.
#
# The committed fixtures are deterministic; keep these hashes when changing
# anything here or re-verify the transcripts:
#   hey_localmind.wav
#     7e909287548198bb9ad5e305357b7747720852633094bfb06f3e80c5de839880
#   weather_question.wav
#     2baf22d7a1e9b8a481701293e22307d4d1986049905a64227aea17b89d5e6359
set -euo pipefail
out="$(dirname "$0")/../test/fixtures/voice"
mkdir -p "$out"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
say -v Samantha -o "$tmp/hey.aiff" "[[slnc 500]]Hey, local mind."
say -v Samantha -o "$tmp/q.aiff" \
  "[[slnc 500]]What's the weather in San Francisco?"
afconvert -f WAVE -d LEI16@16000 -c 1 "$tmp/hey.aiff" "$out/hey_localmind.wav"
afconvert -f WAVE -d LEI16@16000 -c 1 "$tmp/q.aiff" "$out/weather_question.wav"
