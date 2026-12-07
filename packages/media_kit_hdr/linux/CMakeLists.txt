# The Linux surface plugin: libmpv's render API with the gpu-next renderer
# into a 10-bit EGL wl_subsurface tagged through wp_color_management_v1.
#
# Configured two ways:
# - by an app's `flutter build linux`, which provides the `flutter` target and
#   apply_standard_settings: builds the plugin library;
# - standalone, for the unit tests only, on any host with the pkg-config
#   dependencies below:
#     cmake -S linux -B <build dir> -DBUILD_TESTING=ON
#     cmake --build <build dir> && ctest --test-dir <build dir>
cmake_minimum_required(VERSION 3.13)

# C for the wayland-scanner generated protocol code.
set(PROJECT_NAME "media_kit_hdr")
project(${PROJECT_NAME} LANGUAGES C CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "media_kit_hdr_plugin")

# Wayland, EGL and libmpv's render API. No GL library: mpv resolves GL through
# eglGetProcAddress. libmpv is the system one media_kit_video's Linux build
# already links (pkg-config `mpv`); the gpu-next renderer needs client API
# 2.7, which src/mpv_renderer_param.h checks at runtime, so older headers
# still build. color-management-v1 is in wayland-protocols' staging tree from
# 1.41 (Ubuntu 24.04 ships 1.45).
find_package(PkgConfig REQUIRED)
pkg_check_modules(MEDIA_KIT_HDR_DEPS REQUIRED IMPORTED_TARGET
  wayland-client wayland-egl egl mpv)
pkg_check_modules(MEDIA_KIT_HDR_WAYLAND_PROTOCOLS REQUIRED
  wayland-protocols>=1.41)
pkg_get_variable(WAYLAND_PROTOCOLS_DIR wayland-protocols pkgdatadir)

pkg_get_variable(WAYLAND_SCANNER_FROM_PKGCONFIG wayland-scanner wayland_scanner)
if(WAYLAND_SCANNER_FROM_PKGCONFIG AND EXISTS "${WAYLAND_SCANNER_FROM_PKGCONFIG}")
  set(WAYLAND_SCANNER "${WAYLAND_SCANNER_FROM_PKGCONFIG}")
else()
  find_program(WAYLAND_SCANNER NAMES wayland-scanner)
  if(NOT WAYLAND_SCANNER)
    message(FATAL_ERROR "wayland-scanner not found")
  endif()
endif()

# Generated into the build tree, and regenerated only when the XML changes;
# never committed.
set(COLOR_MANAGEMENT_XML
  "${WAYLAND_PROTOCOLS_DIR}/staging/color-management/color-management-v1.xml")
set(PROTOCOL_GEN_DIR "${CMAKE_CURRENT_BINARY_DIR}/protocols")
set(COLOR_MANAGEMENT_HEADER "${PROTOCOL_GEN_DIR}/color-management-v1-client.h")
set(COLOR_MANAGEMENT_CODE "${PROTOCOL_GEN_DIR}/color-management-v1-protocol.c")
add_custom_command(
  OUTPUT "${COLOR_MANAGEMENT_HEADER}" "${COLOR_MANAGEMENT_CODE}"
  COMMAND ${CMAKE_COMMAND} -E make_directory "${PROTOCOL_GEN_DIR}"
  COMMAND "${WAYLAND_SCANNER}" client-header
    "${COLOR_MANAGEMENT_XML}" "${COLOR_MANAGEMENT_HEADER}"
  COMMAND "${WAYLAND_SCANNER}" private-code
    "${COLOR_MANAGEMENT_XML}" "${COLOR_MANAGEMENT_CODE}"
  DEPENDS "${COLOR_MANAGEMENT_XML}"
  COMMENT "Generating color-management-v1 protocol code"
  VERBATIM
)
# Every target that compiles against the generated header depends on this, so
# the generation runs once, before any of them, even in parallel builds.
add_custom_target(media_kit_hdr_color_management_protocol
  DEPENDS "${COLOR_MANAGEMENT_HEADER}" "${COLOR_MANAGEMENT_CODE}")

# === Plugin ===
# Only inside an app's Flutter build, which defines these.
if(TARGET flutter AND COMMAND apply_standard_settings)
  add_library(${PLUGIN_NAME} SHARED
    "media_kit_hdr_plugin.cc"
    "src/call_queue.h"
    "src/color_target.cc"
    "src/mpv_surface_plugin.cc"
    "src/mpv_wayland_surface.cc"
    "src/output_description.cc"
    "src/wayland_display.cc"
    "${COLOR_MANAGEMENT_HEADER}"
    "${COLOR_MANAGEMENT_CODE}"
  )
  add_dependencies(${PLUGIN_NAME} media_kit_hdr_color_management_protocol)

  # Apply a standard set of build settings that are configured in the
  # application-level CMakeLists.txt.
  apply_standard_settings(${PLUGIN_NAME})

  # src/color_target.cc uses std::to_chars(double), which needs C++17.
  target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)

  # Symbols are hidden by default to reduce the chance of accidental
  # conflicts between plugins. Only the registration function is exported
  # (FLUTTER_PLUGIN_EXPORT).
  set_target_properties(${PLUGIN_NAME} PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    C_VISIBILITY_PRESET hidden)
  target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

  target_include_directories(${PLUGIN_NAME} INTERFACE
    "${CMAKE_CURRENT_SOURCE_DIR}/include")
  target_include_directories(${PLUGIN_NAME} PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src" "${PROTOCOL_GEN_DIR}")
  target_link_libraries(${PLUGIN_NAME} PRIVATE flutter PkgConfig::GTK
    PkgConfig::MEDIA_KIT_HDR_DEPS)

  # Nothing to bundle: libmpv is the system library.
  set(media_kit_hdr_bundled_libraries
    ""
    PARENT_SCOPE
  )
endif()

# === Tests ===
# Pure C++ unit tests (no Flutter or GTK). Enable with -DBUILD_TESTING=ON.
if(BUILD_TESTING)
  enable_testing()

  add_executable(media_kit_hdr_color_target_test
    "src/color_target.cc"
    "test/color_target_test.cc"
  )
  target_include_directories(media_kit_hdr_color_target_test PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src")
  target_compile_features(media_kit_hdr_color_target_test PRIVATE cxx_std_17)
  add_test(NAME color_target_test COMMAND media_kit_hdr_color_target_test)

  add_executable(media_kit_hdr_call_queue_test "test/call_queue_test.cc")
  target_include_directories(media_kit_hdr_call_queue_test PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src")
  target_compile_features(media_kit_hdr_call_queue_test PRIVATE cxx_std_17)
  add_test(NAME call_queue_test COMMAND media_kit_hdr_call_queue_test)

  # Uses the generated header for the protocol's enum values, so it needs the
  # wayland-client headers, but links nothing from Wayland.
  add_executable(media_kit_hdr_output_description_test
    "src/color_target.cc"
    "src/output_description.cc"
    "test/output_description_test.cc"
    "${COLOR_MANAGEMENT_HEADER}"
  )
  target_include_directories(media_kit_hdr_output_description_test PRIVATE
    "${CMAKE_CURRENT_SOURCE_DIR}/src" "${PROTOCOL_GEN_DIR}"
    ${MEDIA_KIT_HDR_DEPS_INCLUDE_DIRS})
  target_compile_features(media_kit_hdr_output_description_test PRIVATE
    cxx_std_17)
  add_dependencies(media_kit_hdr_output_description_test
    media_kit_hdr_color_management_protocol)
  add_test(NAME output_description_test
    COMMAND media_kit_hdr_output_description_test)
endif()
