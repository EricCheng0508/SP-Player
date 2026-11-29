# Feature: ASR transcript generation

Local library audio/video can generate a time-aligned `source: ai` transcript
from the transcript empty state or subtitle picker. Following ADR-0107's
local-only migration, the historical Enjoy Worker / credits / long-form billing
flow is retired. BYOK capability contracts remain separate from local model
installation; they are not an automatic fallback for Windows local generation.

## Windows local generation: fixed Qwen pipeline

Windows local subtitle generation uses **Qwen3-ASR-0.6B +
Qwen3-ForcedAligner-Ultra**, with no Whisper fallback. The player launches the
bundled native `sp-qwen-asr-server.exe` without a visible window, verifies its
authenticated loopback health/engine identity and both model directories, and
reclaims it on shutdown. A foreign server on the expected port, old Whisper
installation or listening-but-loading service does not satisfy readiness.

The sidecar is installed next to `sp_player.exe`, **outside `components/`**.
It uses the already bundled sibling `ffmpeg.exe` for media decoding; no extra
FFmpeg distribution is introduced. Ordinary users need no Rust or Python for
Qwen; Rust is a development/CI prerequisite only. Build and packaging details:
[`native/qwen_asr_runtime/README.md`](../../native/qwen_asr_runtime/README.md).

The real pipeline recognizes audio, aligns recognized text with Ultra's local
head, and passes genuine word timestamps through the existing timeline builder.
It does not fabricate evenly spaced words from segment duration. Phase progress
is structured data, not parsed stdout. Previous generated tracks remain until a
successful replacement; failures leave the media available for retry.

## Model installation and readiness

Under the configured component root:

| Component | Directory | Required files |
|---|---|---|
| Qwen3-ASR-0.6B | `asr-models/qwen3-asr-0.6b` | `config.json`, `model.safetensors`, `tokenizer.json` |
| Qwen3-ForcedAligner-Ultra | `asr-models/qwen3-forced-aligner-ultra` | `config.json`, `model.safetensors`, `tokenizer.json`, `tokenizer_config.json`, `local_head/config.json`, `local_head/model.safetensors`, `local_head/normalizer.json` |

Both models are required: **10 files, 3,424,981,595 bytes combined**. Downloads
use pinned source revisions, exact file sizes and SHA-256 validation. An
incomplete/corrupt model or missing Ultra local head blocks generation rather
than selecting a different engine. Model weights are not included in the app
installer or portable archive; their `components/` directory is excluded.

The first-run download wizard remains independent of the retired Home
Import/Craft coach marks. Its Qwen runtime entry reflects the **bundled native
executable**, not a downloadable runtime ZIP. Qwen readiness includes the ASR
and aligner model assets. There is no Qwen runtime ZIP download/import step;
ordinary model downloads retain progress, retry and verification. Other
optional components keep their own supported archive/import actions. Existing
Whisper files are not deleted simply because local generation uses Qwen.

## Local translation installation

Settings and setup share one **Local translation · TranslateGemma 4B** row and
one install/resume action. That action installs the llama-server runtime and
then the GGUF model, skipping either component that is already installed.
Cancellation stops the current component and prevents the queued one from
starting. The runtime ZIP import remains available when the runtime is missing.

The model's validated byte length is **2,489,909,312**, not 2,490 MiB. Both its
minimum and exact expected length use that byte count. A complete cached GGUF
is reused and moved into the model directory without another HTTP download;
this avoids an invalid EOF Range retry after the progress has reached 100%.
Existing component directories and other models are kept.

## Explicit live-caption engine choice

Live captions use **Nemotron or Whisper explicitly**, via the shared settings /
live-caption selector. Selection is device-scoped. An unavailable selected
engine cannot start and is not silently replaced by the other one. This is
independent of the fixed Qwen offline subtitle-generation pipeline.

Nemotron requires the complete local model and a successful load. Whisper uses
its own compatible service/runtime and large-v3-turbo model, not the Qwen
sidecar or model directories. Switching stops capture, drains work and releases
the old recognizer first. Download/ZIP import is retained for components that
actually distribute archives, not the bundled Qwen executable.

## Failure handling and performance

Unavailable FFmpeg, missing/corrupt models, engine identity mismatch, failed
load, busy/concurrent job, timeout, cancellation, no speech and recognition /
alignment errors are explicit failures. No failure path silently substitutes
Whisper or remote ASR. Raw errors are logged; presentation uses localized
notices and permits retry. Cancellation and window/process shutdown must not
leave unmanaged helpers running.

Audio extraction retains the shared FFmpeg runner contract
([`ffmpeg_argv_runner.dart`](../../lib/data/files/ffmpeg_argv_runner.dart)).
Temporary audio is cleaned after use. Extraction and native model loading /
inference are off the UI's blocking path; progress follows actual extraction,
recognition and alignment, not an assumed fixed latency budget.

## Verification evidence

The native target was compiled in Release and **5 Rust tests passed**. Real
0.6B and Ultra model downloads (all 10 files) passed SHA-256 verification. The
native service recognized and aligned a **synthesized English WAV** on an
**RTX 4070 Ti / Vulkan**, with genuine nonuniform word timestamps; authentication,
concurrent-request rejection and no-console PE subsystem checks passed.

This evidence does **not** establish human-recording accuracy, long-video
performance, other GPUs/CPU/DX12, or the complete Flutter UI → generation →
saved transcript / installer chain. Flutter build and application end-to-end
validation remain separate gates; do not label the synthetic WAV as a recording.

## Empty-state presentation (Duet, ADR-0093)

The no-transcript state keeps its left-aligned `TRANSCRIPT` overline, Literata
38 title, ink2 copy, and AI / extract / import paper rows with 44px icon tiles.
No engine picker is added to local generation.

## Local streaming component cleanup

Desktop bootstrap starts `ComponentStore.sweepLegacyFiles()` without awaiting
it. Only after the current Nemotron-3.5 `live-asr` component meets its installation
size floors does it remove the superseded zipformer files:

- `encoder-epoch-99-avg-1.int8.onnx`
- `decoder-epoch-99-avg-1.int8.onnx`
- `joiner-epoch-99-avg-1.int8.onnx`

Shared `tokens.txt`, current files and unrelated components remain untouched.
Incomplete replacement installations retain legacy files. The sweep is
idempotent and metadata-only; IO failures are logged without failing startup.
`test/features/local_components/data/component_store_sweep_test.dart` covers
complete/incomplete installs, absent directories and shared-token preservation.

## Windows release verification (2026-11-29)

The completed native runtime has **7 passing Rust tests**. The rebuilt Flutter
Windows Release was copied to an isolated directory, retaining the player's
original development Vulkan DLL. The Qwen process uses Windows System32 DLL
lookup, so both models load on **RTX 4070 Ti / Vulkan** without changing the
main player's dependencies. Native faults and FFmpeg consoles are suppressed.

The real Dart controller → authenticated native ASR → Ultra audio alignment →
Drift transcript save/read-back chain passed with synthesized English WAV,
a 45-second repeated version, and AAC/M4A decoded by bundled FFmpeg. The short
and compressed clips each saved 17 words; the long clip saved 111 words and its
last cue ended at **43,855 ms**, verifying chunk offsets. Every saved word has
positive, nonuniform durations relative to its parent cue. An invalid native
request followed by successful recognition also verified that task errors do
not invalidate loaded models. These are synthesized test samples, not human
recordings or evidence for other GPUs/CPU backends.

No visible player window was opened. The Windows launcher can retain its old
file timestamp: Flutter feature code is in `Release/data/app.so`; distribute the
whole Release directory together with `sp-qwen-asr-server.exe` and support files.
Downloaded Qwen weights and native build caches are not source-control inputs.