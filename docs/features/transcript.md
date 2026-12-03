# Feature: Transcript

## MVP behavior

- Primary transcript = `echo_sessions.transcript_id` for the latest session on `(targetType, targetId)` (same id as library media row).
- **Track list stream** ([`TranscriptRepository.watchTracks`](../../lib/features/transcript/data/transcript_repository.dart)) exposes `List<TranscriptTrack>` per media id and is consumed through `allTranscriptsForMediaProvider`. Each `TranscriptTrack` defines **value equality** across its 7 fields (`id`, `targetType`, `targetId`, `language`, `source`, `label`, `trackIndex`), and the stream applies [`StreamDistinctExt.distinctBy`](../conventions.md#stream-dedupe-long-live-streams) with an element-wise list comparator so identical Drift re-emissions (e.g. an `echo_sessions` bump that doesn't change the resolved track list) never reach Riverpod listeners. Always-mounted consumers like `TransportCcButton` (the transport-bar CC indicator) only rebuild on real track changes — see `test/features/transcript/transcript_tracks_dedupe_test.dart` (9 pinning tests for skip-on-no-op and re-emit-on-real-change).
- Import `.srt` / `.vtt` via `SubtitleParserFacade` storing JSON in `transcripts.timeline_json`. Imports use `source: user` and a user-chosen BCP-47 **language** (one row per `(target, source, language)` via deterministic id).
- **Nested word/phone spans** ([ADR-0070](../decisions/0070-nested-transcript-timeline.md), [ADR-0073](../decisions/0073-craft-timeline-enrichment.md), [ADR-0074](../decisions/0074-karaoke-word-highlight.md), [ADR-0075](../decisions/0075-word-level-practice.md), [ADR-0076](../decisions/0076-stacked-ipa-player-controls.md), [ADR-0078](../decisions/0078-on-demand-transcript-enrichment.md)): a cue MAY include optional `timeline` (word spans) and each word MAY include `phones` (IPA + optional seconds), matching enjoy web `TranscriptLine` / `TranscriptWord`. Import, YouTube captions, and ASR still write line-only `{text, start, duration}` until the learner taps **Generate** in the CC sheet. **Craft save always attempts** on-device enrichment and persists nested JSON when alignment succeeds; failure keeps today’s synthesis line timings (or a blank transcript) without blocking save. **Highlight current word** (`transcript.karaokeHighlight`, default off) and **Show pronunciation (IPA)** (`transcript.ipaOverlay`, default off) are toggled from the **CC subtitle sheet** (display section), not Settings. Switches are **gated**: karaoke only when the primary track has timed words on **owned** media (a trusted local file, or a stored HTTP(S) `mediaUrl`; not YouTube); IPA only when phone labels exist. Preference values are not wiped when a track cannot paint. When the primary track has lines but enrichment is incomplete (no nested words, or owned media missing timed words/phones), the same card shows an enrich tile (owned: timed words + IPA from this item’s audio, including stored HTTP(S) URLs via FFmpeg; YouTube: IPA labels only, no video download). When IPA is on and phones exist, each word is a stacked column (orthography + familiar-form IPA under Noto Sans in the echo orange accent); tap IPA to seek-and-play that word **only if** the word has a usable media window. Karaoke with IPA on uses a bottom border on the active word; overlay off keeps in-place highlight. Lookup text stays orthography. Line identity, echo membership, auto-translate, and blur stay line-level. IPA MUST NOT auto-reveal a blurred cue or leak through blur. There is no first-play / backfill alignment.
- Tap line → seek + optional echo region update (via `PlayerInteractions`) **except** on the **active** cue and cues inside the **echo window**, where the row is **selectable** for dictionary lookup (no tap-to-seek on those rows). See [dictionary-lookup](dictionary-lookup.md).
- **Track / import entry**: Use the player **CC** control (opens subtitle sheet). While the on-open fetch runs and no tracks exist yet, the CC icon shows a **spinner**; when tracks exist, a **badge** appears. The transcript panel shows **Fetching subtitles…** during load, **friendly error + Retry** on failure, and the confirmed empty state only after resolution completes. Manual **Extract** / **Add subtitle** / **Refresh** actions show inline spinners (picker and empty state).
- Subtitle track picker: **narrow** viewports use a draggable **Enjoy** bottom sheet; at **≥ `breakpointRail` (900px)** the same UI opens as a **centered dialog** (max width 560) for mouse-first layouts. The sheet body no longer nests an extra **SafeArea** (the modal already applies safe-area padding). **Loading** differs by presentation: the narrow sheet uses the shared scrollable `SkeletonTranscript`, while the wide dialog uses a bounded column of four `Skeleton.*` rows so it remains valid inside the dialog's `SingleChildScrollView`. **Error** / **empty** states: errors show **friendly** title + hint strings plus **Retry** (raw exception text is not surfaced in the primary message). Each track row is a **compact single-line tile**: leading radio, title, compact provider + language `MetaChip` pills on the same baseline, and a trailing delete `IconButton`; unselected rows are borderless with a 1px bottom divider, selected rows show a tinted card so many captions fit the picker viewport. Each track shows **provider** (`official` / `auto` / `ai` / `user`) and language. **Deleting** any transcript clears `echo_sessions` primary/secondary references when that track was selected, reassigns primary using **source priority** (`official` → `auto` → `ai` → `user`, then `createdAt`), and clears secondary if it would duplicate the new primary.
- **Dictionary / translation lookup** ([ADR-0019](../decisions/0019-transcript-dictionary-lookup.md)): opened from transcript text selection. **Narrow**: `showEnjoySheet` + `DictionaryLookupSheet` (draggable). **Wide (≥ rail breakpoint)**: `showEnjoyDialog` with the same content in a bounded **dialog** (no double safe-area wrapper on the sheet body).
- **Import subtitle language** dialog: the language field uses a visible **label** (`subtitlesImportLanguageFieldLabel`) in addition to the hint copy.
- **Generate / re-generate transcript (ASR)**: local files with no transcript
  expose **AI transcript** in the empty state; remote media (including YouTube)
  show a tailored hint explaining that ASR is unavailable for remote sources, with
  UI actions scoped to what is available for that source type. The subtitle picker
  always exposes AI transcript or Re-generate depending on whether an `ai` track
  exists. See `TranscriptEmptyState` (`transcript_empty_state.dart`) for the
  local vs remote branching (`noTranscriptHint` / `noTranscriptHintRemote`).
  Generated lines are stored as a first-class `source: ai` track and made
  primary. Re-generation uses the same deterministic row id, preserving the
  active echo-session reference while replacing the timeline in place. Remote
  and YouTube sources are rejected before ASR starts. See [ASR generation](asr.md).
- **Accessibility**: `TranscriptScrollableList` exposes a **list** semantics label. Each `TranscriptLineTile` exposes a **combined** semantics label (timestamp + snippet, with optional state prefix for current line / echo region). When `AppLocalizations` is absent (e.g. bare widget tests), semantics fall back to non-localized cue text only.
- **On-open fetch**: In the **background when you open** a library item, the app runs **`resolveOnOpen`**: auto-select primary when tracks exist, import adjacent **sidecar** `.srt`/`.vtt` for local files, and for YouTube rows run the direct InnerTube caption fetch (see below). Fetch lifecycle is observable in the UI (**CC spinner**, transcript panel **Fetching subtitles…**, picker banner). Outcomes persist in `transcript_fetch_states` (`lastStatus`, `lastError`). The fetch runs once per target until **Refresh transcripts** in the picker. The same scheduling runs alongside opening the media engine (not gated on the play button).
- **Deleting a local subtitle track** removes it from the library, not from disk. Deleting a file-based track also prevents the same track from being auto-imported on reopen. Explicitly importing it again restores it.
- **YouTube (direct InnerTube)**: For rows that resolve to YouTube playback (`provider` / URL / `vid` inference), the app fetches captions **client-direct** from YouTube — `POST youtubei.googleapis.com/youtubei/v1/player` for `captionTracks`, then `GET timedtext?fmt=json3` per track ([`transcript_repository_youtube_fetch.dart`](../../lib/features/transcript/data/transcript_repository_youtube_fetch.dart)). No worker is involved — the Enjoy worker cache / upload / client-profile routes were removed with the account spine ([ADR-0107](../decisions/0107-local-only-no-account-spine.md)). Caption language follows **`videos.language`** (the primary subtag seeds the `preferredLang` hint). When language is missing or `und` the fetch **still runs** — InnerTube discovers every available language; the unknown tag only narrows the hint. Correcting content language clears fetch state so **Refresh** can run with the new locale. Tracks are stored locally with `targetId` = library media id, labeled `"YouTube captions (<language>)"`.
- **Embedded subtitles (video)**: No automatic demux. The picker and the transcript **empty state** offer **Extract** (video only); streams are saved as `source: user` (same uniqueness as imports). If `media_kit` has not listed subtitle tracks yet, the app falls back to **`ffmpeg -i`** stderr to find `Subtitle:` streams and demuxes with `-map 0:s:N` (same as before when tracks were known). **Windows / Linux**: Demux uses a CLI `ffmpeg` — next to the app (`ffmpeg.exe` on Windows installed from `windows/ffmpeg/ffmpeg.exe` when present at build time; `ffmpeg` next to the Linux executable or under its `lib/` for AppImage/desktop bundles) or **`ffmpeg` on PATH**. If neither is available, extraction no-ops; users can still import `.srt` / `.vtt`. FFmpegKit is Android / iOS / macOS only — the vendored plugin ships no Windows/Linux implementation, so those platforms must never route through it. Details: [`windows/ffmpeg/README.md`](../../windows/ffmpeg/README.md).
- **On-video subtitles**: Native mpv subtitle rendering stays disabled to avoid duplicate cues. The optional Flutter caption overlay has its own off/original/translation/both preference, independent of the panel toggle, and keeps the subtitle sans family with 30/23 original/translation sizes. A real black stroke plus white fill replaces identical overdraw copies, and a cue change replaces one content subtree immediately so outgoing and incoming subtitles never overlap. Dictate/blur hides the overlay so answers do not leak.
- **Markup**: SSA/HTML-like cues (`<font color="…">`, `<b>`, `<i>`, `<br>`, etc.) are parsed in the transcript panel via `parseSubtitleMarkup` (`lib/data/subtitle/subtitle_markup_parser.dart`); colors and styles render as rich text instead of raw tags. A cue with no `<` and no `&` carries neither markup nor entities, so it comes back as one unstyled segment without touching the 256-entry parse cache — plain cues therefore no longer evict marked-up cues from it. The transcript tile derives the plain cue text once per build and reuses it for the karaoke range, the semantics snippet, and the blurred shape words.
- **Line UI**: Each cue has a compact **meta row** (timestamp first; **recording count** badge with mic icon when shadow-reading takes overlap that cue by time range), then body text after a **2px** gap. Horizontal line padding is **16** from `EnjoyThemeTokens.transcriptLinePadding` (do **not** pass `EdgeInsets.horizontal` into `EdgeInsets.symmetric` — that getter sums left+right). Vertical padding comes from [`transcriptDensityOf`](../../lib/core/transcript/transcript_density.dart) `lineVerticalPadding`. Row backgrounds are **transparent** by default; **hover**, **active playback**, **echo-range**, and **active inside echo** use distinct tints (playback within the echo region blends echo orange with primary vs plain active vs echo-only lines).
- **Active-line rail**: the **active** playback line carries a **3px left rail** (rounded ends) colored **primary** for a plain active cue and **echo orange** for a cue inside the echo region — also when both apply. Cues outside the active/echo set have no rail.
- **Secondary (translation) track hierarchy**: when a translation track is rendered alongside the primary line, it sits below the primary with a **2px left border** tinted `onSurfaceVariant @ 22%` to keep reads ordered without italic. Rendered through `Noto Sans SC` with the same CJK fallback chain as the primary track — see [app-ui § Typography](app-ui.md#typography).
- **Translation (manual full-video batch, [ADR-0106](../decisions/0106-multi-engine-asr.md) §5)**: the translation picker still offers **Auto translate** after **None** (AI `source: ai` tracks are hidden from the generic list to avoid duplicate rows) — selecting it ensures a durable AI secondary track keyed by the native language. The follow-playback per-line scheduler is gone: translation now runs on demand via the **Translate full video** action (transcript ⋯ menu / post-generation prompt) — `FullTranslateCtrl` merges the untranslated lines into batches (one LLM request per ~20 lines, several in flight), writes each finished batch straight into the AI track, and drives a **progress banner** (`FullTranslateProgressBanner`: translated/total, per-batch info, paused reasons). Progress is **derived, never stored separately** — empty line text = untranslated — so a crash loses at most the in-flight batch, and reopening a half-done media offers resume (cached lines are kept) vs. re-translate (ignore cache). A missing/unconfigured LLM pauses with `noLlm`; failed batches surface as `partialFailure` and can be resumed. Display semantics carry over: the secondary renders under the primary keyed by the **primary line index** (not time matching), each cue stores a `sourceKey` fingerprint of normalized primary text + language pair so edited primary text soft-invalidates that line, in-flight lines show a compact "Translating…" placeholder, and the track coexists with YouTube bilingual secondary tracks and imported captions (those still use time-based matching). Track identity / persistence / overlay decisions live in [ADR-0038](../decisions/0038-viewport-per-line-auto-translate.md), [ADR-0037](../decisions/0037-transcript-auto-translate.md), [ADR-0039](../decisions/0039-auto-translate-primary-text-keyed-overlay.md).
- **Recording counts** read from local Drift (`recordings` table, today/week/month aggregates) and update live when new takes are saved in echo mode.
- **Auto-follow**: Normal playback leaves the current cue still while its measured bounds stay inside the viewport 30%–70% comfort band; tall rows use their center. Outside that band it aligns near 0.42, and an unbuilt distant target bootstraps then settles without a second animated slide. Manual scrolling suspends follow until **Back to current line**, an explicit successful player seek, or a mode change. Pause/resume alone never repositions the list; explicit seeks and fresh/fullscreen remounts may locate the current cue while paused. Echo mode keeps its merged-region target and top alignment for explicit mode/region changes. Reduced motion uses a zero scroll duration.
- **Echo region** (echo mode on): **Expand / shrink** controls sit **between** the transcript list and the shadow panel as separate rows (not inside the cue card). **Cue lines** use one merged rounded **transcript card**; **shadow reading** is a **compact stack** below with an **idle toolbar** (optional **share** slot on the left, pitch **icon** toggle, **centered** 44pt record FAB inside a 56pt hit/ring target, play + **more** menu **grouped at center**; **delete** is in the menu as a **list-style row** (leading delete icon, same column as take checkmarks), with a **confirm dialog** before removal), **pitch chart** when expanded (headerless body only), and **recording focus** (centered FAB + elapsed vs segment target; over-target warning only). Long hint is in the record control **tooltip** (shortcut + `shadowReadingHint`) — see [`ShadowReadingPanel`](../../lib/features/shadow_reading/presentation/shadow_reading_panel.dart). Take duration is derived from the **WAV header** (see [`wav_duration_ms`](../../lib/core/audio/wav_duration_ms.dart)). Take playback uses a dedicated **`media_kit`** preview player ([`recording_preview_player`](../../lib/core/audio/recording_preview_player.dart)), separate from lesson playback so the loaded lesson is not replaced. The share slot hosts [`SharePracticePosterButton`](../../lib/features/share_poster/presentation/share_practice_poster_button.dart); it is visible only when echo mode is active **and** recordings exist for the active target — see [ADR-0068](../decisions/0068-shadow-toolbar-share-button.md). The wavy mispronunciation underlines for a scored take come from `takeAssessmentNotesProvider`: notes are memoized per `(mediaId, recordingId, assessmentJson)` and the payload decodes once (off the isolate above 32 KB), so an Echo-card rebuild reuses the memo instead of re-parsing the assessment.

## Mobile density

Transcript list and echo-region chrome use [`transcriptDensityOf(context)`](../../lib/core/transcript/transcript_density.dart) to switch between full and compact values. Compact is selected when `isMobilePlatform` ([`lib/core/platform/mobile_platform.dart`](../../lib/core/platform/mobile_platform.dart)) is true (iOS / Android). Values are summarized below:

| Property | Desktop | Mobile |
|----------|--------:|-------:|
| ListView horizontal padding | 12 | 8 |
| ListView vertical padding | 8 | 4 |
| Transcript line vertical padding | 6 | 4 |
| Inter-line gap | 4 | 2 |
| Header-to-body gap | 2 | 2 |
| Primary-to-secondary gap | 4 | 2 |
| Secondary text left padding | 12 | 8 |
| Body line height | 1.45 | 1.35 |
| Secondary line height | 1.4 | 1.3 |
| Echo controls vertical padding | 4 | 2 |
| Echo card gap | 8 | 4 |
| Echo bottom-panel gap | 8 | 4 |
| Echo divider thickness | 1.0 | 0.5 |
| Echo control icon size | 20 | 16 |

Per-line padding, gutter widths, and lens type sizes come from [`TranscriptLensMetrics`](../../lib/core/transcript/transcript_lens_metrics.dart) (canvas v30: line 19 / current 25 on desktop, 16/20 in the video column, 17/23 on phones; the current line sits on a paper card with a lift shadow) (the `Main` / `Phone` boards), not from this density table. The density is resolved from each affected widget's `BuildContext` so the choice follows the live `defaultTargetPlatform` (no static-initialized token).

## Code layout

The subtitle track picker is split into focused modules under
[`lib/features/transcript/presentation/`](../../lib/features/transcript/presentation/),
organized by dependency layer (helpers → primitives → tiles → sections →
actions → action handlers → body → popover route → sheet). The public API is
unchanged; `showSubtitleTrackPicker`, `SubtitleTrackPickerSheet`, and
`SubtitleTrackPickerPresentation` continue to
be exported from [`subtitle_track_picker_sheet.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_sheet.dart).

| File | Responsibility |
|------|----------------|
| [`subtitle_track_picker_helpers.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_helpers.dart) | Pure helpers (`sheetHorizontalPadding`, `trackOptionPadding`, `trackPickerRadioTheme`, `trackLabel`, `findTrack`, `providerLabel`, `providerBadgeColors` — one neutral badge for every source), the `kExpandedTrackListMaxHeight` const, and the `PickerSection` enum. No widgets. |
| [`subtitle_track_picker_primitives.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_primitives.dart) | `SubtitlePanelOverline`, `SubtitlePanelDivider`, `SubtitleToggleTile` (title over hint, switch at the end), and `MetaChip`. |
| [`subtitle_track_picker_tiles.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_tiles.dart) | `TrackOptionTile<T>` (per-track radio row with provider + language chips and delete action) and `NoneOptionTile` (the explicit "none" row in the translation list). |
| [`subtitle_track_picker_sections.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_sections.dart) | `CollapsibleTrackSection` (a flat track row — label over the selected track, chevron — that opens its list in place) and `SelectionSummary`. |
| [`subtitle_track_picker_actions.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_actions.dart) | `TranscriptActionsList` — the phone sheet's Transcript actions (busy-guarded `TranscriptBusyListTile` rows). |
| [`transcript_actions.dart`](../../lib/features/transcript/presentation/transcript_actions.dart) | `TranscriptAction` + `watchTranscriptActions` — the one list of transcript actions shared by the player's Subtitles sheet and the phone sheet (which actions apply to local / YouTube / audio / video, and their labels). |
| [`subtitle_track_picker_sheet_action_handlers.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_sheet_action_handlers.dart) | Free functions owned by the action list: `refreshCloudTranscripts`, `confirmAndDeleteTranscriptTrack`. Import / extract / generate live in their own modules so the transcript empty state shares one entrypoint per action. |
| [`import_subtitle_file.dart`](../../lib/features/transcript/presentation/import_subtitle_file.dart) | `pickAndImportSubtitleFile` — the **single** local-file import flow (file pick → language dialog → repository import → success notice), plus `kSubtitleImportExtensions` and the `SubtitleFilePick` seam. Shared by the picker sheet and the transcript empty state; always emits the `transcriptGeneration*` funnel with `source: local_file`. |
| [`download_transcript.dart`](../../lib/features/transcript/presentation/download_transcript.dart) | `downloadActiveTranscript` — the **single** transcript download flow (read active primary lines → serialize SRT → save/share → notice, no format dialog — the format choice was removed in ADR-0107's UI pass), with `TranscriptLinesLoad` / `TranscriptExportSave` seams. Shared by the ⋯ More menu and the phone sheet. |
| [`subtitle_track_picker_sheet_body.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_sheet_body.dart) | Top-level builders: `buildSheetHeader`, `buildTracksContent` (async data / loading / error wiring), `buildTrackListBody` (primary + translation radio groups, blocked-message callouts, translation track list), `buildDialogSkeletonLoading`. |
| [`subtitle_track_picker_popover_route.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_popover_route.dart) | `subtitlesPopoverRoute` — the content-sized 384px raised-card popover anchored 10px under the top bar (ADR-0093 / ADR-0066), built on the shared `AnchoredPopoverRoute` (ADR-0018). |
| [`transcript_display_settings_sheet.dart`](../../lib/features/transcript/presentation/transcript_display_settings_sheet.dart) | `TranscriptDisplaySettingsSection` — the Display section: `TranscriptTypefacePicker` (Book / Clean), gated highlight + IPA switches, and `TranscriptEnrichmentCard` (progress with Cancel, or failure with retry). |
| [`transcript_typeface_scope.dart`](../../lib/features/transcript/presentation/transcript_typeface_scope.dart) | `TranscriptTypefaceScope` — swaps `TranscriptTypographyTokens` for `.clean()` when the typeface preference is Clean. |
| [`subtitle_track_picker_sheet.dart`](../../lib/features/transcript/presentation/subtitle_track_picker_sheet.dart) | Slimmed sheet: `SubtitleTrackPickerPresentation` enum, `showSubtitleTrackPicker` launcher, and `SubtitleTrackPickerSheet` + its state class. Owns the `PickerSection` expand/collapse state, secondary-selection routing, provider watches, and the sheet vs. dialog layout decision. |

Smoke coverage lives in
[`subtitle_track_picker_sheet_test.dart`](../../test/features/transcript/subtitle_track_picker_sheet_test.dart)
(pumps the sheet in dialog presentation with faked providers and asserts the
empty-tracks hint plus primary + translation section headers for a single
track). The shared import flow is covered end to end by
[`import_subtitle_file_test.dart`](../../test/features/transcript/presentation/import_subtitle_file_test.dart)
(picker cancel, dialog cancel, blank and trimmed languages, success notice,
the `transcriptGeneration*` funnel, and a repository-wiring case asserting the
persisted track). The split is also recorded as
[`2026-07-07-subtitle-track-picker-split-design.md`](../superpowers/specs/2026-07-07-subtitle-track-picker-split-design.md).

The scrollable transcript list is split the same way (issue #1005). The public
API is unchanged: `TranscriptScrollableList` stays in
[`transcript_scrollable_list.dart`](../../lib/features/transcript/presentation/transcript_scrollable_list.dart),
now a composition root (provider watches, `ref.listen` wirings, and the
`ListView.builder` scaffold with the blur-practice cache-extent constants).

| File | Responsibility |
|------|----------------|
| [`transcript_virtual_items.dart`](../../lib/features/transcript/application/transcript_virtual_items.dart) | UI-free render-item model: `buildTranscriptVirtualItems` collapses the echoed line range into one `TranscriptVirtualEcho` card slot, every other line stays a `TranscriptVirtualLine`. |
| [`transcript_auto_scroll_controller.dart`](../../lib/features/transcript/presentation/transcript_auto_scroll_controller.dart) | `TranscriptAutoScrollController` — the auto-follow engine: `ScrollController`, scroll-generation guard, rotating scroll-target `GlobalKey`s, manual-scroll suppression, and the jump-estimate → `ensureVisible` sequence. Owns `kTranscriptScrollAlignment` (0.42) and `kTranscriptScrollEstimateFactor`. |
| [`transcript_line_item_builder.dart`](../../lib/features/transcript/presentation/transcript_line_item_builder.dart) | `buildTranscriptListItem` + `TranscriptListItemScope`: one virtual item → one row (echo card, auto-translate resolve + request scheduling, echo-loop edge rows, `TranscriptLineTile`). `requestableAutoTranslate` stays a top-level function, not a per-row closure (issue #764). |

### Download transcript (SRT / VTT export)

**⋯ More → Download transcript…** (canvas v30, issue #921) saves the active
primary transcript as a subtitle file. The entry appears in both the desktop
More menu and the phone Subtitles & display sheet through the shared
`watchTranscriptActions` list, and only when a transcript row exists for the
media (the cheap boolean `transcriptHasLinesForMediaProvider`, so line-level
rewrites never reshuffle the menu; an empty primary still surfaces the
empty notice on tap). The flow
([`download_transcript.dart`](../../lib/features/transcript/presentation/download_transcript.dart))
reads the primary lines and the media title, serializes straight to SRT
(no intermediate format dialog), and hands the bytes to the platform save dialog (desktop,
`FilePicker.saveFile`) or share sheet (iOS / Android, `share_plus`) — the same
IO shape as the diagnostics, Anki, and practice-poster exports, all through the
shared
[`saveOrShareBytes`](../../lib/core/platform/file_share_export.dart)
helper.
The file is named after the media title
(`transcriptExportBaseName` in
[`subtitle_filename.dart`](../../lib/data/subtitle/subtitle_filename.dart):
filesystem-invalid characters become spaces, whitespace collapses, empty falls
back to `transcript`).

The serializers
([`subtitle_serializer.dart`](../../lib/data/subtitle/subtitle_serializer.dart))
are the write-side inverse of the subtitle parsers
([`subtitle_parser.dart`](../../lib/data/subtitle/subtitle_parser.dart)):
SRT writes 1-based indexed cues with `HH:MM:SS,mmm` timestamps, VTT writes a
`WEBVTT` header with `HH:MM:SS.mmm`. Cues with blank text or non-positive
duration are skipped, and cue text is trimmed with blank interior lines
dropped — the outputs round-trip through `SrtParser` / `VttParser` exactly for
that input. VTT cue text carrying inline `<…>` markup is written verbatim and
the VTT parser strips tags on read, so such cues are the one non-bit-exact
case. Pinned by
[`subtitle_serializer_test.dart`](../../test/data/subtitle/subtitle_serializer_test.dart)
(round trips), `download_transcript_test.dart`, and the `transcript_actions_test.dart`
entry-gating cases.

### Transcript repository shape

[`TranscriptRepository`](../../lib/features/transcript/data/transcript_repository.dart)
owns the transcript surface for a media target. Every public member is a
class method (virtual, overridable by test fakes); the YouTube internals are
the only part-file extensions, both private:

| Part file | Responsibility |
|-----------|----------------|
| [`transcript_repository_youtube_fetch.dart`](../../lib/features/transcript/data/transcript_repository_youtube_fetch.dart) | YouTube transcript fetch orchestration: direct InnerTube fetch, post-fetch primary picker |

Interface notes:

- `resolveOnOpen` is the single public entry for the open path. Its steps —
  primary auto-select and sidecar import — are private
  (`_ensurePrimaryTranscript`, `_importSidecarSubtitles`); callers never
  orchestrate them.
- Subtitle import (`importSubtitle`, `extractEmbeddedTracks`) and
  auto-translate track management (`ensureAutoTranslateTrack`,
  `updateAutoTranslateLineText`, `isAutoTranslateTrackStale`) are class
  methods alongside the rest of the surface.
- `updateAutoTranslateLineText` **buffers** the line and flushes the row at
  most once per `kAutoTranslateFlushInterval` (1 s) window from the first
  buffered line (issue #810 D1) — one row rewrite per burst instead of one
  per line. Reads via `linesForRow` overlay the buffer, so controller and
  UI see the logical state immediately. The autoDispose
  `AutoTranslateCtrl` flushes on its own disposal (player screen unmount);
  a hard kill inside the window loses at most 1 s of translated text. A
  stale skeleton rebuild and `deleteTranscript` drop the buffer for that
  track.
- Reactive lines are repo-owned: `watchPrimaryLines(mediaId)` /
  `watchSecondaryLines(mediaId)` hide target-type resolution, the
  active-row-only fetch, the 16 KB isolate-preload threshold, and the
  merge/distinct of echo-session + transcript watches. The Riverpod
  providers in `transcript_lines_provider.dart` are thin wrappers and
  `autoDispose` families (issue #810 C2): decoded lines and their Drift
  watch streams are released once no widget watches the media, while the
  repository — and its `TranscriptTimelineCache` decode memo — survives for
  warm re-entry. That memo is an `L1Store` LRU bounded to 8 rows (issue
  #810 C1): a `(updatedAt, timelineJson character count)` revision mismatch on
  the same row id and explicit removal on row mutation are the only
  invalidations, and the least-recently-used decode is dropped on overflow.
  `allTranscriptsForMediaProvider` (the per-media track list behind the
  transport CC button and the subtitle picker) joined them as an
  `autoDispose` family in issue #818, so it no longer pins one tracks watch
  per media visited this session.
  The revision is sound because drift stores `updated_at` at whole-second
  granularity and `TranscriptDao.upsert`/`upsertAll` nudge a same-second
  consecutive write one second forward, so the pair changes on every
  content change (issue #810 D5; replaces the previous SHA-1-over-JSON
  identity, which hashed the full 1–10 MB timeline on every watch tick).
  The length half is a Unicode scalar count (`timelineJsonCharacterCount`),
  not `String.length`, so that it matches SQLite `length()`: the revision
  projections (`TranscriptDao.watchRevisionById` / `metaById`) compute it in
  SQL, and a UTF-16 code-unit count would miss the memo for every non-BMP
  timeline (emoji, astral CJK). The Dart-side count is a linear code-unit
  scan (a surrogate pair counts as one character, as SQLite's `length()`
  does) rather than a rune-by-rune walk, and the repository derives it once
  per row per revision tick, threading the revision through the preload and
  decode paths instead of re-deriving it at each step.
- Transcript watches are light: `TranscriptDao.watchSummariesForTarget`
  projects only track metadata + change-tick columns (`selectOnly`, no
  `timeline_json`), and the lines/tracks watchers refetch payloads
  themselves through the memoized codec path (issue #810 D2), so a write
  no longer re-copies every timeline blob of that media to the UI isolate.
- Timeline **encodes** are size-gated like decodes: every write site routes
  through `encodeTimelineJsonGated` (16 KB estimate threshold), which keeps
  small timelines inline and encodes large ones in a background isolate
  (issue #810 D4).
- Track writes have one home: `_upsertTranscriptTrack` (in
  [`transcript_repository_tracks.dart`](../../lib/features/transcript/data/transcript_repository_tracks.dart))
  encodes the lines, builds the row through `buildTranscriptRow`, upserts it
  and drops that row's decoded memo. The four write sites (ASR generation,
  subtitle import, auto-translate skeleton, YouTube direct fetch)
  pass their divergent fields and keep their own id derivation
  (`enjoyTranscriptId` vs. the auto-translate pair id), label rule and
  post-write policy (primary assignment). Read-your-writes
  holds on every path — the memo key is the row's `(updatedAt, jsonLength)`
  revision, which the DAO's same-second nudge changes on every write, and
  the helper's explicit eviction keeps that guarantee independent of the
  revision key.

### Caption fetcher shape

The direct InnerTube caption fetcher is split the same way (issue #1396). The
public API is unchanged — `YoutubeCaptionFetcher`, `CaptionTrack`,
`CaptionFetchResult`, `AllCaptionsResult`, `YoutubeCaptionFetchException`,
`YoutubeCaptionErrorStage`, and `resetLastSuccessfulCaptionProfile()` all stay
exported from
[`youtube_caption_fetcher.dart`](../../lib/features/transcript/data/youtube_caption_fetcher.dart),
which is now the library root. The split stays inside one Dart library
(`part` / `part of`), so the module-private sticky profile key
(`_lastSuccessfulCaptionProfileKey`) and the `_log` logger remain shared across
the parts and no importer or test file changed.

| File | Responsibility |
|------|----------------|
| [`youtube_caption_fetcher.dart`](../../lib/features/transcript/data/youtube_caption_fetcher.dart) | The library root: imports and `part` directives, the `_log` logger, the session-sticky profile state plus `resetLastSuccessfulCaptionProfile()`, the transport-failure classifier, and the `YoutubeCaptionFetcher` class shell — profile-chain policy, track fan-out, preference sort, failure aggregation. |
| [`youtube_caption_fetcher_errors.dart`](../../lib/features/transcript/data/youtube_caption_fetcher_errors.dart) | The typed failure taxonomy: `YoutubeCaptionErrorStage` (InnerTube `/player` vs. `timedtext` boundaries) and `YoutubeCaptionFetchException`. |
| [`youtube_caption_fetcher_models.dart`](../../lib/features/transcript/data/youtube_caption_fetcher_models.dart) | The value types describing tracks and fetch outcomes: `CaptionTrack`, `CaptionFetchResult`, `AllCaptionsResult`. |
| [`youtube_caption_fetcher_player.dart`](../../lib/features/transcript/data/youtube_caption_fetcher_player.dart) | InnerTube `/player` request construction, transport, playability gating, and track extraction (`_fetchPlayer`, `_extractCaptionTracks`). |
| [`youtube_caption_fetcher_track_selection.dart`](../../lib/features/transcript/data/youtube_caption_fetcher_track_selection.dart) | Manual-vs-auto preference and language-tag ranking (`_determineSource`, `_isBetterMatch`, `_preferredLanguageRank`). The `no` → `nb` alias behavior is unchanged. |
| [`youtube_caption_fetcher_timedtext.dart`](../../lib/features/transcript/data/youtube_caption_fetcher_timedtext.dart) | The `timedtext` transport and json3 parsing into `TranscriptLine`s (`_fetchCaptionTrack`). |

## Dictate lens (listening-focus) mode

The **Dictate** lens (`H`, or the third segment of the top bar's
Listen · Echo · Dictate switch; canvas v30, ADR-0093 amendment R4) replaces every transcript cue body text with rounded **shape bars** sized from the hidden words' text boxes, instead of a Gaussian blur (ADR-0093 decision 6 — cheaper to paint, same reveal rules). The user can practice listening first and then peek at the text to check themselves. Like echo, the Dictate lens is a
**per-media player practice mode** (not a Settings preference). The
mode is deliberately hearing-focused:

- The **active playback cue is never auto-revealed**. Even when
  playback runs through the transcript, every cue — including the
  currently playing one — stays blurred. See
  [`specs/006-transcript-blur-practice/spec.md`](../../specs/006-transcript-blur-practice/spec.md)
  § Clarifications (Session 2026-07-08) for the user-facing rationale
  and the rule.
- The only ways to see a cue's text while the Dictate lens is on are
  pointer hover (macOS, Windows) or a tap / press-and-hold that starts
  a hold (every platform).
- While the Dictate lens is on, the transcript list's off-screen pre-build
  window shrinks from 1400 px to 200 px (issue #810 G —
  `kTranscriptScrollCacheExtentPx` / `kTranscriptBlurPracticeCacheExtentPx`
  in `transcript_scrollable_list.dart`): a hidden cue still has to be
  measured and painted as shape bars, and pre-building a screenful of
  unreadable cues buys nothing. The reveal behavior is unchanged — revealed
  cues still drop their shapes individually.

### Toggle, hover, and tap-reveal

- The **toggle** is the **Dictate** segment of the top bar's
  Listen · Echo · Dictate switch (see the
  [player dock](player.md) and
  [Duet presentation](#presentation--the-listen-lens-duet-adr-0093)),
  and the `H` hotkey (`player.toggleBlurPractice`) fires the same action
  via `PlayerInteractions.toggleBlur()`. Entering Dictate also **arms (or
  reuses) a single-line Echo loop region on the active cue** — the loop is
  what hosts the dictation practice card and the looping transport
  behavior ([dictation.md](dictation.md)) — and leaving Dictate via `E`
  lands in Echo with that line looped (`toggleEcho`). There is **no** Hide-text switch in
  the CC display card and **no** blur button on the player dock — the
  Dictate lens owns the mode (ADR-0093 decision 6).
- On macOS and Windows, **hovering a cue unblurs it**; pointer-out
  re-blurs it within one frame. The hover state is owned by the tile
  widget itself so per-frame hover changes do not invalidate unrelated
  cues. This now applies to active and echo cues too — selectable tiles
  carry the same `MouseRegion` as plain cues.
- On every platform (including desktop as a fallback), **tapping a
  blurred cue starts a fixed 3-second hold** (`kTapRevealHoldSeconds`)
  that reveals it. For plain cues the tap also seeks playback to that
  cue; for selectable (active / echo) cues the tap reveals without
  seeking. During the hold the cue is unblurred; when the hold expires
  it re-blurs. Tapping a different cue replaces the hold (the prior cue
  re-blurs immediately, the new cue reveals). Hold duration is **not**
  user-configurable.
- **Press-and-holding a blurred cue starts the same 3-second hold
  without seeking** — the gesture the phone hint pill and dock readout
  advertise ("长按可显示" / "press and hold to show"). On plain cues the
  long-press reveals only (no seek); on selectable (active / echo) cues
  it matches the tap. The tile-level handler is a touch-gated
  `EnjoyPressable.onLongPress` (`isMobilePlatform` — desktop keeps
  click-to-seek semantics, where hover already peeks), and the shape
  bars' `GestureDetector` (`TranscriptBlurText`) carries the same
  reveal hold, so holding anywhere on a hidden cue works, including the
  hidden secondary (translation) line of a selectable cue. Under the
  Dictate lens the loop cues' text is replaced by the masked dictation
  band (`DictationBand`); long-pressing that band peeks the reference
  words for the same hold (see [dictation.md](dictation.md)).

### Persistence

Blur on/off is stored per target on `echo_sessions.blur_active`
(device-local, same row as echo practice fields):

- In-memory state: `transcriptBlurModeProvider`
  ([`transcript_blur_mode_provider.dart`](../../lib/features/transcript/application/transcript_blur_mode_provider.dart)).
- Written by [`PlaybackSessionPersister`](../../lib/features/player/application/playback_session_persister.dart)
  (debounced position ticks + immediate `writeNow` on toggle).
- Restored in [`player_open_coordinator.dart`](../../lib/features/player/application/player_open_coordinator.dart)
  when opening media; cleared with `deactivate()` in
  [`PlayerController.clear`](../../lib/features/player/application/player_controller.dart).

### The display panel

Wide windows open the picker as the Duet **Subtitles & display
popover**: a 384px raised card anchored under the top bar's Subtitles
chip (a PopupRoute, so the player surface parks per ADR-0066), sized to
its content. Narrower windows keep the bottom sheet. Since canvas v30
the panel holds only what you see and read:

- **Subtitles** — Primary and Translation rows; each opens its track list
  in place.
- **Display** — **Transcript type** (Book = Literata, the default; Clean =
  Geist; device flag `transcript.cleanTypeface`, applied by
  `TranscriptTypefaceScope` around the transcript list), **Highlight the
  spoken word** and **IPA under words** (gated as above; a disabled switch
  says what to add first), and a progress card while word timings
  generate (with Cancel) or after they fail (with retry).
- The transcript **actions** — add a subtitle file, use embedded subtitles,
  create / re-run the AI transcript, add word timings & IPA, refresh
  transcripts (re-runs the on-open fetch) — live in the player's **⋯ More** menu on desktop; the wide panel
  ends with a hint pointing there. The phone has no More button, so the
  sheet lists the same actions at its foot. Both read one list,
  `watchTranscriptActions` (`transcript_actions.dart`).
- Hide text is no longer a switch here; it is the Dictate lens.

### Hidden-text rendering

Duet renders hidden lines as **rounded shape bars** sized from the
hidden words' text boxes (measured once per line layout and cached) —
no `ImageFilter.blur` anywhere in the player. The reveal rules are
unchanged (hover / press-and-hold, active cue), and tapping or
press-and-holding the shapes on a selectable cue starts the same
hold-to-peek.

The hidden text is painted via `TranscriptBlurText`
([`lib/features/transcript/presentation/transcript_blur_text.dart`](../../lib/features/transcript/presentation/transcript_blur_text.dart))
inside `TranscriptLineTile`. Only the body text widgets are wrapped —
timestamps, recording badges, hover tints, the active-line rail, and
the merged echo card chrome (rails / dividers / controls) are never
blurred; the cue text inside the echo card is. When the toggle is off
the cue renders exactly as before (zero overhead).

### Active-line and active-cue rule (the 2026-07-08 clarification)

The original draft proposed an "always reveal the active line" rule
as the bridge between desktop hover and mobile interactions. The user
corrected this: the purpose of the mode is hearing-focused practice,
so revealing the active line defeats the goal. The active cue has no
privileged state — `transcriptCueRevealProvider`
([`lib/features/transcript/application/transcript_cue_reveal_provider.dart`](../../lib/features/transcript/application/transcript_cue_reveal_provider.dart))
explicitly does NOT read
`transcriptPlaybackHighlightProvider`, and the widget-level OR
(`!blurEnabled || _hover || providerRevealed`) treats the active cue
exactly like every other cue.

### Echo mode

The Dictate lens continues to apply to cues rendered inside the
echo region, including the active echo cue. Hover and tap-reveal work
the same way as plain cues: the echo tiles carry a `MouseRegion`
(hover reveal) and tapping or press-and-holding the cue text starts
the reveal hold. Only
the cue body text is hidden — the echo card chrome and the
shadow-reading panel are not.

### Tests

Coverage lives under
[`test/features/transcript/`](../../test/features/transcript/) and
[`test/features/player/`](../../test/features/player/):

- `transcript_blur_mode_provider_test.dart` — activate / deactivate /
  toggle / restoreFromSession.
- `transcript_blur_session_persist_test.dart` — `blur_active` written
  via `PlaybackSessionPersister.writeNow` and restored.
- `player_top_bar_test.dart` — the desktop mode switch has
  **Listen · Echo · Dictate** segments, and tapping **Dictate**
  (`player-lens-dictate`) selects the Dictate lens.
- `player_interactions_class_test.dart` — `toggleBlur()` activates and
  deactivates `transcriptBlurModeProvider`, and does not activate when
  there are no transcript lines.
- `transcript_display_gating_test.dart` — the CC display card has
  **no** Hide-text switch (the Dictate lens owns it).
- `transcript_blur_hover_test.dart` — pointer-enter reveals;
  pointer-out re-blurs; toggle-off bypass.
- `transcript_blur_selectable_reveal_test.dart` — the active / echo
  (selectable) cue reveals on hover and tap-reveal, matching plain cues.
- `transcript_blur_hold_test.dart` — tap seeks + reveals; long-press
  reveals without seeking; expiry re-blurs; second tap replaces the
  hold; toggle-off bypass; long-press on a selectable cue's hidden
  shapes reveals.
- `transcript_blur_active_line_stays_blurred_test.dart` — drives the
  active cue through several indices while blur is on and asserts the
  active cue never auto-reveals (the spec's hard rule). Karaoke on does
  not change that contract. IPA overlay on also must not auto-reveal or
  leak stored phone labels through an unrevealed cue.
- `transcript_blur_long_list_perf_test.dart` — 10 000-line smoke:
  shape-bar tiles render unrevealed and scrolling throws no exception.

## Presentation — the Listen lens (Duet, ADR-0093)

Each cue is a flat row on the ground. On desktop a 44px gutter (36px in
the video column) holds a mono 11px timestamp (right-aligned) and, when
the line has takes, a you practiced dot; on phones the gutter is an 8px
practiced-dot column and the active cue's time sits above its text in
original-ink. The text column carries the Literata line (17 desktop /
15 video / 16 phone; the active cue 21 / 17 / 20 at weight 500) with the
Geist secondary translation (13.5, active 14.5; 12.5 / 13.5 in the video
column and on phones) under it — no plate, no rail, no accent wash.
Every size lives in
[`TranscriptLensMetrics`](../../lib/core/transcript/transcript_lens_metrics.dart),
resolved per surface (desktop, video column via
`TranscriptVideoColumnScope`, phone). Inactive cues read ink3 and brighten to ink on hover. The karaoke
word paints as an **original-blue underline** on the spoken word (plain
markup path and aligned-words path alike). The recording-count badge is
replaced by the gutter dot; the count stays in the accessibility label.

The gutter timestamp shares the first text line's alphabetic baseline
(the row aligns on baseline whenever the time is in the gutter), and the
active cue's time takes original-ink. The practiced dot hangs below the
timestamp out of layout flow, so a line with takes is exactly as tall as
one without. With the IPA overlay on, each word is a column whose IPA
label starts at the word's left edge (1px inset, never centred), words
sit 0.26em apart, and wrapped rows are 8px apart (10px in the Echo loop),
matching the `Main` board. Emphasized words keep the line's weight 500
rather than a separate bold. Echo lens rows (the faded context around the
loop) never show the IPA overlay.

## Karaoke highlight

The "what is highlighted right now" question has a single owner:
[`transcriptPlaybackHighlightProvider`](../../lib/features/transcript/application/transcript_playback_highlight_provider.dart)
returns a record of `({int cueIndex, int? wordIndex})` per media id:

- `cueIndex` — the echo-aware active cue (`-1` when there are no lines),
  quantized on the 400 ms display position bucket.
- `wordIndex` — the karaoke current-word index on that cue, or `null`
  when karaoke is off / still loading, `karaokeSwitchEnabled` is false
  (no timed words on owned media), the cue is out of range, or the
  position is in a word gap. This is gated by the
  `transcript.karaokeHighlight` setting **and** display readiness
  ([ADR-0074](../decisions/0074-karaoke-word-highlight.md),
  [ADR-0078](../decisions/0078-on-demand-transcript-enrichment.md)).

The 50 ms karaoke position stream is watched **only after** the karaoke
gate passes, so karaoke-off transcripts never subscribe to the word tick
stream. Consumers that only need the cue index must use
`.select((h) => h.cueIndex)` on the watch / `ref.listen` (and plain
`.cueIndex` on reads) so they are not rebuilt on the 50 ms word ticks;
only the active transcript tile watches the full record (for the
in-place word paint). The separate `karaokeWordIndexProvider` /
`activeCueWordIndexProvider` providers were folded into this one (the
latter was an orphan with no call sites). Provider tests live in
[`transcript_playback_highlight_provider_test.dart`](../../test/features/transcript/application/transcript_playback_highlight_provider_test.dart).

## Familiar-form IPA derivation

[`wordIpaSpelling`](../../lib/data/subtitle/transcript_word_ipa.dart) turns a
word's stored phone labels into the familiar teaching form the IPA overlay
paints. The result depends only on `TranscriptWord.phones`, so it is memoized
per word instance in an `Expando` — weak keys, so an entry dies with the word
and no eviction policy is needed. The transcript list asks for the same words
again on every cue change, and `transcriptDisplayReadiness` asks per line, so
the memo takes the repeated derivation out of both paths. The readiness scan
also stops once `hasPhones` and `hasTimedWords` are both known: the flags are
monotone, so the remaining lines cannot change them.

The invariant the memo relies on: a `TranscriptWord`'s `phones` list is never
mutated after construction (`TranscriptWord` is `@immutable`, and every
producer builds a fresh list).

## Auto-translate source key

Full-video translation starts from the transcript toolbar or after successful subtitle generation when **Translate after recognition** is selected. Managed local TranslateGemma receives one cue per request: joining the first two cues in a numbered batch could shift every following translation by one row. Cloud translation keeps numbered batches and retries missing lines separately. **Translate again** refreshes a completed AI track without modifying the original subtitles or imported translation tracks. Pausing a refresh preserves the new results already received; continuing translates the remaining cues.

[`autoTranslateSourceKey`](../../lib/features/transcript/domain/auto_translate.dart)
hashes the normalized primary cue text together with the language pair into
the `sourceKey` fingerprint every AI cue stores, so an edited primary text
soft-invalidates that line. The transcript list re-derives that key for every
visible row on every rebuild — the row builder and the echo card both resolve
the secondary text — while auto-translate is active, so the expected key is
memoized per primary line instance in an `Expando`: weak keys, so an entry
dies with the line and no eviction policy is needed.

The invariant the memo relies on: a `TranscriptLine`'s `text` is never mutated
after construction (`TranscriptLine` is `@immutable`), and the normalized text
and the language base tags are pure functions of it. The memo records the
language pair it was derived for and re-derives when the pair changes, so a
target-language switch costs one derivation per line rather than one per
rebuild.

## Cue identity

[`cueIdFor`](../../lib/features/transcript/domain/transcript_blur.dart) is the
single source of truth for which `TranscriptLine` maps to which blur-reveal
provider entry: it strips the inline markup, trims the text, and hashes the
result together with the line's start and end. Every transcript tile derives
that id while it builds — once for the reveal provider key, again for the
reveal check, and again on each tap-reveal hold — and the active tile rebuilds
at word-boundary rate during karaoke playback, so the same line was stripped,
hashed, and stringified over and over on the UI isolate. The markup parse
itself was already cached by content, so the repeat path paid for the trim, the
FNV-1a walk, and the id string.

The id is now memoized per line instance in an `Expando`: weak keys, so an
entry dies with the line and no eviction policy is needed.

The invariant the memo relies on: a `TranscriptLine`'s `text`, `startMs`, and
`durationMs` are never mutated after construction (`TranscriptLine` is
`@immutable`), so a cached id stays valid for the instance's lifetime. The
memo is keyed by instance identity, so two value-equal lines keep their own
entries and still derive the same id.

## Recording overlap counts

[`countRecordingsPerLineIndex`](../../lib/features/transcript/domain/transcript_recording_counts.dart)
answers "how many shadow-reading takes overlap this cue?" for every cue of a
media. The counts feed the recording badge on each transcript row and the
practice-poster stats, and the whole set is recomputed whenever the transcript
lines or the recordings change.

The overlap rule is `max(startA, startB) < min(endA, endB)`. Applying it by
scanning every recording for every cue costs `lines × recordings`. Instead the
recording windows are projected onto two sorted lists — their start times and
their end times — and each cue is resolved with two binary searches. A cue
overlaps exactly the recordings that started before the cue ends, minus the
ones that ended at or before the cue starts. Those two sets are nested (a
recording that ended at or before the cue started also started before the cue
ends), so their difference is the overlap count and the two sorted projections
are enough to answer every cue.

A window of non-positive length never overlaps anything, so it contributes
nothing: a recording with a zero or negative duration contributes no window,
and a cue with a zero or negative duration has no count.

## Echo card tile reuse

[`EchoRegionMergedCard`](../../lib/features/transcript/presentation/transcript_echo_region_merged_card.dart)
is one item of the virtualized transcript list, so every list rebuild
rebuilds it — and it used to rebuild every cue of the echo range on every
rebuild. Nothing caps the loop length, so the cost scaled with it: a cue
change over a 300-line loop rebuilt 300 `TranscriptLineTile`s in one frame
(~120 ms — a dropped frame), while a typical few-line loop was free.

The card now keeps one cached tile per line and reuses the **same widget
instance** when that line's inputs are unchanged, so Flutter's
identical-widget short-circuit skips the line's whole subtree. A cue change
over a 300-line loop rebuilds 2 tiles — the outgoing and the incoming active
cue — instead of 300: ~120 ms → ~15 ms per cue change.

A cached tile is reused only while its inputs record is unchanged: the line,
`isActive`, the resolved secondary text, `canRetranslate`,
`wavyWordIndexes`, the recording count, and the loop font size. The card
drops the whole cache when the transcript `lines` list identity changes, the
`mediaId` changes, or the echo range moves.

The invariant the cache relies on: a line's inputs fully determine how its
tile renders, and the card never serves a tile built against a superseded
transcript. Provider-driven rebuilds inside a tile (karaoke highlight, blur,
tap-reveal) and inherited-driven rebuilds (theme, locale, media query) are
unaffected — a tile subscribes to those itself, so the short-circuit only
prunes parent-driven rebuilds.

Auto-translate request scheduling stays per line per build, exactly as
before: the policy depends on controller state read at build time, and the
controller dedupes in-flight requests and pumps its own queue.

`reuseUnchangedTiles: false` rebuilds every tile on every build — the
pre-optimization path — so the microbenchmark in
[`transcript_echo_region_card_rebuild_perf_test.dart`](../../test/features/transcript/transcript_echo_region_card_rebuild_perf_test.dart)
can measure both sides in one process.

### Playback position ticks

The card does **not** subscribe to `displayPositionProvider`.
[`EchoRegionDictationBand`](../../lib/features/transcript/presentation/transcript_echo_region_dictation.dart)
owns that watch in blur (dictation) mode and feeds `currentPlaybackMs` into
`DictationBand`, so a position tick rebuilds only the band subtree — the
masked word blocks and their active-word highlight. Before the split the card
watched the position itself and rebuilt the whole echo card, including the
tile-cache lookup and the entire tile list, on every tick even outside blur
mode. The loop label reads dictation status through a narrow `.select`, not a
full session watch, for the same reason.

The contract has two halves: a tick must not rebuild the card or any cached
line tile, and it must move the band's active word. Moving the watch back into
the card restores a per-tick rebuild of a potentially 300-line loop; dropping
it from the band pins `currentPlaybackMs` at 0, which disables played-word
dimming and the active-word highlight. The regression test
[`transcript_echo_region_dictation_position_tick_test.dart`](../../test/features/transcript/transcript_echo_region_dictation_position_tick_test.dart)
pins both halves — it pushes two ticks in blur mode and asserts that the card's
loop-brackets painter identity (the card constructs a fresh painter on every
build) and `transcriptTileBuildCount` stay unchanged, while
`DictationBand.currentPlaybackMs` and the highlighted word index advance.

## Alignment engine (Craft save + on-demand enrich)

`packages/forced_alignment` maps known text + 16 kHz extractable PCM to
word/phone timings (Echogarden-shaped result, flatten adapter for enjoy-web
`WordTiming` / `PhoneTiming`). Production success requires a same-language
**spoken** eSpeak-NG reference (waveform + word/phone events), not a
duration-model tone stand-in. Missing voice → `spokenReferenceUnavailable`.
**Craft save** is the automatic product caller ([ADR-0073](../decisions/0073-craft-timeline-enrichment.md) /
[ADR-0076](../decisions/0076-stacked-ipa-player-controls.md)):
every real (non-dedupe) Craft write attempts `alignSegments` and may attach
nested spans onto spec 030 lines. **On-demand enrich** ([ADR-0078](../decisions/0078-on-demand-transcript-enrichment.md))
is the CC-sheet button: owned media (a local file, or a stored HTTP(S)
`mediaUrl`) extracts 16 kHz mono PCM via
[`pcm16k_mono.dart`](../../lib/data/audio/pcm16k_mono.dart) (**FFmpegKit** on
Android/iOS/macOS; CLI `ffmpeg` on Windows and Linux, including a binary next
to the Linux app/AppImage). HTTP(S) URLs are first downloaded with Dart
[`http`](../../lib/data/audio/http_media_download.dart) so FFmpeg only sees a
local file on every platform. While a long file runs per-cue extract + `align()`,
the enrich tile shows **cue N of M** plus a determinate bar and stays tappable
to cancel. YouTube phonemizes
caption text (untimed words + IPA labels, no demux). Karaoke highlight
([ADR-0074](../decisions/0074-karaoke-word-highlight.md))
and IPA display ([ADR-0076](../decisions/0076-stacked-ipa-player-controls.md))
only **read** stored spans when their player transcript toggles are on **and**
capability gating allows it; they do not run alignment on open/play/seek.
Learners never hear the spoken reference. Import / YouTube / ASR remain
line-only writers until enrich. macOS embeds `libespeak-ng.dylib` and iOS
embeds `eSpeakNG.framework` plus the trimmed voice data (see
[packaging.md](../packaging.md#espeak-ng-alignment-reference)). Android
extracts the same tree from Flutter assets and must include `espeak-ng-data/lang/`
(Flutter does not recurse directory assets) or `espeak_SetVoiceByName`
fails; a missing lib on other packaged hosts still fail-closes. See
[ADR-0071](../decisions/0071-on-device-alignment-engine.md)
and [ADR-0072](../decisions/0072-spoken-alignment-reference.md).

The Craft save hook and the on-demand enrich run **one** alignment pipeline
([`align_lines_to_pcm.dart`](../../lib/data/subtitle/align_lines_to_pcm.dart)):
decode 16 kHz mono PCM → align one segment per line (segment id = line index)
→ attach the word/phone spans back onto the lines → validate that the line
count did not change. Only the failure vocabulary differs — Craft fails closed
and keeps today’s line timings, the CC-sheet enrich reports a typed reason
(`audioUnavailable` / `internal` / the engine’s failure reason / `cancelled` /
`line count changed`). The long-file path stays **per-cue** (extract + `align()`
against a padded window) because it aligns one cue at a time rather than the
whole file; it keeps its own segment assembly.

The on-demand enrich is split into focused modules under
[`lib/features/transcript/application/`](../../lib/features/transcript/application/).
The public API is unchanged: `TranscriptEnricher`, `transcriptEnricherProvider`,
`TranscriptEnrichmentController`, and every state / outcome type stay exported
from
[`transcript_enrichment_controller.dart`](../../lib/features/transcript/application/transcript_enrichment_controller.dart),
so the CC sheet, the player's ⋯ More menu, and the enrichment tests import
them from the same path as before.

| File | Responsibility |
|------|----------------|
| [`transcript_enrichment_state.dart`](../../lib/features/transcript/application/transcript_enrichment_state.dart) | The enrich run's vocabulary: `TranscriptEnrichmentPhase`, `TranscriptEnrichmentState`, the `EnrichProgressFn` / `ReplaceTimelineFn` typedefs, the public `TranscriptEnrichmentOutcome` (`Ok` / `Err`), and the shared `EnrichAttachment` result both engines return. No I/O. |
| [`transcript_owned_alignment.dart`](../../lib/features/transcript/application/transcript_owned_alignment.dart) | The owned-media engine: `alignOwnedMedia` runs the whole-file strategy for clips up to `kMaxWholeClipSeconds` and the per-cue windowed strategy for longer ones, and returns the attached lines or a typed rejection reason. It does not persist. |
| [`transcript_enricher_phonemize.dart`](../../lib/features/transcript/application/transcript_enricher_phonemize.dart) | The YouTube engine: `phonemizeTranscriptLines` phonemizes the cue text and attaches the IPA labels. It does not persist. |
| [`transcript_enricher.dart`](../../lib/features/transcript/application/transcript_enricher.dart) | `TranscriptEnricher` — the worker: it maps the language, downloads remote media, picks the engine, and persists through the `_persistIfChanged` guard. |
| [`transcript_enrichment_controller.dart`](../../lib/features/transcript/application/transcript_enrichment_controller.dart) | The Riverpod surface: the `transcriptEnricher` provider and the `TranscriptEnrichmentController` notifier. |

The dependency direction stays one-way: `state` ← `owned_alignment` /
`enricher_phonemize` ← `enricher` ← `enrichment_controller`. Nothing imports
the controller back.

One asymmetry is deliberate: the YouTube path wraps its persist in a `try`
that reports `internal`, while the owned path lets a persist failure
propagate. Do not "fix" that by moving the guard — the two paths fail
differently on purpose.

## Transcript editor (⋯ More → Edit transcript)

The player's ⋯ More menu and the phone Subtitles & display sheet list
**Edit transcript** as the first row of the Transcript section (v30 `Main`
board) whenever at least one transcript track exists for the media
(`allTranscriptsForMediaProvider`). The entry is `transcript-action-edit` in
[`transcript_actions.dart`](../../lib/features/transcript/presentation/transcript_actions.dart);
both surfaces render the same `watchTranscriptActions` list.

Choosing it pushes `/player/:mediaId/edit-transcript`
([`TranscriptEditorScreen`](../../lib/features/transcript/presentation/transcript_editor_screen.dart)),
a child of the player route: the player stays mounted underneath, so playback
keeps running (the transport stays in the dock) and the leave-player teardown
does not fire. The editor loads the active primary transcript row (falling
back to the first track when no session is active) and lays each cue out as a
paper card with the line text plus **Start (seconds)** / **Duration
(seconds)** fields.

Save goes through `TranscriptRepository.replaceTimeline` (`transcriptDao.upsert`
plus timeline-cache invalidation), so the same-second revision nudge and the
`(updated_at, jsonLength)` decode-memo key keep working and the player's
transcript watches re-emit the edited lines live. Rules:

- Timing fields accept decimal seconds (`1.25` ⇒ 1250 ms); malformed input
  never reaches the field (the formatter rejects the edit as typed) and a
  blank / unparseable value still blocks the save with a notice, writing
  nothing.
- Leaving the editor with unsaved edits (back button or system back) asks
  for confirmation before discarding; a successful save pops without the
  prompt.
- A cue's nested word timings survive only while its text is unchanged; once
  the text changes they no longer match and are dropped
  (`editedTranscriptLine` in
  [`transcript_line_editing.dart`](../../lib/features/transcript/domain/transcript_line_editing.dart)),
  so karaoke / IPA falls back to line-level display instead of highlighting
  stale words.

Scope: the editor edits existing cues only — no add / delete / reorder of
lines and no secondary (translation) track editing.

## Network proxy

The YouTube InnerTube caption fetch runs on `dart:io` and follows the OS system proxy on desktop ([network-proxy.md](network-proxy.md), ADR-0103); behind a system-proxy VPN it no longer bypasses the tunnel. Transport-level failures append a `Hint:` naming the proxy mode.

## Future

- Multiple languages, cue add / delete / reorder, export — parity with web
  `TranscriptDisplay`.

## Shared subtitle presentation and temporary language display

The video overlay and transcript use the same Book/Clean typography rule. Clean
sans is the device default when no explicit preference exists; existing saved
Book/Clean choices remain supported. Video captions use larger 36/28 base sizes
with real black stroked text, not unpositioned duplicate glyphs.

The transcript header exposes Original/Bilingual. It is a session-only display
override shared with the video overlay, keeps an explicitly disabled overlay off,
and never deletes translations or triggers a new translation request. An explicit
overlay-mode change clears the temporary override. Dictate blur continues to hide
answers regardless of this toggle.

Embedded cross-script bilingual cue text is split for display and scoring. The
parser retains same-language wrapped lines, Chinese originals, and ambiguous
mixed-language originals rather than deleting Chinese characters. A bounded L1
cache keeps parsing out of repeated render work. The hint sits above the list,
can be dismissed for the session, and can be restored from the header help icon.

## Track provenance and maintenance

The dedicated subtitle button owns track selection and transcript actions.
Where that button is present, the player More menu contains media actions and
shortcuts instead of another subtitle entry. The subtitle panel omits the video
caption-mode control (CC owns that mode), and hides IPA and word highlighting
switches when the selected track has no data for them. Cloud refresh and export
are collapsed under More.

The progress action disappears on completion. Translate again sits immediately
after Transcribe again in the subtitle panel and is never started by opening
that panel. Successful recognition with Translate after recognition checked
refreshes the matching AI translation cache once; ordinary playback and resume
keep completed translations.

Generated source tracks and auto-translation tracks have separate roles. The
latter do not appear as source choices or become a fallback primary after delete.
Imported names are preserved. New successful recognition/translation jobs write
on-device provenance and completion time under `transcript.generation_info.`.
The picker displays those stored facts, never the currently selected engine.
Legacy rows without completion records display their original added time rather
than a fabricated recognition time. Deleting a track asks for confirmation and
removes the track, not its video or sidecar subtitle file.
