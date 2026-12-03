# Local Whisper runtime

Reproducible source for the managed `sp-asr-server.exe` component. The
OpenAI-compatible HTTP contract remains `/health`, `/v1/models` and
`/v1/audio/transcriptions`. SP Player's existing local subtitle and dictation
requests use the selected defaults without additional form fields. This runtime
is independent of Qwen live captions and reading assessment.

## Quiet speech and VAD context

`whisper-context-v2` retains the verified v1 profile: `large-v3-turbo`, CUDA float16 / CPU
int8, beam size 5, word alignment and `condition_on_previous_text=False`.
It keeps Silero's speech threshold **0.5**, but changes
`min_silence_duration_ms` from **400 to 12000**. Short pauses and unvoiced
speech between confident speech events are retained as decoding context rather
than removed before Whisper sees them. This is offline VAD segmentation, not a
12-second subtitle display delay or a live-caption setting. It does not lower
the speech threshold, apply gain, separate vocals, inject a reference prompt,
or repair text using imported subtitles.

A 0.15 threshold recovered the diagnostic whisper but produced an isolated
background-audio hallucination, so it was not selected. The 12000ms context
configuration recovered the same sentence while keeping that negative sample
empty. This does not guarantee recognition of every whisper, especially audio
with no confidently detected speech at all. Longer retained background context
can increase inference work; it is not a universal hallucination solution.
Existing generated tracks must be regenerated to reflect the change.

`GET /health` reports `runtime_version`, readiness, engine, model, device and the
actual decoding profile. CLI controls provide a verifiable baseline:

```powershell
.\sp-asr-server.exe --port 18009 --model C:\models\large-v3-turbo
.\sp-asr-server.exe --port 18009 --model C:\models\large-v3-turbo --min-silence-duration-ms 400
```

Do not send invented VAD form fields: only the CLI controls configure VAD.
`model` and `temperature` form fields retain legacy OpenAI compatibility; model
selection is at startup and the decoder's existing temperature fallback is
unchanged. Actual subtitle results keep `{id,start,end,text}` segments without
adding a new word-array contract or changing the existing refinement algorithm.

## Runtime versions and safe updates

`--version-json` reports `runtime_version`, `engine`, `protocol` and `features`
without starting a server or loading a model. `--version` returns version text.
Unsupported older executables have an unknown version; file presence and model
readiness are never treated as version evidence.

Component settings distinguish the actual installed version, the release known
to the application, and the most recent explicit online check. Checking versions
does not warm Whisper or Qwen models. The Qwen runtime follows application
updates; this Whisper runtime has its own versioned attachment.

Download/import uses exact archive size and SHA-256, a separate extraction stage,
bounded/safe paths and unpacked size, the executable SHA-256 and its standalone
version. Only after validation is the old runtime backed up and the stage moved
into place. Failure rolls back; a busy component is not killed/replaced, and the
validated download is retained for retry. Import is allowed while installed,
without deleting the old component first. Model weights and user data are not
part of the archive or update operation.

## Build and test (Windows)

Use Python 3.13 x64. `requirements.txt` records the versions actually installed
in the verified build environment; it is not a promise about unpinned
transitive dependency resolution. No model weights are included in the runtime.

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe -B -m unittest discover -s tests -v
.\.venv\Scripts\python.exe -B -m PyInstaller sp-asr-server.spec --noconfirm --distpath C:\scratch\whisper-dist --workpath C:\scratch\whisper-build
```

The onedir result is `whisper-dist\sp-asr-server\`, including `_internal` and
CUDA libraries. Keep that directory intact. The runtime ZIP must contain
`sp-asr-server/sp-asr-server.exe` and its sibling `_internal` tree. Do not include
models, recordings, database files, logs, credentials or test audio. Package the
frozen directory with `package_runtime.py --source <onedir> --output <artifacts>`;
it writes a versioned ZIP, bounded release manifest and a per-file content report,
then verifies archive CRC/length/SHA-256. Keep the previous public runtime ZIP:
older clients depend on its original filename and size floor. Release installation
uses staged replacement rather than mirror deletion. Launch validation helpers
invisibly on an independent port and stop only helpers owned by the test.

## Verification

- 18 automated tests cover standalone versions without model/server startup,
  actual model kwargs, CLI bounds/defaults, truthful
  health, empty results, wordless/word-aligned compatibility, text responses,
  decode/inference failures and FFmpeg cleanup/no-window launch.
- Real S28 E02 audio was extracted afresh as unchanged mono 16k PCM. Three
  slices (432–452s, 435–442s, 425–455s) were each run three times. All recovered
  `It's here right now. In the corner.` (punctuation varies with context).
- Explicit English and automatic language tests recovered the phrase in both
  short clips and the complete episode. The complete episode's raw timing was
  approximately 436.20–437.82s / 438.60–439.82s.
- Digital silence, low-level noise and the 440.2–444.4s real background gap
  returned no speech under the selected configuration. Two ordinary-dialogue
  clips were compared to the original configuration; no missing dialogue was
  observed in those clips. No blanket WER claim is made.
- The actual frozen EXE passed 17 HTTP requests: three original-parameter
  baselines, nine fixed-parameter whisper repetitions, two negative samples,
  two ordinary-dialogue clips and a complete automatic-language episode.
  Baselines still missed the diagnostic phrase; all nine fixed repetitions and
  the complete episode recovered it. The checkpoint hash was unchanged.

These are real-audio model/service tests, not an interactive player or physical
microphone test. Private media and raw diagnostic outputs are kept outside the
repository. Other languages, CPU-only performance and all possible whispers
have not been independently measured in this verification.

## Current v2 artifact verification

The versioned ZIP is 1,478,803,618 bytes; its unpacked program files total
2,427,930,350 bytes. The v2 frozen service repeated the 17 real-audio HTTP
checks above, including all nine whisper repetitions, negatives and automatic
full-episode recognition, with the checkpoint SHA-256 unchanged.

A Dart `ComponentStore` test imported this real ZIP into an isolated copy of
the actual installed v1 runtime. A simulated busy state preserved the old EXE;
retry completed from the validated cache with HTTP disabled. All 1046 installed
runtime files matched the packaged content report by length and SHA-256. The
old runtime backup and fixture user note/sibling data were preserved. The update
test only queried standalone versions; it did not start a model or server.
