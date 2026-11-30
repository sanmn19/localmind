#!/usr/bin/env bash
# Produce the Windows Dart bundle from a non-Windows host.
#
# `flutter assemble ... windows-x64` insists on a Visual Studio installation
# (it locates the MSVC toolchain for native assets), which a macOS host cannot
# satisfy. `flutter build bundle --target-platform windows-x64` performs the
# same Dart/AOT-free compilation without that lookup, so it is what this script
# drives. The engine files the runner links against are copied into
# `windows/flutter/ephemeral/` afterwards.
#
# Usage: assemble_bundle.sh <target-platform> <Debug|Profile|Release>
set -euo pipefail

platform="${1:?target platform, e.g. windows-x64}"
mode="${2:?build mode, e.g. Debug}"
mode_lc="$(printf '%s' "$mode" | tr '[:upper:]' '[:lower:]')"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
flutter_root="$(cd "$(dirname "$(command -v "$flutter_bin")")/.." && pwd)"
cache="$flutter_root/bin/cache/artifacts/engine"

case "$mode_lc" in
  debug)   engine_dir="$cache/windows-x64-debug" ;;
  profile) engine_dir="$cache/windows-x64-profile" ;;
  release) engine_dir="$cache/windows-x64-release" ;;
  *) echo "unknown build mode: $mode" >&2; exit 2 ;;
esac

if [ "$mode_lc" = "release" ] || [ "$mode_lc" = "profile" ]; then
  echo "error: $mode_lc needs the Windows gen_snapshot; use CI for that mode" >&2
  exit 2
fi

cd "$root"

# Native-asset hooks look up the MSVC compiler through Visual Studio, which no
# non-Windows host has. Disable them for the bundle and restore the previous
# setting on the way out.
previous_native_assets="$("$flutter_bin" config --list 2>/dev/null |
  awk '/enable-native-assets/ {print $2}')"
restore_config() {
  if [ "$previous_native_assets" = "true" ]; then
    "$flutter_bin" config --enable-native-assets >/dev/null 2>&1 || true
  elif [ "$previous_native_assets" = "false" ]; then
    "$flutter_bin" config --no-enable-native-assets >/dev/null 2>&1 || true
  else
    "$flutter_bin" config --clear-features >/dev/null 2>&1 || true
  fi
}
trap restore_config EXIT
"$flutter_bin" config --no-enable-native-assets >/dev/null

"$flutter_bin" build bundle --target-platform "$platform"

# The CMake rules expect the engine right next to the generated wrapper.
ephemeral="$root/windows/flutter/ephemeral"
mkdir -p "$ephemeral"
cp -f "$engine_dir/flutter_windows.dll" "$ephemeral/" 2>/dev/null || \
  cp -f "$cache/windows-x64/flutter_windows.dll" "$ephemeral/"
cp -f "$engine_dir/icudtl.dat" "$ephemeral/" 2>/dev/null || \
  cp -f "$cache/windows-x64/icudtl.dat" "$ephemeral/"
for header in flutter_export.h flutter_windows.h flutter_messenger.h \
              flutter_plugin_registrar.h flutter_texture_registrar.h; do
  cp -f "$cache/windows-x64/$header" "$ephemeral/"
done
rm -rf "$ephemeral/cpp_client_wrapper"
cp -R "$cache/windows-x64/cpp_client_wrapper" "$ephemeral/cpp_client_wrapper"
