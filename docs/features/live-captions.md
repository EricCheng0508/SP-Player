# Feature: Live captions

Live captions recognize microphone and system (loopback) audio while it is
being captured and commit readable caption lines as the speaker talks. The only
engine the app ships is the native Qwen3-ASR streaming sidecar
(`sp-qwen-asr-server.exe`); a persisted legacy engine name (Nemotron/Whisper)
resolves to it instead of failing.

## Sources and sessions

`LiveCaptionSource` is `system` (loopback) or `mic`. Each enabled source starts
its own `sp_audio_capture.exe` process (`--source system|mic`), which writes
16 kHz mono s16le PCM on stdout.

Each source also owns its **own** recognizer stream. The stream's name on the
sidecar is the source name (`system`, `mic`), sent as the `X-SP-Live-Session`
header on every `/v1/live/*` request and as `{"session": ...}` in the
`/v1/live/start` body.

This is the important invariant: **one recognizer stream per capture source.**
The earlier design opened a single shared `/v1/live` stream for every source and
stamped its callbacks with `_active.first.source`, because a shared stream
carries no source identity. Consequences of that design, all fixed here:

* a second `/live/start` answered `409`, and the client's 409 recovery stopped
  the session the first source was already using;
* two pollers read the same monotonic `stable`/`partial` text, so each line
  repeated the whole paragraph;
* a mic utterance was attributed to the system source (or vice versa).

## Sidecar contract

The sidecar keeps a registry of named live sessions (`LiveRegistry`), each with
its own `LiveSessionState`:

```text
POST /v1/live/start   {"session":"mic","language":"zh"}  -> {"session","active","waiting",...}
POST /v1/live/audio   raw s16le PCM + X-SP-Live-Session   -> 202 {"queued":bool,"waiting":bool}
GET  /v1/live/state   X-SP-Live-Session                   -> {active,waiting,revision,generation,
                                                              stable,partial,error,dropped_bytes,
                                                              max_concurrent}
POST /v1/live/stop    X-SP-Live-Session                   -> {text,error}
```

* `stable` is committed text, monotonic while one text generation lives.
* `partial` is the unfixed tail the next ~2 s decode round may rewrite.
* `revision` increments on every text change; a poll carrying a lower value is
  stale and must be dropped.
* `generation` increments when the engine **re-anchors its own text**
  (degenerate-output recovery restarts from a carried tail). This is what lets
  the client tell "the engine repeated itself" from "the speaker repeated
  themselves".
* `waiting` means the session is admitted but another session holds the engine.
* `dropped_bytes` counts audio refused while waiting.

Starting a session with an id that already exists replaces it, so a client that
reconnects after a crash never shares text state with the session it replaces.
Batch `/v1/audio/transcriptions` is still rejected with `409 live_active` while
any live session is decoding, because both paths need the same inference lock.

### Concurrency: two input streams, one shared model

The sidecar accepts two live sessions. Each maintains its own audio windows,
tokens and caption state. The shared decoder locks only during an inference
call; the streams do not reuse each other's KV cache. Either source can stop
without stopping the other or unloading the model.

The API reports `max_concurrent: 2`. The client retains handling for `waiting`
and `dropped_bytes` when talking to a sidecar that reports them.

## Line commit policy

`LiveLineSplitter` (`lib/features/live_captions/domain/live_line_splitter.dart`)
decides when a caption line is finished. Two rules matter:

1. **Only `stable` text is committed.** The unfixed `partial` is displayed but
   never turned into a line: the next round may rewrite it, and committing it
   would emit the rewritten prefix again.
2. **`stable` is tracked as a prefix.** A line is
   `stable.substring(committed.length)`, so a paragraph that grows across polls
   is emitted exactly once.

A line ends at the **last complete punctuation** inside the stable text. When a
decode round runs out of tokens mid-clause the earlier punctuation wins:
`stable = "Hi everyone! Did you guys do"` plus `partial = " your homework"`
commits `Hi everyone!` and keeps `Did you guys do your homework` as the draft the
next round continues from. Punctuation, closing marks and whitespace stay with
the line they belong to — a comma or full stop the engine only produces *after*
a line was cut is dropped at the seam instead of starting the next line — and
nothing is trimmed out of the middle, so the draft is always the remainder of the
same string. A sentence ending in a closing mark (`He said "hello."`) counts as
complete.

The two fallbacks that close a line without punctuation are **bounded** so they
cannot split a clause the speaker is still in:

* the `kLiveMaxLineChars` cap only cuts at a word or punctuation boundary within
  `kLiveCapSlackChars` (40) characters, and never inside a surrogate pair;
* a `kLiveLineSilence` pause (after at least `kLiveMinSpeech` of speech) only
  closes a clause the engine has finished decoding. A non-empty `partial` is the
  rest of the same clause, so a pause keeps it as a draft instead of committing
  `Hi everyone! Did you guys do` and starting the next line with `your homework`.

When the engine re-anchors, the new `stable` no longer extends the committed
prefix. The splitter then trims only the **overlap** — the longest suffix of the
committed text that is also a prefix of the new text, capped at
`kLiveCarryOverlapChars` — instead of dropping the whole committed prefix. That
is why a genuine repeat spoken after a recovery survives: the repeat is an
extension of the stable text, not an overlap.

A `revision` below the last seen one is ignored, so a slow poll cannot move the
text backwards.

`_appendLine` in the controller deliberately does **not** dedupe on text alone:

* same-source repeats are always kept — the speaker said it twice;
* a cross-source twin is suppressed only when it is a different source and lands
  within `kLiveEchoWindowSeconds` (2 s), which is the mic re-capturing what the
  loopback already produced.

## Files

* `lib/features/live_captions/data/live_streaming_asr.dart` — stream contract,
  capabilities, factory signature (`sessionId`).
* `lib/features/live_captions/data/qwen_live_asr.dart` — the sidecar client:
  named session, PCM push queue, poller, waiting/drop handling.
* `lib/features/live_captions/domain/live_line_splitter.dart` — commit policy.
* `lib/features/live_captions/application/live_captions_controller.dart` —
  one stream per source, per-source partials, line append and translation.
* `native/qwen_asr_runtime/src/main.rs` — `LiveRegistry`, `LiveSessionState`,
  and `/v1/live/*`.

## Installed versus bundled sidecar

The runtime is a **bundled** component: `ComponentKind.qwenAsrRuntime` has
`bundledEntry: 'sp-qwen-asr-server.exe'`, so `ComponentStore.installDir`
returns `bundledRoot` (the directory of `sp_player.exe`) and there is no
download/install step. `QwenAsrService._ensure` launches that executable.

Consequence: after changing the Rust sources the running app keeps using the
**old** binary until it is rebuilt and copied. Verify which one is live with:

```powershell
Get-Process sp-qwen-asr-server | Select-Object Id,Path
Get-Item build\windows\x64\runner\Release\sp-qwen-asr-server.exe |
  Select-Object Length,LastWriteTime
Get-Item native\qwen_asr_runtime\target\release\sp-qwen-asr-server.exe |
  Select-Object Length,LastWriteTime
```

If the two files differ in size or timestamp, the running sidecar is stale.

### Update procedure

1. Build the sidecar (locked, release):

   ```powershell
   $env:SP_QWEN_CARGO = "$env:USERPROFILE\.cargo\bin\cargo.exe"
   cargo build --locked --release `
     --manifest-path native/qwen_asr_runtime/Cargo.toml `
     --target-dir native/qwen_asr_runtime/target
   ```

   A Flutter Windows build does this automatically through
   `native/qwen_asr_runtime/windows.cmake` (and reuses the prebuilt binary when
   no working cargo is found).

2. Copy the new binary next to the player, replacing the running one **after**
   the app exits:

   ```powershell
   Copy-Item native\qwen_asr_runtime\target\release\sp-qwen-asr-server.exe `
     build\windows\x64\runner\Release\ -Force
   ```

   For a packaged install, replace it in the installed bundle directory instead.
   The sidecar also exits by itself when `--parent-pid` disappears, so stopping
   the player is enough; no manual kill is required.

3. Restart the player. The sidecar is launched lazily on the first live session
   (or on the readiness prewarm) and its identity is checked through `/health`
   (`engine`, `protocol`, `model_dir`, `aligner_dir`).

### Sidecar protocol note

This change adds `X-SP-Live-Session`, `session`/`waiting`/`generation`/
`dropped_bytes` in the live responses and per-session isolation. `/health` still
reports `protocol: 1`, which `qwenAsrHealthIsReady` requires; a client and a
sidecar from different revisions are still mutually acceptable for batch
transcription, but an old sidecar ignores the session header and behaves as the
single-session server, which is exactly the bug this document describes. Always
update the sidecar together with the app.

## Tests

* `test/features/live_captions/live_line_splitter_test.dart` — commit policy:
  stable-only commits, growing paragraphs emitted once, re-anchor overlap
  trimming, genuine repeats kept, stale revisions ignored, and the regression
  fixtures for the premature-split bug: a pause never cuts a clause the engine
  is still decoding, an unfinished clause stays a draft, a line never starts
  with punctuation from the previous one, the last complete punctuation ends the
  line, a closing-quote sentence is complete, and both fallbacks stay bounded
  (word boundary and surrogate pairs at the cap).
* `test/features/live_captions/qwen_live_asr_test.dart` — scripted sidecar:
  session id on every request, two sources never sharing text state, re-anchor,
  revised partials, stale polls, waiting/drop behaviour.
* `test/features/live_captions/live_captions_lifecycle_test.dart` — one stream
  per source, per-source attribution of lines and partials, repeat retention,
  release of only the stopped source's stream.
* `native/qwen_asr_runtime/src/main.rs` (`cargo test`) — registry helpers,
  session isolation, `live_any_active`, start-body parsing.

## Known limits

* The two streams share GPU inference capacity. Dual-source latency can be
  higher than single-source latency on slower devices.
* `sp_audio_capture.exe` is unchanged; it still writes raw PCM with no
  per-chunk timing, so line offsets come from wall-clock time at commit.
* Recovery quality is the engine's; the client only avoids re-emitting text the
  engine already committed.
