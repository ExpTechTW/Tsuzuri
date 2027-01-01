# Cross-compiling Tsuzuri.dll with mingw-w64 (macOS: brew install mingw-w64; Linux: the distribution's
# mingw-w64 packages). Used by build-mingw.sh.
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(TSZ_MINGW_PREFIX x86_64-w64-mingw32)
set(CMAKE_C_COMPILER ${TSZ_MINGW_PREFIX}-gcc)
set(CMAKE_CXX_COMPILER ${TSZ_MINGW_PREFIX}-g++)
set(CMAKE_RC_COMPILER ${TSZ_MINGW_PREFIX}-windres)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
