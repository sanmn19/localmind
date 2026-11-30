# Windows desktop build

LocalMind is a Flutter app; the Windows target is the same code as macOS with
the desktop shell (`isDesktop`) instead of the mobile shell.

## Status

| Piece | State |
|-------|-------|
| `windows/` runner + CMake | in the repo, builds on Windows |
| Platform guards (`isDesktop`) | in the repo, tested |
| Release build + installers | **works on CI** — see below |
| Debug bundle from macOS (`tool/windows/build_debug.sh`) | **blocked** — see below |

## Download the builds

GitHub Actions builds on `windows-latest` (free for public repos). The
`Windows` workflow produces one artifact, `localmind-windows-x64`:

- `LocalMind-<version>-windows-x64-portable.zip` — unzip and run `localmind.exe`
- `LocalMind-Setup-<version>-x64.exe` — Inno Setup installer, Start Menu and
  optional desktop shortcut
- `LocalMind-<version>-x64.msi` — WiX installer, installs to
  `C:\Program Files\LocalMind` (no shortcuts)

The installers are unsigned, so Windows SmartScreen shows "unknown publisher";
*More info → Run anyway* proceeds.

## Build on Windows

```bat
flutter pub get
flutter build windows --release
```

Output: `build\windows\x64\runner\Release\`.

## Build from macOS (experimental, no VM)

`tool/windows/build_debug.sh` cross-compiles the C++ side with MinGW-w64 and
downloads the Windows engine artifacts from the Flutter CDN. It proves the
runner and most plugins compile off Windows, but it does **not** currently
finish: the Dart bundle step is blocked.

Requirements:

```sh
brew install cmake ninja mingw-w64
FLUTTER_BIN=~/fvm/versions/3.44.2/bin/flutter ./tool/windows/build_debug.sh
```

### What works

- Flutter's `windows-x64` engine artifacts download and unpack on macOS.
- `windows/CMakeLists.txt`, the runner, and the C++ client wrapper compile with
  MinGW (`x86_64-w64-mingw32-g++`), and link against the MSVC-built
  `flutter_windows.dll` — the embedder exposes a C API, so there is no C++ ABI
  crossing.
- Most plugins compile unchanged (`url_launcher_windows`, `objectbox`,
  `flutter_tts`, `flutter_secure_storage_windows`, `speech_to_text_windows`,
  `audioplayers_windows` with the NuGet shim, …).
- `tool/windows/nuget-shim` replaces the Windows-only `nuget.exe` for plugins
  that fetch header-only packages (WIL, CppWinRT).

### Why the bundle is blocked

`flutter build bundle --target-platform windows-x64` compiles the Dart code but
then runs the native-asset hooks. For a Windows target those hooks need the MSVC
compiler, and Flutter finds it through Visual Studio:

```
Target dart_build failed: Error: %PROGRAMFILES(X86)% environment variable not found.
  at VisualStudio._vswherePath (flutter_tools/src/windows/visual_studio.dart:264)
  at cCompilerConfigWindows (.../native_assets/windows/native_assets.dart:19)
```

No Windows compiler exists on a macOS host, and the hooks cannot be disabled:
`flutter_gemma`, `flutter_gemma_litertlm`, `llamadart`, `objective_c` and
`pdfium_dart` require the dart-assets feature, so `--no-enable-native-assets`
fails with "Package(s) ... require the dart assets feature to be enabled".

Release builds hit a second, independent wall: AOT needs
`windows-x64-release/gen_snapshot`, a Windows executable.

### Plugins skipped by the script

These need MSVC-only tools at configure time and are dropped from the generated
registrant for the cross-build (their channels are simply absent at runtime):

- `geolocator_windows`, `permission_handler_windows`,
  `flutter_local_notifications_windows` — run `cppwinrt.exe` / need ATL.

### Recommended path

Build on GitHub Actions `windows-latest` (free for public repositories) and
download the artifact. That is a real Windows toolchain with no local VM.
