set(SP_QWEN_NATIVE_DIR "${CMAKE_CURRENT_LIST_DIR}")
set(SP_QWEN_CARGO "$ENV{SP_QWEN_CARGO}" CACHE FILEPATH "Absolute path to cargo.exe for the native Qwen sidecar")
if(NOT SP_QWEN_CARGO)
  find_program(SP_QWEN_CARGO_DISCOVERED NAMES cargo.exe cargo
    HINTS "$ENV{CARGO_HOME}/bin" "$ENV{USERPROFILE}/.cargo/bin")
  if(NOT SP_QWEN_CARGO_DISCOVERED)
    message(FATAL_ERROR "Qwen native build requires Rust (tested with 1.100.1, x86_64-pc-windows-msvc). Set SP_QWEN_CARGO to cargo.exe or install Rust for development/CI; end users do not need Rust.")
  endif()
  set(SP_QWEN_CARGO "${SP_QWEN_CARGO_DISCOVERED}" CACHE FILEPATH "Absolute path to cargo.exe for the native Qwen sidecar" FORCE)
endif()
if(NOT EXISTS "${SP_QWEN_CARGO}")
  message(FATAL_ERROR "SP_QWEN_CARGO does not exist: ${SP_QWEN_CARGO}")
endif()

set(SP_QWEN_EXE "${SP_QWEN_NATIVE_DIR}/target/release/sp-qwen-asr-server.exe")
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
