#!/usr/bin/env bash
# Regenerates the committed ASR fixtures with macOS text-to-speech.
#
# The pinned streaming Zipformer is sensitive to the utterance onset: without
# a short lead-in of silence it drops the first word of both phrases, so each
# clip starts with 500 ms of silence via `say`'s [[slnc]] command.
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
