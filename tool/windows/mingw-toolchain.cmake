# CMake toolchain for cross-building the Windows runner from macOS with MinGW.
#
# Enable with: cmake -DCMAKE_TOOLCHAIN_FILE=tool/windows/mingw-toolchain.cmake
#
# The Flutter engine itself (`flutter_windows.dll`) is prebuilt by Google; this
# toolchain only compiles the runner, the C++ client wrapper and the plugins.
# The embedder exposes a C API, so linking a MinGW-built executable against the
# MSVC-built engine is safe.

set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_VERSION 10.0)
# "AMD64" (not x86_64) because plugins pick their prebuilt binaries from this
# value; objectbox-c, for one, only publishes an `x64` Windows archive and maps
# AMD64 to it.
set(CMAKE_SYSTEM_PROCESSOR AMD64)

set(_mingw_prefix "x86_64-w64-mingw32")
find_program(CMAKE_C_COMPILER   NAMES ${_mingw_prefix}-gcc)
find_program(CMAKE_CXX_COMPILER NAMES ${_mingw_prefix}-g++)
find_program(CMAKE_RC_COMPILER  NAMES ${_mingw_prefix}-windres)

if(NOT CMAKE_CXX_COMPILER)
  message(FATAL_ERROR
    "MinGW-w64 not found. Install it with: brew install mingw-w64")
endif()

set(CMAKE_FIND_ROOT_PATH /opt/homebrew/Cellar/mingw-w64/14.0.0_3/toolchain-x86_64/${_mingw_prefix}
                         /opt/homebrew/opt/mingw-w64/toolchain-x86_64/${_mingw_prefix})

set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
