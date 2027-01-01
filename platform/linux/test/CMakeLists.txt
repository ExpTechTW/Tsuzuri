# test_core: key map and session with a fake converter (no model, no fcitx5).
# test_ffi: the Rust engine through the C ABI on the packed model (skipped without one).
# test_addon: the addon loaded by fcitx5 with its test frontend, end to end (skipped without a model).

add_executable(test_core test_core.cpp)
target_link_libraries(test_core PRIVATE tsuzuri_core)
add_test(NAME core COMMAND test_core)

add_executable(test_ffi test_ffi.cpp)
target_link_libraries(test_ffi PRIVATE tsuzuri_core)
if(TSUZURI_HAVE_CANDIDATES)
  target_compile_definitions(test_ffi PRIVATE TSUZURI_HAVE_CANDIDATES=1)
endif()
if(TSUZURI_HAVE_UNIT_START)
  target_compile_definitions(test_ffi PRIVATE TSUZURI_HAVE_UNIT_START=1)
endif()
add_test(NAME ffi COMMAND test_ffi "${TSUZURI_MODEL}")
set_tests_properties(ffi PROPERTIES SKIP_RETURN_CODE 77)

if(TSUZURI_BUILD_ADDON)
  find_package(Fcitx5ModuleTestFrontend QUIET)
  if(TARGET Fcitx5::Module::TestFrontend)
    # fcitx5 finds addon/tsuzuri.conf and inputmethod/tsuzuri.conf under testdata/, the library next to it
    set(_data "${CMAKE_CURRENT_BINARY_DIR}/testdata")
    file(MAKE_DIRECTORY "${_data}/addon" "${_data}/inputmethod")
    configure_file("${PROJECT_BINARY_DIR}/tsuzuri-addon.conf" "${_data}/addon/tsuzuri.conf" COPYONLY)
    configure_file("${PROJECT_SOURCE_DIR}/data/tsuzuri.conf" "${_data}/inputmethod/tsuzuri.conf" COPYONLY)
    add_executable(test_addon test_addon.cpp)
    target_link_libraries(test_addon PRIVATE Fcitx5::Core Fcitx5::Module::TestFrontend)
    target_compile_definitions(test_addon PRIVATE
      TESTING_BINARY_DIR="${CMAKE_CURRENT_BINARY_DIR}"
      TESTING_ADDON_DIR="$<TARGET_FILE_DIR:tsuzuri>"
      TESTING_DATA_DIR="${_data}")
    add_dependencies(test_addon tsuzuri)
    add_test(NAME addon COMMAND test_addon "${TSUZURI_MODEL}")
    set_tests_properties(addon PROPERTIES SKIP_RETURN_CODE 77 TIMEOUT 60)
  else()
    message(STATUS "fcitx5 test frontend not found: the end-to-end addon test is not built")
  endif()
endif()
