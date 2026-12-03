# Native Qwen ASR runtime (Windows x64)

`sp-qwen-asr-server.exe` (`qwen-runtime-v2`) is the local Rust/wgpu sidecar for
Qwen3-ASR-1.7B recognition. Live captions need only ASR; reading assessment also
loads Qwen3-ForcedAligner-Ultra for real word alignment. It does not download models.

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
component root, install the ASR and optional scoring-only aligner separately:

- `asr-models/qwen3-asr-1.7b/`: `config.json`, `model.safetensors`, `tokenizer.json`.
- `asr-models/qwen3-forced-aligner-ultra/`: `config.json`, `model.safetensors`,
  `tokenizer.json`, `tokenizer_config.json`, `local_head/config.json`,
  `local_head/model.safetensors`, `local_head/normalizer.json`.

The model catalog pins source revisions, file lengths and SHA-256 digests.
Live readiness requires the bundled runtime and ASR checkpoint. Assessment
additionally requires the verified aligner, including the Ultra local head.
The bundled runtime has no independent ZIP download/import/update action.
Offline subtitle generation and dictation use the separate Whisper
large-v3-turbo service; live microphone/system captions use Qwen3-ASR-1.7B.
No failed route silently changes its ASR engine.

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

The player supplies `--model`, `--token`, `--log-file`, `--parent-pid`, optional
`--port` (default 8010) and `--backend` (`auto`, `gpu`, `cpu`). Optional
`--align-model` preloads the aligner after ASR readiness; normal ASR-only startup
omits it. The authenticated service binds only to `127.0.0.1`.

`POST /v1/models/aligner/ensure` accepts bounded JSON `{ "model_dir": "absolute-directory" }`.
It starts one background load and returns 202 (200 if already ready). Repeated
requests do not reload; a different directory cannot replace a loaded/loading
aligner. ASR, named live sessions and the process remain intact during promotion
or aligner failure. `/health` reports independent `model_loaded`,
`aligner_loaded`, `aligner_loading`, `aligner_error` and actual devices/directories.

Batch jobs require the aligner, remain single-flight, and reject `409 live_active`
while a live session is open. Alignment failures/invalid word spans return an
explicit error: no pseudo timing, even spacing, zero-span repair or reference
text completion. ASR readiness is not invalidated by an assessment error.

`--version-json` returns `runtime_version`, `engine`, `protocol`, and `features`
without required arguments, model loading or a server. `--version` returns the
version text. A version query is not a readiness probe.

## Verification evidence and limits

The v2 locked Release build passed 16 Rust tests. Two real media audio slices on
RTX 4070 Ti / Vulkan validated ASR-only dual named live sessions, a failed
aligner load that preserved both sessions, same-process lazy promotion,
authentication, `409 live_active`, and stopping one input without stopping the
other. The two batch samples returned 18 and 12 nonuniform actual aligned words;
all three installed weight SHA-256 digests were identical before and after.

These are direct audio injection/service checks, not a manual player or physical
microphone test, a quality guarantee, or other-GPU/CPU/DX12 coverage. Flutter
persistence, application build and installer validation are separate gates.
Validation must never launch the player or installer.

The Dart-to-native integration also started ASR-only, promoted the aligner in the
same process, recovered after an invalid batch request, and saved 18 actual
aligned words through the generation controller into an isolated in-memory
transcript database. This is not a manual player/physical-microphone test.
