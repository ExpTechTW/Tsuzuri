# Tsuzuri.dll: the TSF text service, linking the Rust engine (crates/tsuzuri-ffi) as a static library.
#
#   MSVC:  cargo build --release -p tsuzuri-ffi
#          cmake -S platform/windows -B build/windows -A x64
#          cmake --build build/windows --config Release
#   mingw: platform/windows/build-mingw.sh (cross from macOS / Linux, or in MSYS2)
#
# TSUZURI_FFI_LIB overrides where the static library is looked for (e.g. another Rust target).
cmake_minimum_required(VERSION 3.20)
project(Tsuzuri LANGUAGES C CXX RC)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

get_filename_component(TSZ_REPO "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)

# --- the Rust static library -------------------------------------------------------------------------------
if(MSVC)
  if(CMAKE_GENERATOR_PLATFORM STREQUAL "Win32" OR CMAKE_SIZEOF_VOID_P EQUAL 4)
    set(TSZ_RUST_TARGET i686-pc-windows-msvc)
  elseif(CMAKE_GENERATOR_PLATFORM STREQUAL "ARM64")
    set(TSZ_RUST_TARGET aarch64-pc-windows-msvc)
  else()
    set(TSZ_RUST_TARGET x86_64-pc-windows-msvc)
  endif()
  set(TSZ_FFI_NAME tsuzuri_ffi.lib)
else()
  set(TSZ_RUST_TARGET x86_64-pc-windows-gnu)
  set(TSZ_FFI_NAME libtsuzuri_ffi.a)
endif()
set(TSUZURI_FFI_LIB "" CACHE FILEPATH "tsuzuri-ffi static library (default: target/<rust target>/release, then target/release)")
if(NOT TSUZURI_FFI_LIB)
  foreach(dir "${TSZ_REPO}/target/${TSZ_RUST_TARGET}/release" "${TSZ_REPO}/target/release")
    if(EXISTS "${dir}/${TSZ_FFI_NAME}")
      set(TSUZURI_FFI_LIB "${dir}/${TSZ_FFI_NAME}")
      break()
    endif()
  endforeach()
endif()
if(NOT TSUZURI_FFI_LIB OR NOT EXISTS "${TSUZURI_FFI_LIB}")
  message(FATAL_ERROR "tsuzuri-ffi not found: run `cargo build --release -p tsuzuri-ffi --target ${TSZ_RUST_TARGET}` "
                      "first, or pass -DTSUZURI_FFI_LIB=<path to ${TSZ_FFI_NAME}>")
endif()
message(STATUS "tsuzuri-ffi: ${TSUZURI_FFI_LIB}")

# What the Rust standard library needs from Windows (`rustc --print native-static-libs`).
set(TSZ_RUST_SYSLIBS kernel32 ntdll userenv ws2_32 dbghelp synchronization)

# --- platform-independent core (also built into the host tests) -------------------------------------------
add_library(tsuzuri_core STATIC
  src/core/keymap.cpp
  src/core/composer.cpp
  src/core/candidate_layout.cpp)
target_include_directories(tsuzuri_core PUBLIC src/core)

# --- the DLL -------------------------------------------------------------------------------------------------
add_library(Tsuzuri SHARED
  src/tsf/dllmain.cpp
  src/tsf/register.cpp
  src/tsf/guids.cpp
  src/tsf/text_service.cpp
  src/tsf/display_attribute.cpp
  src/tsf/candidate_window.cpp
  src/tsf/theme.cpp
  src/tsf/engine_bridge.cpp
  src/tsf/tsuzuri.def
  res/tsuzuri.rc)
set_target_properties(Tsuzuri PROPERTIES PREFIX "" OUTPUT_NAME Tsuzuri)
set_source_files_properties(res/tsuzuri.rc PROPERTIES OBJECT_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/res/tsuzuri.ico")
# res/: rc.exe and windres look for the icon on the include path
target_include_directories(Tsuzuri PRIVATE src res "${TSZ_REPO}/crates/tsuzuri-ffi/include")
target_compile_definitions(Tsuzuri PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX _WIN32_WINNT=0x0A00)
target_link_libraries(Tsuzuri PRIVATE tsuzuri_core "${TSUZURI_FFI_LIB}"
  ole32 oleaut32 uuid user32 gdi32 advapi32 d2d1 dwrite ${TSZ_RUST_SYSLIBS})

if(MSVC)
  # UTF-8 sources; the Rust static library is built against the dynamic CRT (/MD)
  set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
  target_compile_options(tsuzuri_core PRIVATE /utf-8 /W4 /permissive-)
  target_compile_options(Tsuzuri PRIVATE /utf-8 /W4 /permissive- /EHsc)
  # Debug C++ against the release Rust library: both must use the same (release) CRT
  set_property(TARGET Tsuzuri tsuzuri_core PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreadedDLL")
else()
  target_compile_options(tsuzuri_core PRIVATE -Wall -Wextra)
  target_compile_options(Tsuzuri PRIVATE -Wall -Wextra -Wno-unknown-pragmas -Wno-cast-function-type)
  # one self-contained DLL: no libstdc++ / libgcc / winpthread DLLs next to it
  target_link_options(Tsuzuri PRIVATE -static -static-libgcc -static-libstdc++ -Wl,--enable-stdcall-fixup
    -Wl,--gc-sections $<$<NOT:$<CONFIG:Debug>>:-s>)
endif()

# --- tests ---------------------------------------------------------------------------------------------------
include(CTest)
if(BUILD_TESTING)
  add_executable(composer_test tests/composer_test.cpp)
  target_link_libraries(composer_test PRIVATE tsuzuri_core)
  if(MSVC)
    target_compile_options(composer_test PRIVATE /utf-8 /EHsc)
    set_property(TARGET composer_test PROPERTY MSVC_RUNTIME_LIBRARY "MultiThreadedDLL")
  else()
    target_link_options(composer_test PRIVATE -static)
  endif()
  add_test(NAME composer_test COMMAND composer_test)
endif()
