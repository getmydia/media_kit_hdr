# Unit tests for the plugin's platform-independent code (no windows.h).
# Configured on its own (cmake -S packages/media_kit_hdr/windows/test) so it
# builds on any host, or from windows/CMakeLists.txt when
# MEDIA_KIT_HDR_BUILD_TESTS=ON.
cmake_minimum_required(VERSION 3.14)
project(media_kit_hdr_windows_tests LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include(FetchContent)
FetchContent_Declare(
  googletest
  URL https://github.com/google/googletest/archive/refs/tags/v1.15.2.tar.gz
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE
)
# Match Flutter's dynamic CRT on MSVC.
set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
set(INSTALL_GTEST OFF CACHE BOOL "" FORCE)
FetchContent_MakeAvailable(googletest)

set(MEDIA_KIT_HDR_SRC_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../src")

add_executable(media_kit_hdr_windows_tests
  "${MEDIA_KIT_HDR_SRC_DIR}/attach_sequence.cpp"
  "${MEDIA_KIT_HDR_SRC_DIR}/display_headroom.cpp"
  "${MEDIA_KIT_HDR_SRC_DIR}/host_geometry.cpp"
  "${MEDIA_KIT_HDR_SRC_DIR}/mpv_worker.cpp"
  "attach_order_test.cpp"
  "display_headroom_test.cpp"
  "host_geometry_test.cpp"
  "mpv_worker_test.cpp"
  "teardown_test.cpp"
  "video_output_test.cpp"
)
target_include_directories(media_kit_hdr_windows_tests PRIVATE
  "${MEDIA_KIT_HDR_SRC_DIR}")
find_package(Threads REQUIRED)
target_link_libraries(media_kit_hdr_windows_tests PRIVATE
  GTest::gtest_main Threads::Threads)

enable_testing()
include(GoogleTest)
gtest_discover_tests(media_kit_hdr_windows_tests)
