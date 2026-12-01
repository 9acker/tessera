cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# libgcc_s first among the libraries the app needs (Tessera patch). The Flutter
# engine exports part of its own unwinder (_Unwind_RaiseException, _Unwind_GetIP,
# ... but not _Unwind_Backtrace or _Unwind_GetIPInfo); listed before libgcc_s, it
# won the symbol lookup, so Rust mixed the two unwinders and crashed (SIGSEGV)
# whenever it unwound: on every panic and on every error that captures a
# backtrace (anyhow does, as flutter_rust_bridge sets RUST_BACKTRACE=1).
target_link_options(${BINARY_NAME} PRIVATE "LINKER:--no-as-needed,-lgcc_s,--as-needed")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
