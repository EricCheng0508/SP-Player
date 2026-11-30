set(SP_QWEN_NATIVE_DIR "${CMAKE_CURRENT_LIST_DIR}")
set(SP_QWEN_CARGO "$ENV{SP_QWEN_CARGO}" CACHE FILEPATH "Absolute path to cargo.exe for the native Qwen sidecar")
set(SP_QWEN_EXE "${SP_QWEN_NATIVE_DIR}/target/release/sp-qwen-asr-server.exe")

if(NOT SP_QWEN_CARGO)
  find_program(SP_QWEN_CARGO_DISCOVERED NAMES cargo.exe cargo
    HINTS "$ENV{CARGO_HOME}/bin" "$ENV{USERPROFILE}/.cargo/bin")
  set(SP_QWEN_CARGO "${SP_QWEN_CARGO_DISCOVERED}" CACHE FILEPATH "Absolute path to cargo.exe for the native Qwen sidecar" FORCE)
endif()

# The discovered cargo may be a rustup shim without a configured toolchain;
# probe it so those machines fall back to the prebuilt sidecar instead of
# failing mid-build.
set(SP_QWEN_CARGO_USABLE OFF)
if(SP_QWEN_CARGO AND EXISTS "${SP_QWEN_CARGO}")
  execute_process(
    COMMAND "${SP_QWEN_CARGO}" --version
    RESULT_VARIABLE SP_QWEN_CARGO_PROBE
    OUTPUT_QUIET ERROR_QUIET)
  if(SP_QWEN_CARGO_PROBE EQUAL 0)
    set(SP_QWEN_CARGO_USABLE ON)
  endif()
endif()

if(NOT SP_QWEN_CARGO_USABLE)
  # Dev machines without a working Rust toolchain reuse the last prebuilt
  # sidecar instead of failing the whole app build; CI has cargo and
  # rebuilds the sidecar from source.
  if(EXISTS "${SP_QWEN_EXE}")
    message(STATUS "Working cargo not found; reusing prebuilt Qwen sidecar: ${SP_QWEN_EXE}")
    add_custom_target(sp_qwen_asr_runtime ALL
      COMMAND "${CMAKE_COMMAND}" -E echo "Reusing prebuilt sp-qwen-asr-server.exe"
      VERBATIM)
    add_dependencies(${BINARY_NAME} sp_qwen_asr_runtime)
    install(FILES "${SP_QWEN_EXE}"
      DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
    return()
  endif()
  message(FATAL_ERROR "Qwen native build requires Rust (tested with 1.100.1, x86_64-pc-windows-msvc). Set SP_QWEN_CARGO to cargo.exe or install Rust for development/CI; end users do not need Rust.")
endif()
add_custom_target(sp_qwen_asr_runtime ALL
  COMMAND "${CMAKE_COMMAND}" -E env "CMAKE=${CMAKE_COMMAND}"
    "${SP_QWEN_CARGO}" build --locked --release
    --manifest-path "${SP_QWEN_NATIVE_DIR}/Cargo.toml"
    --target-dir "${SP_QWEN_NATIVE_DIR}/target"
  BYPRODUCTS "${SP_QWEN_EXE}"
  WORKING_DIRECTORY "${SP_QWEN_NATIVE_DIR}"
  COMMENT "Building native Qwen ASR sidecar (locked Rust dependencies)"
  VERBATIM)
add_dependencies(${BINARY_NAME} sp_qwen_asr_runtime)
install(FILES "${SP_QWEN_EXE}"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
install(FILES "${SP_QWEN_NATIVE_DIR}/THIRD_PARTY_NOTICES"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/licenses/qwen_asr_runtime" COMPONENT Runtime)
foreach(engine qwen3-asr-wgpu qwen3-aligner-wgpu)
  install(FILES "${SP_QWEN_NATIVE_DIR}/vendor/${engine}/LICENSE"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/licenses/qwen_asr_runtime/${engine}" COMPONENT Runtime)
  install(FILES
    "${SP_QWEN_NATIVE_DIR}/vendor/${engine}/third_party/soxr/LICENCE"
    "${SP_QWEN_NATIVE_DIR}/vendor/${engine}/third_party/soxr/COPYING.LGPL"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/licenses/qwen_asr_runtime/${engine}/soxr" COMPONENT Runtime)
endforeach()
install(FILES "${SP_QWEN_NATIVE_DIR}/vendor/nagisa-rs/README.md" "${SP_QWEN_NATIVE_DIR}/vendor/nagisa-rs/UPSTREAM_LICENSE.txt"
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/licenses/qwen_asr_runtime/nagisa-rs" COMPONENT Runtime)
