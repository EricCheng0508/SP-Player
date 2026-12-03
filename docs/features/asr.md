# Feature: ASR transcript generation

Local library audio/video can generate a time-aligned `source: ai` transcript
from the transcript empty state or subtitle picker. Following ADR-0107's
local-only migration, the historical Enjoy Worker / credits / long-form billing
flow is retired. BYOK capability contracts remain separate from local model
installation; they are not an automatic fallback for Windows local generation.

## Windows local generation: Whisper large-v3-turbo

Offline subtitle generation and voice dictation use `LocalSubgenAsrCapability`,
the managed faster-whisper `large-v3-turbo` service at `127.0.0.1:8000/v1`.
A missing runtime/model produces an actionable installation/retry error, not a
Qwen fallback. Existing subtitles remain until a successful replacement.

Under the configured component root, the required offline packs are the
`asr-server` runtime (`sp-asr-server.exe`) and
`asr-models/large-v3-turbo` checkpoint. The component catalog lists their exact
files and download sources; the v2 compressed runtime is about 1.48 GB and the
model about 1.7 GB. An explicit legacy speech BYOK configuration remains separate
from these local defaults. The current settings page does not restore the
retired Azure speech selection.

### Whisper quiet-speech context

The `whisper-context-v2` runtime retains the v1 quiet-speech repair: the installed
`large-v3-turbo` checkpoint and Silero speech threshold 0.5. Its offline VAD minimum silence duration is
12000ms rather than 400ms, retaining quiet/unvoiced speech inside dialogue
context instead of filtering it out before decoding. This is not a display
delay and does not change Qwen live-caption segmentation. The HTTP client needs
no new form field; `/health.decoding` reports the actual configuration.

The original runtime dropped the S28 E02 whisper at approximately 436–440s.
The rebuilt frozen service recovered `It's here right now. In the corner.` in
three different slices, each repeated three times, and in full-episode automatic
language recognition. Silent and real background-gap negatives stayed empty;
the model checkpoint hash was unchanged. Lowering the threshold to 0.15 also
recovered the phrase but hallucinated on the background gap, so that alternative
was rejected. This is a sample-specific improvement, not a guarantee for every
whisper. Existing generated subtitles need regeneration; no imported subtitle
is used to fill recognition gaps.

Source, build commands and verification limits:
[`native/whisper_runtime`](../../native/whisper_runtime/README.md).

## Qwen components: live captions and local assessment

Qwen3-ASR **1.7B** uses `asr-models/qwen3-asr-1.7b` and the bundled
`sp-qwen-asr-server.exe`; ordinary users do not install Rust or Python.
Live captions require ASR only. Local reading assessment additionally uses
`asr-models/qwen3-forced-aligner-ultra` and its local head to obtain word timing.
The ASR and aligner model sizes are about 3.90 GB and 1.85 GB respectively.
Qwen's runtime is bundled, not a downloadable runtime ZIP.

ASR-only startup publishes readiness before any aligner loading. Assessment
requests authenticated same-process lazy promotion; it never restarts ASR or
stops a live input to load the aligner. Aligner failures have independent health
errors and preserve ASR/live readiness. Assessment uses only actual, positive
aligned word spans; alignment failure is explicit, not pseudo/evenly spaced
timing or a zero-span repair.

Local assessment compares recognized words to the reference and aggregates
text agreement, omissions, insertions and pauses. Its stored Azure-shaped
result is a compatibility format, not a cloud call or validated phoneme-level
pronunciation measurement. Qwen is no longer the default offline subtitle
engine. Existing Qwen/Whisper assets and historical results are preserved.
The dated verification records below describe their original versions and do
not establish quality/latency for the current model or a replacement model.

## Component management

Both AI settings and component settings show three purpose summaries and two
speech groups with five independent rows: Whisper runtime/weights and Qwen
bundled runtime/shared ASR/scoring-only aligner. ASR and aligner install, verify
and delete independently; the bundled runtime has no separate download/delete
action. Setup checks installed ASR components without loading models or requiring
the optional aligner for live captions.

Runtime versions are read from each executable's standalone `--version-json`.
An unsupported legacy executable stays unknown; installed does not mean current.
The Whisper row distinguishes an application-known release from the last manual
online metadata check. No online check or model warmup happens just by opening
component settings. Updates/imports verify and stage the versioned runtime before
replacement, retain the old component on failure and the download cache when
busy, and do not require deletion first. Model weights, subtitles, recordings,
history and API settings are preserved. Deletion is an explicitly confirmed
per-component action in the more menu.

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

## Qwen live captions

Live captions use the **Qwen3-ASR 1.7B** checkpoint and the bundled
`sp-qwen-asr-server.exe`, also used by local reading assessment. Offline
subtitle generation uses a separate Whisper service. There is no second
streaming model, no Whisper choice and no fallback in this route. Historical
Nemotron/Whisper selections resolve to Qwen; old caption sessions are preserved.

The microphone and system-audio streams keep independent recognition state and
share the loaded model. Batch transcription is rejected with `409 live_active`
while a live session is open. See [Live captions](live-captions.md) for session
routing, transcript finalization, and translation.

The engine needs the bundled runtime plus the 1.7B checkpoint; the ForcedAligner
is not required for live captions. A missing or incomplete pack keeps the start
button disabled and the panel shows the Qwen dependency status.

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
a different local engine or remote ASR. Raw errors are logged; presentation uses localized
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

## Retired component cleanup

Desktop bootstrap starts `ComponentStore.sweepLegacyFiles()` without awaiting
it. Only after the 1.7B checkpoint passes its exact byte-size check does it
remove the packs the app no longer ships:

- `components/live-asr` (Nemotron-3.5 streaming transducer)
- `components/asr-models/qwen3-asr-0.6b` (previous checkpoint)

Unrelated components (translation, enhancement packs) and the 1.7B checkpoint
remain untouched. An incomplete 1.7B install keeps the retired packs, so a
half-finished upgrade never deletes the only working weights. The sweep is
idempotent; per-directory IO failures are logged and the sweep continues.
`test/features/local_components/data/component_store_sweep_test.dart` covers
complete/incomplete installs and absent directories.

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

## Qwen live streaming verification (2026-11-29)

The Release native sidecar (1.7B checkpoint, RTX 4070 Ti / Vulkan) opened a
streaming session and consumed a synthesized English clip as 100 ms s16le
pushes. The first partial appeared **4.5 s** after audio started (two 2 s
decode rounds plus decode), the final `POST /v1/live/stop` returned
`The quick brown fox jumps over the lazy dog. This is a test of local speech
recognition.` — the exact reference sentence — with 8 state revisions and no
error. Batch transcription is rejected while the session is open, and vice
versa.

Client-side behaviour is covered by `qwen_live_asr_test.dart` against a
scripted HTTP sidecar (PCM push, polling, sentence commit, tail flush on
`finish`, graceful null on an unavailable session) and by
`live_line_splitter_test.dart` (punctuation, pause, length cap, no duplication,
re-anchor recovery). These are synthesized samples, not a microphone or
human-recording measurement; sustained capture performance and other GPUs are
not claimed.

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

## Caption typography

The video caption overlay and the transcript rail are two different reading
surfaces, and they intentionally use different type:

- **Video captions:** `Microsoft YaHei UI`, weight 700, letter spacing 0.5,
  original line 30 px and translation 23 px, with the classic eight-direction
  black offset outline at 2.2 px. Captions do **not** follow the Book/Clean
  transcript preference; a serif body face is unreadable over video and was
  reverted after a field report.
- **Transcript rail:** Book (default) uses Literata for Latin text and a sans
  CJK fallback (Noto Sans, then the installed Microsoft YaHei UI) for Chinese.
  Clean uses the sans family for both. The preference only affects transcript
  surfaces, never the video overlay.

`transcript.cleanTypeface` defaults to Book when missing. One earlier release
flipped every install onto Clean through a one-shot migration
(`transcript.typeface_clean_reset_v1`); that marker now restores Book once
instead, so the persisted preference matches the documented default. Later
explicit Book/Clean choices are still honoured.

The shipped local Whisper large-v3-turbo service returns timed segments without word timestamps. The subtitle builder keeps gaps and sentence boundaries between those segments, and splits long cues at punctuation or word boundaries. Timing inside a split segment is estimated within the original time span; punctuation and speaker labels are not fabricated. Existing tracks are unchanged until regenerated.

### Sentence fragments

For local Whisper segments without word timings, a short dangling sentence
opening after a real terminator may join a lowercase continuation. Abbreviations
such as `Dr.` do not count as sentence endings. The merge must fit the cue budget
and stay within the pause threshold. A short lowercase ending with terminal
punctuation can also complete an unfinished cue across a nearby segment boundary,
with a small budget allowance so the last word is not stranded by a hard limit.
Long pauses retain the recognizer's boundaries. Other engines are unchanged.

### Translate after recognition

The spoken-language dialog can request full-video translation after subtitle
generation. The option is off by default and independent of language detection.
It starts the existing translation job only after the generated track is saved
and selected as primary. Failed or cancelled recognition does not start translation.

It translates with `force: true`, because re-recognition usually reproduces the
same cue timings and text: the previous translation cache still matches the new
track, so a plain resume would translate nothing. Only the auto-translate AI
track is rewritten; the freshly generated primary track, imported subtitles and
manual translation tracks are untouched. A missing or unconfigured LLM pauses
the run before any cached text is cleared, and the translation banner shows the
same progress as the manual「翻译全片」action.
