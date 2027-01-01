# fcitx5 addon of the Tsuzuri input method.
cmake_minimum_required(VERSION 3.16)
project(fcitx5-tsuzuri VERSION 0.2.2 LANGUAGES C CXX)

if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "/usr" CACHE PATH "fcitx5 only loads addons from its own prefix" FORCE)
endif()
set(CMAKE_CXX_STANDARD 20)  # fcitx5 5.1 headers use std::span and std::source_location
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
endif()
include(GNUInstallDirs)
include(CTest)

option(TSUZURI_BUILD_ADDON "Build the fcitx5 addon (needs the fcitx5 development packages)" ON)
option(TSUZURI_INSTALL_MODEL "Install the packed model as share/tsuzuri/model.tsz" ON)
set(TSUZURI_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." CACHE PATH "Tsuzuri repository root")
set(TSUZURI_MODEL "${TSUZURI_ROOT}/models/tsuzuri-v1.tsz" CACHE FILEPATH "Packed model (tsuzuri pack)")
set(TSUZURI_FFI_LIB "" CACHE FILEPATH "Prebuilt libtsuzuri_ffi.a; built with cargo when empty")
set(TSUZURI_CARGO_TARGET_DIR "${CMAKE_CURRENT_BINARY_DIR}/cargo" CACHE PATH "cargo --target-dir for the engine")

# --- the Rust engine (static library with a C ABI) --------------------------------------------------------
if(NOT TSUZURI_FFI_LIB)
  find_program(CARGO cargo REQUIRED)
  set(TSUZURI_FFI_LIB "${TSUZURI_CARGO_TARGET_DIR}/release/libtsuzuri_ffi.a")
  # cargo tracks its own sources; run it on every build
  add_custom_target(tsuzuri_ffi_build ALL
    COMMAND "${CARGO}" build --release -p tsuzuri-ffi --manifest-path "${TSUZURI_ROOT}/Cargo.toml"
            --target-dir "${TSUZURI_CARGO_TARGET_DIR}"
    BYPRODUCTS "${TSUZURI_FFI_LIB}"
    USES_TERMINAL
    COMMENT "cargo build -p tsuzuri-ffi")
endif()
find_package(Threads REQUIRED)
add_library(tsuzuri_ffi STATIC IMPORTED GLOBAL)
set_target_properties(tsuzuri_ffi PROPERTIES
  IMPORTED_LOCATION "${TSUZURI_FFI_LIB}"
  INTERFACE_INCLUDE_DIRECTORIES "${TSUZURI_ROOT}/crates/tsuzuri-ffi/include"
  INTERFACE_LINK_LIBRARIES "Threads::Threads;${CMAKE_DL_LIBS};m")

file(READ "${TSUZURI_ROOT}/crates/tsuzuri-ffi/include/tsuzuri.h" _tsuzuri_header)
if(_tsuzuri_header MATCHES "tsz_candidates")
  set(TSUZURI_HAVE_CANDIDATES ON)
endif()
if(_tsuzuri_header MATCHES "tsz_unit_start")
  set(TSUZURI_HAVE_UNIT_START ON)
endif()

# --- platform-independent core (key map, session), tested without fcitx5 ---------------------------------
add_library(tsuzuri_core STATIC src/keymap.cpp src/session.cpp src/ffi_converter.cpp)
set_target_properties(tsuzuri_core PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(tsuzuri_core PUBLIC src)
target_link_libraries(tsuzuri_core PUBLIC tsuzuri_ffi)
target_compile_options(tsuzuri_core PRIVATE -Wall -Wextra)
if(TSUZURI_HAVE_CANDIDATES)
  target_compile_definitions(tsuzuri_core PRIVATE TSUZURI_HAVE_CANDIDATES=1)
endif()
if(TSUZURI_HAVE_UNIT_START)
  target_compile_definitions(tsuzuri_core PRIVATE TSUZURI_HAVE_UNIT_START=1)
endif()
if(TARGET tsuzuri_ffi_build)
  add_dependencies(tsuzuri_core tsuzuri_ffi_build)
endif()

set(TSUZURI_ADDON_DIR "${CMAKE_INSTALL_LIBDIR}/fcitx5")
set(TSUZURI_PKGDATA_DIR "${CMAKE_INSTALL_DATADIR}/fcitx5")

# --- the fcitx5 addon --------------------------------------------------------------------------------------
if(TSUZURI_BUILD_ADDON)
  find_package(Fcitx5Core 5.0.0 REQUIRED)
  add_library(tsuzuri MODULE src/engine.cpp)
  target_link_libraries(tsuzuri PRIVATE Fcitx5::Core tsuzuri_core)
  # CandidateWord::setComment (the lighter text after a candidate) is there from fcitx5 5.1.9.
  if(Fcitx5Core_VERSION VERSION_GREATER_EQUAL 5.1.9)
    target_compile_definitions(tsuzuri PRIVATE TSUZURI_HAVE_CANDIDATE_COMMENT)
  endif()
  target_compile_options(tsuzuri PRIVATE -Wall -Wextra)
  target_compile_definitions(tsuzuri PRIVATE TSUZURI_DATADIR="${CMAKE_INSTALL_FULL_DATADIR}/tsuzuri"
                                             TSUZURI_LOCALEDIR="${CMAKE_INSTALL_FULL_LOCALEDIR}")
  # export only the addon entry point, not the engine's Rust symbols
  target_link_options(tsuzuri PRIVATE "LINKER:--exclude-libs,ALL" "LINKER:--as-needed")
  if(DEFINED FCITX_INSTALL_ADDONDIR AND NOT FCITX_INSTALL_ADDONDIR STREQUAL "${CMAKE_INSTALL_FULL_LIBDIR}/fcitx5")
    message(WARNING "fcitx5 loads addons from ${FCITX_INSTALL_ADDONDIR}, this installs to "
                    "${CMAKE_INSTALL_FULL_LIBDIR}/fcitx5: configure with -DCMAKE_INSTALL_PREFIX=${FCITX_INSTALL_PREFIX}")
  endif()

  configure_file(data/tsuzuri-addon.conf.in "${CMAKE_CURRENT_BINARY_DIR}/tsuzuri-addon.conf" @ONLY)
  install(TARGETS tsuzuri DESTINATION "${TSUZURI_ADDON_DIR}")
  install(FILES "${CMAKE_CURRENT_BINARY_DIR}/tsuzuri-addon.conf" DESTINATION "${TSUZURI_PKGDATA_DIR}/addon"
          RENAME tsuzuri.conf)
  install(FILES data/tsuzuri.conf DESTINATION "${TSUZURI_PKGDATA_DIR}/inputmethod")
  install(FILES data/fcitx-tsuzuri.svg DESTINATION "${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps")

  # interface strings: English in the source, 繁體中文 and 日本語 from po/ (gettext domain fcitx5-tsuzuri)
  find_program(MSGFMT msgfmt REQUIRED)
  set(_tsuzuri_mos "")
  foreach(_lang zh_TW ja)
    set(_mo "${CMAKE_CURRENT_BINARY_DIR}/locale/${_lang}/LC_MESSAGES/fcitx5-tsuzuri.mo")
    add_custom_command(OUTPUT "${_mo}"
      COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/locale/${_lang}/LC_MESSAGES"
      COMMAND "${MSGFMT}" --check -o "${_mo}" "${CMAKE_CURRENT_SOURCE_DIR}/po/${_lang}.po"
      DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/po/${_lang}.po"
      COMMENT "msgfmt po/${_lang}.po")
    list(APPEND _tsuzuri_mos "${_mo}")
    install(FILES "${_mo}" DESTINATION "${CMAKE_INSTALL_LOCALEDIR}/${_lang}/LC_MESSAGES")
  endforeach()
  add_custom_target(tsuzuri_translations ALL DEPENDS ${_tsuzuri_mos})
endif()

if(TSUZURI_INSTALL_MODEL)
  if(EXISTS "${TSUZURI_MODEL}")
    # the file itself: install(FILES) copies a symbolic link as a link, which would point nowhere once installed
    get_filename_component(_tsuzuri_model_file "${TSUZURI_MODEL}" REALPATH)
    install(FILES "${_tsuzuri_model_file}" DESTINATION "${CMAKE_INSTALL_DATADIR}/tsuzuri" RENAME model.tsz)
  else()
    message(WARNING "no model at ${TSUZURI_MODEL}: install it later as ~/.local/share/tsuzuri/model.tsz")
  endif()
endif()

# --- tests -------------------------------------------------------------------------------------------------
if(BUILD_TESTING)
  add_subdirectory(test)
endif()

# --- .deb (cpack -G DEB) -----------------------------------------------------------------------------------
set(CPACK_GENERATOR "DEB")
set(CPACK_PACKAGE_NAME "fcitx5-tsuzuri")
set(CPACK_PACKAGE_VENDOR "ExpTechTW")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY "Tsuzuri: Chinese (zhuyin), English and Japanese mixed input for fcitx5")
set(CPACK_DEBIAN_PACKAGE_MAINTAINER "ExpTechTW Tsuzuri")
set(CPACK_DEBIAN_PACKAGE_SECTION "utils")
set(CPACK_DEBIAN_PACKAGE_DEPENDS "fcitx5")
set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON)
set(CPACK_DEBIAN_FILE_NAME DEB-DEFAULT)
set(CPACK_STRIP_FILES ON)
include(CPack)
