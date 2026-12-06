#!/usr/bin/env bash
# Downloads the pinned voice-mode models used by engine tests.
#
# URLs and digests mirror lib/features/voice_mode/data/voice_model_catalog.dart.
# Files land in test/fixtures/voice/models/<VoiceModelId.name>/. The script is
# idempotent: files already matching their SHA-256 are left untouched.
#
# Usage: tool/fetch_voice_models.sh [vad] [asr] [kws]
# With no arguments all three models are fetched (~62 MB).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/test/fixtures/voice/models"

asr_base="https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-en-20M-2023-02-17/resolve/main"
vad_url="https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx"
kws_url="https://github.com/k2-fsa/sherpa-onnx/releases/download/kws-models/sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01.tar.bz2"
kws_root="sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01"

sha256() {
  shasum -a 256 "$1" | awk '{print $1}'
}

fail() {
  echo "error: $*" >&2
  exit 1
}

# fetch_file <url> <path> <sha256> <size-bytes>
fetch_file() {
  local url="$1" path="$2" expected_sha="$3" expected_size="$4"
  local name
  name="$(basename "$path")"

  if [[ -f "$path" ]] && [[ "$(sha256 "$path")" == "$expected_sha" ]]; then
    echo "skip $name"
    return 0
  fi

  mkdir -p "$(dirname "$path")"
  local tmp="$path.part"
  rm -f "$tmp"
  echo "fetch $name"
  curl -fL --retry 3 --retry-delay 2 --silent --show-error -o "$tmp" "$url"
  _verify "$tmp" "$expected_sha" "$expected_size" "$name"
  mv "$tmp" "$path"
}

# _verify <path> <sha256> <size-bytes> <label>
_verify() {
  local path="$1" expected_sha="$2" expected_size="$3" label="$4"
  local actual_sha actual_size
  actual_sha="$(sha256 "$path")"
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    rm -f "$path"
    fail "$label SHA-256 is $actual_sha, expected $expected_sha"
  fi
  actual_size="$(wc -c <"$path" | tr -d '[:space:]')"
  if [[ "$actual_size" != "$expected_size" ]]; then
    rm -f "$path"
    fail "$label is $actual_size bytes, expected $expected_size"
  fi
}

fetch_vad() {
  fetch_file \
    "$vad_url" \
    "$dest/vad/silero_vad.onnx" \
    "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6" \
    643854
}

fetch_asr() {
  fetch_file "$asr_base/encoder-epoch-99-avg-1.int8.onnx" \
    "$dest/streamingAsr/encoder-epoch-99-avg-1.int8.onnx" \
    "3810755ce7c3ab26b42a8bcf39d191308fa27fb0f53358823ba46141d03b7eb3" \
    42845182
  fetch_file "$asr_base/decoder-epoch-99-avg-1.int8.onnx" \
    "$dest/streamingAsr/decoder-epoch-99-avg-1.int8.onnx" \
    "21e2a2acd961b3ac72f55be2f10f1a285e1b0b0ba010d7c0b6eab141411b163c" \
    539499
  fetch_file "$asr_base/joiner-epoch-99-avg-1.int8.onnx" \
    "$dest/streamingAsr/joiner-epoch-99-avg-1.int8.onnx" \
    "e085d73b593cf9b0707f370dbd656d58327d3fe36d80d849202ef81df02cb01e" \
    259572
  fetch_file "$asr_base/tokens.txt" \
    "$dest/streamingAsr/tokens.txt" \
    "49e3c2646595fd907228b3c6787069658f67b17377c60aeb8619c4551b2316fb" \
    5048
}

fetch_kws() {
  local target="$dest/keywordSpotter"
  local -a names=(
    "encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx"
    "decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx"
    "joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx"
    "tokens.txt"
    "bpe.model"
  )
  local -a shas=(
    "1e721676515bcd42a186979733981213c66c80db680e1cc582dfedf3be76e678"
    "e40ff43297abe815e8898494c17e71bba2152d9d40fa3eb803f75d0f7533329a"
    "eae9da0c7e1e6c6a3f4cc42d167899c388f6c6701b94cb96320e4f55df79624c"
    "fd2ded4050a55d2b1578870ba8697d02371980217806b7558bd0a5cc60f3ba53"
    "c8a2a0129c4ab8e463164c142f82d25649661b122c8cd0b7aab5c9e80b90ad24"
  )
  local -a sizes=(4807159 277985 163380 5006 244837)

  local i complete=1
  for i in "${!names[@]}"; do
    if [[ ! -f "$target/${names[$i]}" ]] ||
      [[ "$(sha256 "$target/${names[$i]}")" != "${shas[$i]}" ]]; then
      complete=0
      break
    fi
  done
  if ((complete)); then
    echo "skip keywordSpotter"
    return 0
  fi

  local work
  work="$(mktemp -d)"
  local archive="$work/model.tar.bz2"
  echo "fetch keywordSpotter archive"
  curl -fL --retry 3 --retry-delay 2 --silent --show-error -o "$archive" "$kws_url"
  _verify "$archive" \
    "f170013b4716e41b62b9bfd809687c207cef798ef9bc6534d524e17af9b6561a" \
    17626723 \
    "keywordSpotter archive"

  tar -xjf "$archive" -C "$work"
  [[ -d "$work/$kws_root" ]] ||
    fail "keywordSpotter archive is missing $kws_root"

  for i in "${!names[@]}"; do
    _verify "$work/$kws_root/${names[$i]}" "${shas[$i]}" "${sizes[$i]}" \
      "keywordSpotter/${names[$i]}"
  done

  rm -rf "$target"
  mkdir -p "$target"
  for name in "${names[@]}"; do
    mv "$work/$kws_root/$name" "$target/$name"
  done
  rm -rf "$work"
  echo "install keywordSpotter"
}

models=("$@")
if ((${#models[@]} == 0)); then
  models=(vad asr kws)
fi

for model in "${models[@]}"; do
  case "$model" in
  vad) fetch_vad ;;
  asr) fetch_asr ;;
  kws) fetch_kws ;;
  *) fail "unknown model '$model' (expected vad, asr or kws)" ;;
  esac
done

echo "voice models ready in $dest"
