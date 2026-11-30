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

Chunking targets 60 s per chunk (30 s floor, 90 s cap) and prefers cutting in
silence: longest silence runs first, then shorter runs, falling back to the
quietest energy point only when no silence exists. A chunk that hits the
decoder token limit is retried in halves recursively; a chunk whose ASR still
fails is skipped and reported in the transcript `warnings` list, and a chunk
whose alignment fails degrades to evenly distributed pseudo-word timings
instead of failing the whole task. A worker panic exits the sidecar process so
the next readiness probe respawns a clean instance (exit code 3, event
`worker_panicked` in the runtime log).

The timeline builder groups word spans into lines by terminator, pause and
length caps, then enforces `minLineDurationMs` (default 800): any line shorter
than that extends its end into the gap before the next line — capped at the
next line's start, never shortening or moving any other line, and the last
line is left untouched. This removes sub-second flash cues without inventing
boundaries.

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

## Nemotron live captions

Live captions use **Nemotron only**, independently of Qwen offline subtitle
generation. The shared settings/live entry displays one engine, its model
installation and actual load status. There is no Whisper choice, service start
or fallback in this route. Historical Whisper selections resolve to Nemotron;
existing Whisper files and old caption sessions are preserved.

Nemotron requires all four model files and a successful recognizer load before
capture starts. The downloader validates gzip responses after decoding, requests full compressed responses without Range, and rejects decoded-length mismatches.
The catalog uses verified exact byte counts, reusing complete
cached files rather than retrying from EOF against an estimated MiB threshold.
The Qwen sidecar remains dedicated to offline recognition and Ultra alignment.

## Local-first language-model settings

The selector is Local on the left and Cloud on the right, with no recommended
label or blanket quality claim. Unconfigured settings open on Local; an explicit
Save and use selection is preserved when reopening settings and on disk reload.
Entering settings does not overwrite either the configured API or its key.

Bare loopback API addresses such as `127.0.0.1:3425/v1` are canonicalized to HTTP
before applying, while the managed TranslateGemma endpoint remains exactly
`127.0.0.1:8760/v1`. The state reads the active snapshot after hydration.
Saved profiles live in the device settings database; older session-database
profiles remain readable until the user saves an authoritative device list.
Deleting the last profile does not bring legacy entries back or clear active
API keys. Current, saved-only, invalid/key-missing and loading states remain
separate. Disk-backed and real dialog-save tests cover the user operation.

## Cloud return and model-list interaction

Switching to managed local translation preserves the last cloud endpoint,
model and API protocol in the existing modality snapshot, but stores no key in
Drift. Returning to that endpoint can reuse its retained secret after restart.
A different endpoint requires a new key; rotating the key updates the retained
association. Removing LLM configuration clears both the key and association.
Old snapshots are read without migration. Serialized repository mutations
prevent concurrent modality saves from overwriting each other.

Model-list requests use the same canonical loopback URL as Save and use.
Endpoint, region or key changes invalidate both suggestions and pending results;
returning to the list or closing the dialog prevents late success/error updates.
A newer request keeps its own loading state when an older one completes.
The shared application HTTP client is not closed by dialog dismissal.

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

## Nemotron streaming verification (2026-11-29)

The final Windows Release DLLs loaded the original streaming Nemotron model.
A fixed synthesized English WAV was resampled to 16 kHz and fed in 100 ms PCM
blocks. First partial: **782 ms** after model load, with **14 text changes**;
the first two endpoint finals matched all **17 reference words (0 edits)**.
Five resets, stop flush, three saved/read-back caption lines, TXT export,
repeated close and post-close queries passed. The interrupted repeat omitted
its initial `The`; this is not a claim of perfect recognition.

Endpoint/stop delay estimates were **166 / 739 / 1,221 ms**, measured from the
last input block above an amplitude threshold, not annotated human utterance
boundaries. Wall time was **14.807 s** for **12.725 s** of fed audio; native
decode can overrun a 100 ms block. This does not establish sustained capture
performance, human-recording accuracy or translation-service availability.
No main window, microphone, system capture or visible console was started.

The full encoder cache was reused by the actual component store. All four
installed files meet their exact expected lengths. A separate fresh real
tokens download passed decoded-length and SHA-256 comparison against the
original tokens; no encoder re-download was needed. Gzip responses are decoded
before validating file bytes, never assembled as compressed Range fragments.

## Live session lifecycle and recovery

New-session, capture start/stop, source changes, deletion and recovery use one
lifecycle queue. Deleting a session immediately invalidates its pending starts
and callbacks, waits for capture release and queued saves, then removes it.
Old capture or translation callbacks cannot restore a deleted or replaced
session. A readiness failure while creating a new session releases the old
capture before displaying an error; cleanup uses actual active resources.

Disabling a source clears its meter. With no active sources, the page is idle,
not listening. The current-source status reflects active/enabled inputs while
historical session source metadata is preserved. Capture failures are displayed
separately from model readiness, with expandable details and a retry action.

The current session has stop/continue/retry controls independent of its caption
count. Starting/stopping disables conflicting controls. Continuing preserves
the existing transcript and session timeline, clears its ended-at timestamp on
successful restart and does not silently enable unselected sources. Session IDs
include microseconds so a deleted session is not reused by same-second creation.

Fake-capture regressions cover pending start/save versus deletion, stale
callbacks, readiness failure, final-source shutdown, fatal/native errors and
stop/continue UI. Cloud model-request tests use fake keys and mock HTTP; no
real microphone, capture process or user API is started by these regressions.

## Cloud selector activation

The Cloud segment activates the retained cloud configuration when one exists;
it is not merely a view switch. The Local segment activates managed local
translation. Neither segment starts an API request, and a new endpoint never
inherits an unrelated key. With no retained cloud configuration, Cloud opens
its configuration pane without pretending to have activated a provider.

Saved-but-inactive configuration is displayed separately from active and
unconfigured states. A saved entry with an unreadable key retains its endpoint
and model in the card, reports that it is not in use and shows the activation
failure; it is never shown as configured. During asynchronous refresh, the
previous selection remains visible and conflicting switches are disabled.

The regression reopens distinct disk databases with a saved cloud profile and
active managed-local configuration, then invokes the actual segment callback.
A separate diagnostic replay used copies of the local user's databases with a
placeholder readable-key backend, without reading or changing real secrets,
opening the player or calling the API. The copies reproduced the saved/local
state and verified activation of the retained endpoint through the outer UI.
