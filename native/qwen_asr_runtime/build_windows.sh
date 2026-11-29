#!/usr/bin/env bash
set -euo pipefail

native_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cargo="${SP_QWEN_CARGO:-}"
if [[ -z "${cargo}" && -n "${CARGO_HOME:-}" ]]; then
  cargo="${CARGO_HOME}/bin/cargo.exe"
fi
if [[ -n "${cargo}" ]] && command -v cygpath >/dev/null 2>&1; then
  cargo="$(cygpath -u "${cargo}")"
fi
if [[ -z "${cargo}" ]]; then
  cargo="$(command -v cargo || true)"
fi
if [[ -z "${cargo}" || ! -f "${cargo}" ]]; then
  echo "Qwen native build requires Rust for development/CI (tested with 1.100.1, x86_64-pc-windows-msvc). Set SP_QWEN_CARGO to cargo.exe; end users do not need Rust." >&2
  exit 1
fi

"${cargo}" build --locked --release \
  --manifest-path "${native_dir}/Cargo.toml" \
  --target-dir "${native_dir}/target"
[[ -s "${native_dir}/target/release/sp-qwen-asr-server.exe" ]] || {
  echo "Missing native Windows x64 sidecar after cargo build." >&2
  exit 1
}
