#!/usr/bin/env bash
# Build the Windows debug app on macOS (or Linux) with MinGW-w64 — no VM.
#
#   tool/windows/build_debug.sh
#
# Output: build/windows/x64/runner/Debug/  (exe + engine DLL + flutter_assets)
#
# Why this works: `flutter build windows` refuses to run off Windows, but the
# pieces it drives are portable. This script performs them directly —
# engine artifacts from the Flutter CDN, the Dart bundle through `flutter
# assemble`, and CMake with the MinGW toolchain for the C++ side.
#
# Limitations, by design:
#   * Debug/Profile bundles only. Release needs the Windows `gen_snapshot`.
#   * The binary cannot be run or tested on the macOS host.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$root"

flutter_bin="${FLUTTER_BIN:-flutter}"
if ! command -v "$flutter_bin" >/dev/null 2>&1; then
  echo "flutter not found; set FLUTTER_BIN=/path/to/flutter" >&2
  exit 1
fi
flutter_root="$(cd "$(dirname "$(command -v "$flutter_bin")")/.." && pwd)"
engine_version="$(cat "$flutter_root/bin/internal/engine.version")"
cache="$flutter_root/bin/cache/artifacts/engine"
base="https://storage.googleapis.com/flutter_infra_release/flutter/$engine_version"

need_tools=0
command -v cmake >/dev/null 2>&1 || need_tools=1
command -v ninja >/dev/null 2>&1 || need_tools=1
command -v x86_64-w64-mingw32-g++ >/dev/null 2>&1 || need_tools=1
if [ "$need_tools" -eq 1 ]; then
  echo "Missing build tools. Install them with:" >&2
  echo "  brew install cmake ninja mingw-w64" >&2
  exit 1
fi

# --- Engine artifacts -------------------------------------------------------
# `unpack_windows` reads these from the Flutter cache, so a macOS host has to
# download the Windows ones itself.
fetch() { # <dir> <zip url>
  local dir="$1" url="$2" tmp
  tmp="$(mktemp -d)"
  echo "downloading $(basename "$url")"
  curl -fsSL -o "$tmp/a.zip" "$url"
  mkdir -p "$cache/$dir"
  unzip -oq "$tmp/a.zip" -d "$cache/$dir"
  rm -rf "$tmp"
}

[ -f "$cache/windows-x64/flutter_windows.dll" ] || \
  fetch windows-x64 "$base/windows-x64/windows-x64-flutter.zip"
[ -f "$cache/windows-x64/flutter-cpp-client-wrapper.zip" ] || \
  fetch windows-x64 "$base/windows-x64/flutter-cpp-client-wrapper.zip"
[ -d "$cache/windows-x64/cpp_client_wrapper" ] || \
  fetch windows-x64 "$base/windows-x64/flutter-cpp-client-wrapper.zip"
[ -f "$cache/windows-x64-debug/flutter_windows.dll" ] || \
  fetch windows-x64-debug "$base/windows-x64-debug/windows-x64-flutter.zip"
[ -f "$cache/windows-x64/icudtl.dat" ] || \
  fetch windows-x64 "$base/windows-x64/artifacts.zip"
for mode_dir in windows-x64 windows-x64-debug windows-x64-profile windows-x64-release; do
  mkdir -p "$cache/$mode_dir"
  [ -f "$cache/$mode_dir/icudtl.dat" ] || \
    cp "$cache/windows-x64/icudtl.dat" "$cache/$mode_dir/" 2>/dev/null || true
done

# --- Dependencies and ephemeral config --------------------------------------
"$flutter_bin" pub get >/dev/null

# Plugins whose Windows build shells out to MSVC-only tooling (NuGet + MSBuild
# imports) cannot be cross-compiled with MinGW. They are dropped from the
# generated registrant so the rest of the app still builds; the Dart side treats
# their channels as absent, exactly like an unsupported platform.
WINDOWS_SKIP_PLUGINS=(
  # Run cppwinrt.exe (a Windows binary) at configure time to generate
  # projections, so they cannot be built from macOS.
  geolocator_windows
  permission_handler_windows
  # Needs the CppWinRT projection generator and ATL headers, both MSVC-only.
  flutter_local_notifications_windows
)

python3 - "$root" ${WINDOWS_SKIP_PLUGINS[@]+"${WINDOWS_SKIP_PLUGINS[@]}"} <<'PY'
import re, sys

root, *skip = sys.argv[1:]
plugins_cmake = f"{root}/windows/flutter/generated_plugins.cmake"
registrant = f"{root}/windows/flutter/generated_plugin_registrant.cc"

if skip:
    text = open(plugins_cmake).read()
    for name in skip:
        text = re.sub(rf"^\s*{re.escape(name)}\s*$\n", "", text, flags=re.M)
    open(plugins_cmake, "w").write(text)

    text = open(registrant).read()
    for name in skip:
        # Drop the include and the `XRegisterWithRegistrar(...)` call, which is
        # always two lines: the call and its closing `));`.
        text = re.sub(rf"^#include <[^>]*{re.escape(name)}[^>]*>\n", "", text, flags=re.M)
        text = re.sub(
            rf"^\s*\w*RegisterWithRegistrar\(\s*\n\s*registry->GetRegistrarForPlugin\([^\n]*{re.escape(name)}[^\n]*\n\s*\)\);\n",
            "", text, flags=re.M | re.I)
    open(registrant, "w").write(text)
PY

mkdir -p windows/flutter/ephemeral
version_line="$("$flutter_bin" --version --machine 2>/dev/null | tr -d '\n ' || true)"
flutter_version="${version_line#*\"frameworkVersion\":\"}"
flutter_version="${flutter_version%%\"*}"
[ -n "$flutter_version" ] || flutter_version="0.0.0"
IFS=. read -r v_major v_minor v_patch <<<"$flutter_version"

cat > windows/flutter/ephemeral/generated_config.cmake <<EOF
set(FLUTTER_ROOT "$flutter_root")
set(FLUTTER_VERSION "$flutter_version")
set(FLUTTER_VERSION_MAJOR $v_major)
set(FLUTTER_VERSION_MINOR $v_minor)
set(FLUTTER_VERSION_PATCH $v_patch)
set(FLUTTER_VERSION_BUILD 0)
set(FLUTTER_TARGET "lib/main.dart")
set(FLUTTER_TARGET_PLATFORM "windows-x64")
set(PROJECT_DIR "$root")
EOF

# --- NuGet stand-in ---------------------------------------------------------
# Plugin configure steps call `nuget install` for header-only Windows libraries
# (WIL, CppWinRT). The shim downloads the same .nupkg archives without needing
# the Windows-only nuget.exe.
shim_dir="$(mktemp -d)"
ln -sf "$root/tool/windows/nuget-shim" "$shim_dir/nuget"
export PATH="$shim_dir:$PATH"

# --- Configure and build ----------------------------------------------------
build_dir="build/windows/x64"
bundle_dir="$root/$build_dir/runner/Debug"

cmake -S windows -B "$build_dir" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/tool/windows/mingw-toolchain.cmake" \
  -DCMAKE_BUILD_TYPE=Debug \
  -DCMAKE_INSTALL_PREFIX="$bundle_dir"

# ObjectBox ships an MSVC import library; generate a MinGW one from the DLL's
# export table so the plugin target has something GNU ld understands.
obx_dll="$(find "$build_dir/_deps" -path '*objectbox-download-src/lib/objectbox.dll' 2>/dev/null | head -1)"
if [ -n "$obx_dll" ]; then
  obx_dir="$(dirname "$obx_dll")"
  if [ ! -f "$obx_dir/libobjectbox.dll.a" ]; then
    objdump -p "$obx_dll" |
      sed -n '/Ordinal\/Name Pointer/,/^$/p' |
      awk '/^\s*\[[[:space:]]*[0-9]+\]/{print $NF}' |
      { echo "LIBRARY objectbox.dll"; echo "EXPORTS"; cat; } > "$obx_dir/objectbox.def"
    x86_64-w64-mingw32-dlltool -d "$obx_dir/objectbox.def" \
      -l "$obx_dir/libobjectbox.dll.a" -D objectbox.dll
  fi
fi

cmake --build "$build_dir"
cmake --install "$build_dir"

echo
echo "Windows debug bundle: $bundle_dir"
ls -1 "$bundle_dir" 2>/dev/null || true
