# Native Qwen ASR runtime (Windows x64)

`sp-qwen-asr-server.exe` is the local Rust/wgpu sidecar for Qwen3-ASR-0.6B
recognition followed by Qwen3-ForcedAligner-Ultra word alignment. It is not the
legacy Python/faster-whisper service and does not download models itself.

## End-user installation

Windows builds install the sidecar **next to `sp_player.exe`**, not inside
`components/`. The existing bundled `ffmpeg.exe` must be in that same directory
for non-WAV decoding. Users need neither Rust nor Python for this Qwen path.
The player manages the hidden process, authenticated loopback service, health
checks and lifetime; do not launch it as a separate user-facing application.
The sidecar limits dynamic DLL lookup to Windows System32 and suppresses native
fault dialogs. This avoids loading the Chromium development Vulkan loader shipped
beside the main player; it does not remove or change the player's DLLs. FFmpeg runs
as a separate no-console process with its own executable-directory dependencies.

Models remain external to the portable ZIP / installer. Under the configured
component root, install these catalog files (10 total, 3,424,981,595 bytes):

- `asr-models/qwen3-asr-0.6b/`: `config.json`, `model.safetensors`, `tokenizer.json`.
- `asr-models/qwen3-forced-aligner-ultra/`: `config.json`, `model.safetensors`,
  `tokenizer.json`, `tokenizer_config.json`, `local_head/config.json`,
  `local_head/model.safetensors`, `local_head/normalizer.json`.

The model catalog pins source revisions, file lengths and SHA-256 digests.
Readiness requires both complete, verified models, including the Ultra local
head. The Qwen runtime component describes the bundled executable: no runtime
ZIP download or ZIP import is required. Installing old Whisper assets does not
make Qwen ready. Windows local subtitle generation always uses Qwen and never
silently falls back to Whisper. Live captions choose Nemotron or Whisper
explicitly; those components and any legacy Python runtime are independent.

## Development and CI prerequisites

- Rust with the **`x86_64-pc-windows-msvc`** host/target (tested with **1.100.1**;
  the Windows build workflow selects that version).
- Visual Studio 2022 C++ desktop tools and Windows SDK, plus CMake.
- Flutter's existing Windows prerequisites and the existing FFmpeg provisioning
  (`windows/scripts/fetch_ffmpeg.ps1`).

Keep `Cargo.lock` and all required `vendor/` source/model assets in source
control. Engine dependencies are local paths; builds must use `--locked
--release`. Do not update upstream sources, run `cargo update`, or generate a
new lockfile as part of release packaging. Cargo registry downloads on a fresh
machine are separate from Qwen weight installation; `--locked` is not offline.
`target/` is ignored and never distributed as source. See
[THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES) for exact revisions and license caveats.

### Local Flutter build

Set process-local environment variables before invoking the build. No global
PATH edit is required:

```powershell
$env:SP_QWEN_CARGO = 'C:\path\to\cargo\bin\cargo.exe'
$env:CARGO_HOME = 'C:\path\to\cargo'
$env:RUSTUP_HOME = 'C:\path\to\rustup'
flutter build windows --release
```

`windows/CMakeLists.txt` includes `windows.cmake`. It resolves cargo from the
`SP_QWEN_CARGO` environment variable / CMake `FILEPATH` cache option, then from
`CARGO_HOME/bin`, the usual user Rust installation or PATH. A direct CMake
configuration can pass `-DSP_QWEN_CARGO=C:/path/to/cargo.exe`. An existing cache
keeps its chosen cargo path: update that cache option when moving toolchains.
Cargo inherits `CARGO_HOME` / `RUSTUP_HOME`; nested native builds receive the
absolute CMake executable through `CMAKE`. The custom target runs Cargo's
incremental locked Release build before the Flutter runner, including when the
runner is Debug/Profile, using `native/qwen_asr_runtime/target/release/`.

The Flutter **x64 Release** install output is
`build/windows/x64/runner/Release/`: `sp_player.exe`,
`sp-qwen-asr-server.exe`, `ffmpeg.exe`, normal Flutter support files and
`licenses/qwen_asr_runtime/`. Copy the entire bundle, not only the executable.
No Qwen model download is part of the build. Do not place models in packaging
staging trees; installers/portable archives must exclude `components/`.

### Standalone native build

```bash
bash native/qwen_asr_runtime/build_windows.sh
```

The shared helper honors `SP_QWEN_CARGO` / `CARGO_HOME` and uses:

```text
cargo build --locked --release --manifest-path native/qwen_asr_runtime/Cargo.toml --target-dir native/qwen_asr_runtime/target
```

CI and `.github/scripts/release_windows.sh` run the helper before Flutter's
CMake build. Neither entry point installs models. Hosted/self-hosted release
runners must provision Rust as well as Flutter; a pre-existing native binary
is not a substitute for rebuilding the locked source.

## Service contract

The player supplies `--model`, `--align-model`, `--token`, `--log-file`,
`--parent-pid`, optional `--port` (default 8010) and `--backend` (`auto`, `gpu`,
`cpu`). The server binds only to `127.0.0.1`. Its authenticated health response
reports engine identity, protocol version, loaded model directories and actual
ASR/aligner devices; a listening port alone is not readiness. It accepts one
recognition job at a time, exposes structured stage progress and real aligned
word timestamps. Missing models, local head or FFmpeg are errors, not a reason
to substitute another ASR engine. GPU/CPU compute selection does not change
that engine identity.

## Verification evidence and limits

This implementation round built `target/release/sp-qwen-asr-server.exe` and
passed **5 Rust tests**. All 10 real 0.6B + Ultra files were downloaded and
verified by SHA-256. The native service successfully recognized and aligned a
**synthesized English WAV** on an **RTX 4070 Ti (Vulkan)**, returning nonuniform
word timestamps. Auth-required and concurrent-request rejection checks also
passed, and the PE subsystem was verified as GUI (no console).

This was **not a human recording**, a long-form benchmark, a CPU/AMD/Intel
validation, a DX12/DXC validation, or a complete Flutter/installer end-to-end
run. Do not present the short synthetic smoke test as a quality or latency
claim for general media. The application must continue to launch all helpers
without visible windows; packaging must not launch the player for validation.
