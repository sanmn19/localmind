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
