# Craft from Text

## Summary

**Craft** helps language learners build a personal library of shadow-reading audio by turning spoken or typed thoughts into idiomatic target-language audio. Generated items are regular library media (`provider = 'craft'`) — they support echo mode, transcripts, and library browsing without special wiring.

Craft ships two modes (see [ADR-0060](../decisions/0060-craft-voice-express-dual-mode.md)):

| Mode | Entry | What it does | When to use |
|------|-------|-------------|-------------|
| **Express** (default) | Speak a thought | Voice-first linear flow: speak → ASR → AI rewrite → TTS → save/loop | You want to capture spontaneous thoughts fast |
| **Advanced** | Paste / type text | Two-tool layout: Translate panel + Synthesize panel | You already have prepared text |

Craft is a top-level page (the `Craft` / `PhCraft` boards): an `EditorialHeader` with the `craftOverline` eyebrow and Literata title, and the mode `EnjoySegmentedControl<CraftScreenMode>` (the Duet sliding-thumb primitive from [ADR-0093](../decisions/0093-duet-design-language.md), `craftModeExpress` / `craftModeAdvanced` labels) plus a **History** button on the header row — beside the title on wide panes, under it below the compact breakpoint (History becomes an icon button there). Express adds a **Capture → Rewrite → Audio** stepper (`CraftStageStepper`, driven by `CraftJobState.stage`) and renders its stages inside one paper card; the capture card caps at 460 px and hugs the top. The idle capture view reads mic → Literata prompt → subtitle → source/target **endonym** chips (`languageEndonymLabel`, e.g. `中文 → English`) → Type instead; the recording view uses the you-violet voice (timer, pulse, stop), never the danger red. Switching modes still routes through `_changeMode`, so unsaved in-memory TTS previews are confirmed before being discarded.

## Visual language

Craft's presentation layer follows [ADR-0093](../decisions/0093-duet-design-language.md) — same primitives as the already-migrated player, home, and settings surfaces:

| Concern | Primitive |
|---------|-----------|
| Mode switcher | `EnjoySegmentedControl` (sliding thumb, no Material `SegmentedButton`) |
| Header actions | Mode segmented + `EnjoyButton.secondary` History (icon button below the compact breakpoint) |
| Surfaces | `EnjoyCard`; hand-rolled surfaces use `ShapeDecoration` + `RoundedSuperellipseBorder` / `ClipRSuperellipse` |
| Buttons | `EnjoyButton.primary` / `.secondary` / `.ghost` / `.destructive`, `EnjoyIconButton` |
| Tappables | `EnjoyPressable` — no `InkWell` / `Material` ink islands (ADR-0089 §6) |
| Section titles | `EnjoySectionHeader` inside tool panels |
| Grouped list | `EnjoyCard` + `SettingsRow` / `SettingsRowDivider` / `EnjoyIconTile` (history screen) |
| Empty state | `EmptyState` / `EnjoyIconOrb` |
| Progress | `LoadingIcon` instead of bare `CircularProgressIndicator` |
| Numerals | `enjoyMonoStyle` (Geist Mono) for language codes and durations — never `fontFamily: 'monospace'` |
| Color | `EnjoyThemeTokens.of(context)` role tokens only (`fill`, `hairline`, `accentInk`, `textFaint`, `scoreBad`, …) — no `Color(0x…)` literals |

Dialog action rows keep the repo-wide `TextButton` idiom inside `showEnjoyAlertDialog`, matching already-migrated dialogs.

## Navigation

Craft is a first-class entry point (see [ADR-0061](../decisions/0061-craft-first-class-history.md)), reachable from three places:

- **Home header** — an `OutlinedButton.icon` labelled `homeCraftAction` sits before the `Import` button in both `EditorialHeader` trailing sites on Home (loaded and loading/skeleton states share a `_HomeHeaderActions` widget) → `/craft`.
- **Global hotkey** — `c` (`global.craft` in `hotkey_definitions.dart`, scope `global`, customizable) opens Craft from anywhere except webview-owned routes — `/player/*` and `/youtube/*` (`GlobalCraftHotkeyCommand` gates there so bare `c` reaches in-webview text entry such as the YouTube login form, which never becomes Flutter's primary focus). No-op when already on `/craft` or a `/craft/*` route.
- **Import chooser** → **Craft from text…** → `/craft` (original entry point, retained).

Flows as a full-screen route; back returns to wherever the user came from.

**Branding**: "Craft" is kept as an untranslated brand term in the Chinese locale (`craftScreenTitle` / `homeCraftAction` both render `"Craft"` in `app_zh.arb`), matching the existing `importCraftFromText` → `"Craft…"` convention — it is not translated to a Chinese word.

### Remembered preferences

Craft choices persist across sessions so learners don't re-pick them every time. `CraftPreferencesCtrl` (keepAlive) stores a JSON blob under the Drift settings key `craft.preferences_v1` (`SettingsKeys.craftPreferencesV1`):

| Persisted | Notes |
|-----------|-------|
| Last screen mode | Express / Advanced — reopening Craft restores it |
| Translation style **per mode** | `expressStyle` (first-run default `auto`) and `advancedStyle` (first-run default `natural`) |
| Custom prompt | Remembered alongside the style it belongs to |
| Voice **per base language** | Map like `{'en': 'en-US-GuyNeural'}`; entries validate against `isKnownCraftVoiceId` (Azure Neural **or** OpenAI speech) on load and are dropped if neither catalog knows them. The map is engine-agnostic on purpose — the *state* selection is what gets engine-filtered, so switching engines never destroys the learner's earlier pick |

Deliberately **not** persisted: the language pair. It always re-seeds from the learner's app preferences on entry — `CraftController.build()` reads `AppPreferencesCtrl.effectiveNativeLanguage` / `effectiveLearningLanguage` synchronously (so the Express idle pill never renders the `—` placeholder), and the lazy per-widget seeding that used to live in `CaptureStage._startRecording` / `TranslateTool.initState` is gone.

The blob lives in the single local session database, so reads/writes are unconditional — there is no signed-out state ([ADR-0107](../decisions/0107-local-only-no-account-spine.md)). `CraftController` setters write through to the prefs controller but never persist on programmatic restores — `loadForEdit` prefills an item's own values via `copyWith` and does not touch the blob. A late hydration never clobbers user input: every user-intent setter latches `prefsHydrationMutated` (the guard on `CraftControllerCore`), and hydration is skipped while an edit-from-history restore is in flight.

### Craft history (`/craft/history`)

An `EnjoyIconButton` history action (tooltip `craftHistoryTooltip`) in the Craft app bar opens `CraftHistoryScreen`, which lists every media item where `Audios.provider == 'craft'`, newest-updated first (`craftHistoryProvider` — a thin `StreamProvider` over `mediaRegistryProvider.watchAll()`, no new query or schema). Rows render as a **grouped inset list**: one `EnjoyCard` with a `SettingsRow` per item (`EnjoyIconTile` sparkle leading icon, title, localized date subtitle, destructive `EnjoyIconButton` remove affordance) under a single `EnjoySectionHeader` titled `craftHistoryTitle` with the item count as its caption, matching the Settings rhythm. Empty state uses `craftHistoryEmptyTitle` / `craftHistoryEmptyHint` / `craftHistoryEmptyAction` in an `EmptyState`.

Each row can **Remove Craft record** (`CraftLibraryRepository.removeCraftHistoryRecord`): clears Craft provenance by setting `Audios.provider` from `'craft'` to `'user'`. The same media id, audio file, and transcript stay in the library for practice (no Craft badge). This is not a library delete and not a soft-hide list. If the removed item is the active edit session (`editingMediaId`), the controller resets via `resetForNextCapture`.

### Edit an existing Craft item

Tapping a history item calls `CraftController.loadForEdit(mediaId)`:

- Loads a `CraftEditSource` snapshot (`lib/features/craft/domain/craft_edit_source.dart`) via `CraftLibraryRepository.getCraftEditSource` — returns `null` (surfaced as `craftEditUnavailable`) if the item no longer exists.
- Prefills **Express** mode (stage `rewrite`) when the item's `sourceFlag == 'craft-express'` and it has a native-language transcript; otherwise prefills **Advanced** mode with the reconstructed practice text loaded into the Synthesize tool.
- Sets `CraftJobState.editingMediaId`, which routes the next `saveToLibrary` call to `CraftLibraryRepository.updateCraftedFromText` (update the same media id, replacing audio + primary transcript) instead of `CraftLibraryRepository.importCraftedFromText` — editing never creates a duplicate library entry. `editingMediaId` is cleared by `setScreenMode` and `resetForNextCapture`.

## Express mode

A linear three-stage pipeline (`CraftStage` enum: `capture` → `rewrite` → `audio`) orchestrated by `ExpressFlow`. The core product insight: **learners can't speak fluently because they don't have enough to say** — so the default flow starts from the user's own voice, not prepared text.

### Capture stage (`CaptureStage`)

- Large mic button (72px phone / 88px tablet+); tap to start, tap red stop button to finish. Both are `EnjoyPressable` over the `shadow_record_fab` lit-fill idiom (`enjoyLitFillDecoration` + `enjoyLitShadow`), with a soft radial halo — no ink ripple
- The `source → target` language pair reads as a mono pill above the title (`enjoyMonoStyle`, `fill` + `hairline` surface)
- Live waveform animation (`accentInk` bars) + a mono recording timer in `scoreBad`-equivalent error red while recording
- **Cancel** — discards the take without ASR (`CraftController.cancelCapture()`); also wired to Escape (cancel in place, same priority as shadow-reading cancel) and route leave / back (clears `isCapturing` so reopen cannot stick on a dead Stop UI)
- **Text fallback** — a ghost "type instead" button replaces the mic with a `TextField` (skips ASR), plus an `EnjoyButton.primary` submit
- Capture is delegated to the shared [`MicCaptureSession`](../../lib/core/audio/mic_capture_session.dart) (not the controller): mic permission, the 16 kHz mono WAV config, the user's chosen microphone (**Settings → Recording → Microphone now takes effect in Craft**), and the recreate-after-stop-or-failed-start workaround all live there — the same owner as `ShadowReadingPanel`
- On stop, `CraftController.stopCapture(bytes)` stores the bytes and `transcribeAndRewrite()` runs ASR (`CraftTranscriber`) → guarded empty-transcript check → LLM rewrite (`CraftTranslator`) → advances to the rewrite stage

### Rewrite stage (`RewriteStage`)

- **Editable native transcript card** (labelled "Your words") — an `EnjoyCard` with a quote glyph header, a hairline Re-translate action, and a recessed `TextField` so learners can correct recognition errors; edits write to `rawTranscript` (+ synced `sourceText`). When the native text differs from the last successful rewrite input (`isRawTranscriptDirty`), a **Re-translate** action appears on the card (`craftReTranslateButton`)
- **Editable target text card** (labelled "In [target]…") — a mono `accentInk`/`accentSoft` language badge plus `TextEditingController` that defers background state changes while focused; an explicit Re-translate or Regenerate unfocuses the field before replacing it with the new result. The field is height-capped (`maxLines: 10`) to avoid layout overflow
- **Options panel** — an `EnjoyCard` holding the always-visible `StylePicker` + engine-aware `VoicePicker`, split by a hairline divider; style starts from the remembered Express style (**Auto** on first run); voice from the remembered per-language pick, falling back via `CraftVoiceCatalog.defaultVoiceFor` when unset. On the zero-config local Windows SAPI engine the voice row renders a plain localized "local" state instead of a dropdown (see [Voice picker](#voice-picker-engine-aware))
- Re-translate / Regenerate keep the form visible with inline progress when a target already exists (full-screen "Crafting…" spinner only for the first rewrite)
- Three action buttons (all `EnjoyButton`):
  - **Regenerate** → `controller.regenerate()` — re-runs the LLM rewrite on the current native transcript with the current style (same path as Re-translate; no-op if below `craftMinTextLength`)
  - **Re-record** → `controller.resetForNextCapture()` — back to the capture stage
  - **Generate audio** → `controller.generateAudio()` — synthesizes with `selectedVoice` and advances to the audio stage

### "Auto" translation style

A new `TranslationStyle.auto` is the **default** for Express mode. Instead of a literal translation, the system prompt (defined in `CraftTranslationServiceTranslator._autoStylePrompt()`) instructs the LLM to act as a **language partner** — reading the user's spontaneous thought, understanding their intent and personal style, and rewriting it idiomatically in the target language as a fluent speaker would naturally say it. The prompt is distinct from all other style prompts (literal, natural, casual, etc.).

`auto.promptSuffix` returns an empty string (the full prompt is assembled by the translator) and `showsCustomPrompt` returns false (no custom-prompt field is shown when Auto is selected).

### Audio stage (`AudioStage`)

- **Script block** — a `fill` + `hairline` superellipse card with a mono `accentInk` language pair and an `accentInk` left rail, wrapping the full learning-language text (selectable) so the learner can follow along while previewing. Long scripts scroll inside a capped viewport (~240px) so the player and actions stay reachable; text is never ellipsis-truncated.
- **Inline preview player** — an `EnjoyCard` with a lit-fill play/pause circle and a single-row progress control (mono time · slider · mono duration). Both Express and Advanced mount the same `CraftPreviewPlayer`, which owns the single `CraftPreviewController` (`audioplayers` `AudioPlayer`) and feeds it `state.previewAudioBytes` from memory via `BytesSource`; a guard test keeps Craft's `AudioPlayer` construction confined to that controller.
- **Voice** control (an `EnjoyCard` with an `EnjoyPressable` disclosure row showing the current voice label; expandable to full `VoicePicker` — changing voice re-synthesizes)
- **Unsaved hint** — when `hasUnsavedPreview` is true, an inline callout (`craftAudioUnsavedHint`) reminds the learner that TTS bytes are in memory only until a save CTA runs
- Two save CTAs (labels make persistence explicit):
  - **Save & practice** (`saveAndPractice`) — full-width `EnjoyButton.primary`; saves and navigates to the player route with the new media ID
  - **Save & say another** (`saveAndCaptureNext`) — full-width `EnjoyButton.secondary`; saves to library, shows a snackbar confirmation ("Saved to library"), then resets to the capture stage while preserving the language pair, style, and voice (remembered across sessions — see [Remembered preferences](#remembered-preferences)). This is the **rapid-capture loop** for building a personal library in quick succession.
- **Leave / mode-switch guard** — `CraftScreen` blocks system back and the mode segmented control while `hasUnsavedPreview` (or while capturing). Confirming discard (`confirmDiscardUnsavedCraftPreview`) drops the in-memory preview; cancel keeps the learner on the audio stage. Preview is never written to SQLite until `saveToLibrary` succeeds.

### Failure handling in Express stages

Every Express stage watches `state.failure` and renders a calm error card using the failure's localized `message(l10n)` with a concrete action button mapped from `failure.action`. New failure types for the voice flow:

| Failure | Trigger | Action |
|---------|---------|--------|
| `CraftAsrFailure` | ASR service error (offline, vendor down) | Retry |
| `CraftEmptyTranscriptFailure` | ASR returned a transcript shorter than `craftMinTextLength` | Retry |

Existing failures (`CraftTranslateFailure`, `CraftTtsFailure`, `CraftSaveFailure`, etc.) surface in the same way.

**Failure surface treatment**: `CraftFailureCard` is a *persistent, blocking* stage state — it owns the whole stage body and carries the action the learner must take — so it stays an in-flow card rather than becoming an `AppNotice` toast (toasts auto-dismiss in ~5s and would strand the learner with no retry affordance). It renders as an error surface: a `ShapeDecoration` + `RoundedSuperellipseBorder` panel tinted with the `sunk` / `danger` role tokens, an `EnjoyIcons.errorFill` orb in a hairline circle, and a `EnjoyButton.destructive` for the primary action — retry or open-AI-settings (`/settings/ai-providers`). It borrows the toast's semantic-glyph-plus-error-token grammar (ADR-0089 §9) without adopting its transient lifetime. Inline, non-blocking failures in the two Advanced tool panels (translate / synthesize) use the compact `CraftInlineFailure` from the same file: a `scoreBad` caption plus, when the failure names it, an open-AI-settings (`/settings/ai-providers`) ghost button. Retry and switch-to-speak failures stay caption-only because the panel's own submit button is the retry affordance.

## Advanced mode

Retained for users who already have prepared text. Uses `EnjoyPageKind.hub` (same width family as AI settings) with **stacked** `EnjoyCard` panels — Translate above Synthesize — instead of a cramped dual column. Each panel is internally grouped: an `EnjoySectionHeader` for the tool name, a hairline-bordered `CraftLangTile` / `StylePicker` / `VoicePicker` control block, then an `EnjoyButton.primary` submit.

### Translate tool (`TranslateTool`)

- **Source language** picker (from the lookup language catalog)
- **Target language** pre-filled from the learner's focus language; a ghost `EnjoyIconButton` swaps the pair
- **Style preset** selector (formal, casual, etc.) with an optional custom prompt
- **Edit / copy / re-translate** actions on the translated output
- **Same-language guard**: selecting the same source and target language surfaces a localized hint to switch to Speak directly
- Inline non-blocking failures render through the shared `CraftInlineFailure` — a `scoreBad` caption plus the action the failure names (see [Failure handling in Express stages](#failure-handling-in-express-stages))

Advanced source, translated result, and synthesis fields share the Express rewrite fields' state-to-text binding: a focused field keeps the learner's draft and caret during unrelated controller changes; after it loses focus, the latest controller value replaces the draft. Explicit Re-translate, Regenerate, and Use translated text actions release focus before applying their new values, including on touch devices where tapping a button alone does not blur a text field. A subsequent translation can therefore update a previously edited result, and loading an Advanced edit restores source and synthesis text into the visible fields. Language picker results are ignored after the Translate tool unmounts.

### Synthesize tool (`SynthesizeTool`)

- **Text** input (either the translated result or pasted learning-language text), with a ghost `EnjoyIconButton` paste affordance
- **Target language** (pre-filled) shown as a mono code in a `CraftLangTile` with a chevron affordance
- **Voice picker** — engine-aware: Azure Neural voices per language, OpenAI speech names, or no choice at all on the local SAPI engine (see [Voice picker](#voice-picker-engine-aware))
- **Preview** to hear a sample before saving — the shared `CraftPreviewPlayer` (play/pause + seek bar), identical to the Express audio stage
- **Save** generates the audio file and inserts the media row

### Voice picker (engine-aware)

Craft offers **only the voices the TTS engine that will actually run synthesis accepts**, resolved from the same speech BYOK config `resolveTtsCapability` reads (`craftVoiceCatalogProvider`, `lib/features/craft/application/craft_voice_provider.dart` → `CraftVoiceCatalog`, `lib/features/craft/domain/craft_voice.dart`):

| Effective engine | Config | Voice control |
|------------------|--------|---------------|
| `CraftTtsEngine.localSystem` | no speech BYOK config → `LocalTtsCapability` (Windows SAPI) | **No dropdown.** The `VoicePicker` row renders a plain, non-interactive state (`settingsAiEngineLocal`, "Local (default)"); the Audio-stage chip loses its disclosure chevron. `TtsRequest.voice` is sent as `null` and nothing is persisted — the engine picks the first installed system voice whose culture matches the request language |
| `CraftTtsEngine.azureNeural` | `SpeechByokKind.azureSpeech` → `ByokTtsAzureCapability` | Azure Neural voices filtered by base language (`voicesForLanguage`), default = first female voice (`defaultVoiceForLanguage`) |
| `CraftTtsEngine.openAiSpeech` | `SpeechByokKind.openAiCompatible` → `ByokTtsOpenAiCapability` | The six OpenAI `/audio/speech` voice names — `alloy`, `echo`, `fable`, `onyx`, `nova`, `shimmer` (`kOpenAiSpeechVoices`); default `alloy` |

Why: the Azure catalog used to be offered unconditionally, which was a fake control on two of the three engines — the local SAPI path ignores `voice` entirely, and an OpenAI-compatible endpoint rejects Azure ids (`en-US-JennyNeural`). A remembered pick from another engine is therefore *replaced* by the current engine's default rather than forwarded (`CraftVoiceCatalog.effectiveVoice`), and a pick the engine does not know is never stored (`CraftVoiceCatalog.acceptsVoice` in `CraftController.setSelectedVoice`). `CraftPreferences.voices` still validates against every catalog (`isKnownCraftVoiceId`) so a pick survives an engine switch and a late AI-config hydration; the *state* selection, the synthesis request, and the saved `Audios.voice` all use the engine-resolved id, so a local-SAPI item stores `voice = null` instead of a voice that never spoke.

`voiceDisplayLabel` / `craftVoiceLabelFor` label ids from **both** catalogs, because a library item remembers the engine that produced it.

The `kAzureVoices` catalog itself is unchanged and still lists the Azure Neural voices per language (en 4+, zh 4+, ja 3+, ko 2+, es/fr/de/it 2 each, pt/ru 2 each) — it is simply gated behind the Azure engine.

### Text length gates

`craftMinTextLength` (10, post-normalization) gates the Craft actions: Translate and Synthesize in Advanced mode, Regenerate in the Express rewrite stage. The gates are evaluated by `meetsCraftMinTextLength` (`lib/features/craft/domain/craft_request.dart`), an allocation-free scan that never materializes the normalized string, so a rebuild on every keystroke does not re-run the whitespace collapse over the whole transcript. The same scan backs `collapsedLength`, which decides `CraftJobState.isRawTranscriptDirty` before falling back to a full comparison.

The scans must stay exactly equivalent to `normalizeCraftText` (which delegates to `collapseWhitespace`: collapse whitespace runs to single spaces, then trim). The two differ on one code unit — U+0085 NEL is trimmed at the edges but is not collapsed — so the scan keeps a separate whitespace-run set and trim set, and the equivalence is pinned by the differential test (`test/features/craft/domain/craft_text_gate_perf_test.dart`) rather than by reading the scan.

## Provider / capability routing

| Action | Capability routing |
|--------|--------------------|
| Translate | `chatServiceProvider` → BYOK LLM (OpenAI / Anthropic / Google-compatible) |
| Synthesize | `ttsServiceProvider` → managed local TTS (Windows SAPI, zero-config default) or BYOK TTS (OpenAI-compatible `/audio/speech` or Azure Speech subscription key) |

**TTS wiring** (`lib/features/craft/data/craft_tts_service_synthesizer.dart`): the synthesizer wraps `TtsService` → `ttsCapabilityProvider`, which resolves per the speech BYOK config:

1. Unconfigured → `LocalTtsCapability` — Windows SAPI synthesis via PowerShell, zero-config; produces WAV bytes but no word boundaries. `TtsRequest.voice` is ignored by the capability (it selects an installed voice by language), so Craft sends `null` (see [Voice picker](#voice-picker-engine-aware)).
2. OpenAI-compatible BYOK → `ByokTtsOpenAiCapability` (`/audio/speech`), which posts the request `voice` or falls back to `alloy`.
3. Azure Speech BYOK → `ByokTtsAzureCapability` → `AzureSpeech.instance.synthesize(text, voice, locale)` through the native plugin ([`packages/azure_speech`](../../packages/azure_speech/)) — WAV bytes plus `wordBoundary` events. The request `voice` wins, else `SpeechByokConfig.model`.

`craftVoiceCatalogProvider` mirrors this resolution for the UI layer: `configs.tts.speechByok == null` → local, `azureSpeech` → Azure Neural, `openAiCompatible` → OpenAI speech. Because it `watch`es `aiModalityConfigsProvider`, changing the engine in Settings → AI immediately changes the Craft dropdown; because the controller *reads* it at call time, the same change applies to the very next synthesis without restarting Craft.

## Text rewrite (what Craft actually asks the LLM to do)

Craft's "translation" is an **LLM rewrite**, not a translation endpoint. There is no `/translations` worker call anywhere in the path.

| Concern | Detail |
|---------|--------|
| Provider | `CraftTranslationServiceTranslator` (`lib/features/craft/data/craft_translation_service_translator.dart`) → `ChatService.complete` (`lib/features/ai/application/ai_services.dart`) → `llmCapabilityProvider` → `ByokLlmCapability` (`lib/features/ai/data/byok/byok_llm_capability.dart`) over an OpenAI-compatible `POST /chat/completions` (ai_sdk_dart), Anthropic, or Google endpoint |
| Local default | `kLocalLlmBaseUrl = 'http://127.0.0.1:8760/v1'` + `kLocalLlmModelId = 'translategemma-4b-it-Q4_K_M'` (`lib/features/local_components/data/managed_llama_server.dart`), selected via `CloudLlmConfigActions.useLocal()`; `isLocalLlmEndpoint()` swaps in `kLocalLlmReceiveTimeout` (3 min, first call loads a 2.6 GB GGUF) and `ensureLocalLlmServer()` spawns `llama-server` hidden (`--no-jinja`) on demand |
| Roles | Two messages only: `role: system` = the style prompt below, `role: user` = the learner's text verbatim (`ChatMessage.roleSystem` / `roleUser` in `craft_translation_service_translator.dart`). No assistant turn, no few-shot examples, no history. `ByokLlmCapability._run` then calls `generateText(system: …)` with `maxOutputTokens: 2048`, `temperature: 0.7`, and returns `result.text.trim()` |
| Auto style (Express default) | `_autoStylePrompt(source, target)` — "You are a language partner… Read what they said, understand their real meaning and the way they naturally express themselves (their personal style, register, tone). Then rewrite it in $target the way they would actually say it if they were a fluent $target speaker — idiomatic, natural spoken form. Preserve their intent and personality. Do NOT translate literally or robotically. Reply with only the rewritten text…" This is a **rewrite**, deliberately not a translation |
| Other styles | Literal / Natural / Casual / Formal / Simplified / Detailed — all **translation** prompts: `'You are a professional translator. Translate from $source to $target. ${style.promptSuffix} Reply with only the translated text — no quotes, labels, or explanation.'` The suffixes live in `TranslationStyle.promptSuffix` (`lib/features/craft/domain/translation_style.dart`) |
| Custom style | `'$customPrompt\n\nTranslate from $source to $target. Reply with only the translated text.'` — the learner's prompt first, the target-language contract appended. Blank custom prompt falls back to the natural translation prompt |
| Language codes | `workerLanguageBase()` reduces `en-US` → `en` in the prompt |
| Triggers | Express `transcribeAndRewrite()` / `regenerate()` (`craft_capture_stage.dart`) and Advanced `translate()` (`craft_translate_stage.dart`), all through `runCraftAiCall` |
| Not the same path | `ByokTranslationCapability` (`lib/features/ai/data/byok/byok_translation_capability.dart`, `buildTranslationSystemPrompt` in `lib/features/ai/domain/prompts/translation_prompt.dart`) is the transcript/player translator — Craft does **not** use it, precisely so learners keep the style control |

## Word-segmented transcript

After synthesis, `wordBoundary` events from the Azure Speech SDK produce time-aligned `startMs` / `durationMs` segments. The word segmenter (`lib/features/craft/domain/word_boundary_segmenter.dart`) groups words into **shadow-friendly lines** sized for shadow-reading practice (target 1.5–6 s spoken duration, hard cap 7 s). Break points follow a priority order: sentence-ending punctuation → clause punctuation (commas, semicolons, colons, em-dashes, CJK `、，；：`) → largest inter-word silence gap → duration cap. CJK text (zh/ja/ko, detected via the synth language) breaks by punctuation + duration only, never by word count, and joins segment text spacelessly.

**All platforms with word boundaries**: Android, Windows, iOS, and macOS all capture Azure `WordBoundary` events and feed them through the same shadow-friendly segmenter. The iOS/macOS native plugin (`packages/azure_speech/`) registers `addSynthesisWordBoundaryEventHandler` before synthesis; note that the Azure Speech ObjC binding reports `duration` in seconds (converted to ticks at the native layer) and the `boundaryType` enum has a `Word`/`Punctuation` collision, so punctuation tokens are classified by text on the Dart side.

**Solid timings only (ADR-0063)**: Craft writes a primary AI transcript (`source: 'ai'`) only when word boundaries are non-empty **and** the segmenter produces ≥1 non-empty line after punctuation merge. When word boundaries are missing (OpenAI-compatible BYOK TTS, the zero-config local SAPI path, or any vendor without boundary events), no transcript is saved — `primaryTimelineJson: null` is passed on import/update, which omits or deletes transcript rows. The audio file still saves successfully.

**Always-on nested word/phone spans (ADR-0073 / ADR-0076)**: every real (non-dedupe) Craft save attempts on-device `alignSegments` and may attach nested `timeline` / `phones` onto those same spec 030 lines. Blank 030 JSON, a dedupe hit, PCM extract failure, or alignment failure persist today’s line-only (or blank) transcript — never a blocking save error, never an invented cue list. Learners still hear the Azure/Craft WAV; the spoken alignment reference is not played. Karaoke / IPA display are opt-in player transcript controls (ADR-0076).

The save hook runs the shared alignment pipeline ([`align_lines_to_pcm.dart`](../../lib/data/subtitle/align_lines_to_pcm.dart)) that the on-demand transcript enrich also runs: decode 16 kHz mono PCM → align one segment per line → attach the word/phone spans back onto the lines → validate the line count. Craft **fails closed** on that pipeline's outcome (today's line-only transcript survives); the CC-sheet enrich reports a typed reason instead. The pipeline is shared so the alignment contract cannot drift between the two callers.

- Items with a blank transcript open in the player with an empty transcript panel and a clear **Generate** affordance, allowing the learner to create cues via the existing player ASR flow (`launchAsrGeneration`) at any time.
- No auto-STT runs on Craft save — the learner initiates ASR explicitly.
- The `TranscriptTimestampEstimator` (duration-based proportional estimate) is no longer used on Craft save; the segmenter exclusively consumes live Azure word boundaries.

## Output schema

| Field | Value |
|-------|-------|
| `Audios.provider` | `'craft'` |
| `Audios.source` | `'craft-express'` (Express mode), `'craft-translate'` (Advanced translate mode), or `'craft-direct'` (Advanced speak directly) |
| `Audios.sourceText` | Original text (retained for re-generation). In Express mode this is the raw ASR transcript; in Advanced translate mode it is the source text; in speak directly it is empty. |
| Audio file | WAV in app audio directory |
| Transcript | One track (`source = 'ai'`) with word-boundary-segmented lines when solid timings are available; omitted (`null`) otherwise (see ADR-0063). When alignment succeeds on save, those lines may also store nested word/phone spans (ADR-0073 / ADR-0076). Secondary source-text track in translate mode. Blank-transcript items show an ASR Generate affordance in the player. |

### Deduplication

`SHA-256(sourceFlag | learningLanguage | normalizedText)`. Re-pasting identical text returns the existing media id without making any AI calls. `normalizedText` strips whitespace differences so copy-paste variation does not defeat dedup. Express items use `sourceFlag = 'craft-express'`, so they dedupe independently from Advanced-mode items with the same text.

## Library surface

- **Craft badge**: Library tiles show a Craft indicator for items where `Audios.provider == 'craft'`.
- **`deleteMedia` cleanup**: Deleting a Craft media item removes the audio file and transcript rows.
- **Blank transcript**: Items where TTS synthesis did not produce reliable word boundaries open with an empty transcript panel and an ASR **Generate** affordance (ADR-0063). Learners can generate cues later via the player ASR flow.

## Failure handling

All failures go through the `CraftFailure` sealed hierarchy (`lib/features/craft/domain/craft_failure.dart`):

| Failure | Trigger | Action |
|---------|---------|--------|
| `CraftTranslateFailure` | Translation API error | Retry |
| `CraftTtsFailure` | TTS synthesis error | Retry or open AI settings |
| `CraftSaveFailure` | File write or DB insert error | Retry |
| `CraftOfflineFailure` | No network | Retry when online |
| `CraftSameLanguageFailure` | Source and target language match | Switch to Speak directly |
| `CraftVendorUnsupportedLanguageFailure` | Vendor doesn't support the language | Retry (change language) |
| `CraftAsrFailure` | ASR service error (Express mode only) | Retry |
| `CraftEmptyTranscriptFailure` | ASR transcript shorter than `craftMinTextLength` (Express mode only) | Retry |

**All-or-nothing write**: Translation, synthesis, and save run in a single try block. If any stage fails, no repository write happens — no orphan transcript rows or audio files.

**One AI-call runner**: the translate, rewrite, and ASR stages all run through `runCraftAiCall` ([`lib/features/craft/application/craft_controller_core.dart`](../../lib/features/craft/application/craft_controller_core.dart)), which wraps the cross-feature `runAiCall` ([`lib/features/ai/application/ai_call_runner.dart`](../../lib/features/ai/application/ai_call_runner.dart)) — the shared try / generic arms every AI surface maps through. A generic error becomes the stage's own failure (`CraftTranslateFailure` for translate and rewrite, `CraftAsrFailure` for ASR). Each caller keeps its own log wording through the `logLabel` / `surface` pair (`craft.translate` / "Translate", `craft.rewrite` / "Rewrite", `craft.asr` / "ASR") and its own success patch, so a new busy flag or failure kind lands in one place.

## v1 limits and out-of-scope

| Constraint | Detail |
|------------|--------|
| Text length | 5 000 characters (truncated with ellipsis) |
| Voice picker | Only the effective engine's real choices — Azure Neural voices (Azure Speech), the six OpenAI `/audio/speech` names (OpenAI-compatible), or a non-interactive "local" state (zero-config Windows SAPI, which picks an installed system voice by language and ignores any id) |
| Output format | Audio-only (no video generation) |
| Per-call voice | The engine-resolved id is sent per call and saved as `Audios.voice`; `null` on the local SAPI engine |
| Offline | Translation / synthesis need a configured endpoint — BYOK (or, for TTS, the local Windows SAPI engine) |
| Transcript (no word boundaries) | OpenAI-compatible BYOK TTS and the local SAPI path do not produce Azure word boundaries — Craft items from those paths open without a timed transcript. Use the player ASR flow to generate cues. |

## Responsive layout

The Craft screen adapts to phone, tablet, and desktop widths (see [ADR-0055](../decisions/0055-adaptive-page-layout-system.md)):

- **Express mode** uses `EnjoyPageKind.form` — a centered single column with adaptive gutters (no per-screen max widths)
- **Advanced mode** uses `pageGutterOf` for full-bleed gutters
- **AdvancedTools** uses a `LayoutBuilder` with a 600px breakpoint: side-by-side `Row` (TranslateTool left, SynthesizeTool right) on wide screens, stacked `Column` on narrow screens

No `isWide` width calculations or ad-hoc max widths live in Craft widgets — all spacing flows from the layout-token system.

## Architecture map

| Layer | Key files |
|-------|----------|
| **Domain** | `craft_mode.dart`, `craft_screen_mode.dart`, `craft_stage.dart`, `craft_transcriber.dart`, `craft_failure.dart`, `craft_request.dart`, `craft_job_state.dart`, `craft_job_status.dart`, `craft_preferences.dart`, `craft_translator.dart`, `craft_synthesizer.dart`, `craft_voice.dart` (`CraftTtsEngine`, `CraftVoiceCatalog`, `kOpenAiSpeechVoices`, `craftVoiceLabelFor`), `azure_voice.dart` (Azure Neural catalog), `translation_style.dart`, `word_boundary_segmenter.dart`, `transcript_timestamp_estimator.dart`, `wav_duration.dart` |
| **Application** | `craft_controller.dart` (+ `craft_controller_core.dart`, `craft_translate_stage.dart`, `craft_synthesize_stage.dart`, `craft_capture_stage.dart`, `craft_library_stage.dart`, `craft_service_providers.dart`, `craft_voice_provider.dart` — `craftVoiceCatalogProvider` / `craftTtsEngineFor`), `craft_preview_controller.dart`, `craft_preferences_provider.dart`, `craft_history_provider.dart` |
| **Data** | `craft_translation_service_translator.dart`, `craft_tts_service_synthesizer.dart`, `craft_asr_service_transcriber.dart` |
| **Presentation** | `craft_screen.dart`, `craft_history_screen.dart`, `express_flow.dart`, `capture_stage.dart` (+ `capture_stage_idle_view.dart`, `capture_stage_recording_view.dart`, `capture_stage_text_fallback.dart`), `rewrite_stage.dart`, `audio_stage.dart` (+ `audio_stage_script_block.dart`, `audio_stage_preview_player.dart`, `audio_stage_voice_chip.dart`, `audio_stage_actions.dart`), `widgets/craft_preview_player.dart`, `advanced_tools.dart`, `translate_tool.dart`, `synthesize_tool.dart`, `voice_picker.dart`, `style_picker.dart` |
| **Integration** | `LibraryRepository.importCraftedFromText()`, `getCraftEditSource()`, `updateCraftedFromText()` (library data layer); `CraftEditSource` (library domain layer) |
| **AI wiring** | `ChatService` / `TtsService` / `AsrService` providers (BYOK / local capability routing — see [`ai.md`](ai.md)) |
| **Native plugin** | [`packages/azure_speech`](../../packages/azure_speech/) (synthesize, word boundary events) |

`CraftController` is assembled from one mixin per pipeline so no single file owns the whole Craft surface: `CraftControllerCore` (hydration latch, language/voice helpers, the shared `runCraftAiCall` runner), `CraftTranslateMixin` (text inputs + translation), `CraftSynthesizeMixin` (voice inputs + TTS + audio handoff), `CraftCaptureMixin` (capture, ASR, rewrite), and `CraftLibraryMixin` (save, dedup, edit restore). The three service providers live in `craft_service_providers.dart` and are re-exported by `craft_controller.dart`, so the public import surface (`CraftController`, `craftControllerProvider`, `craftSynthesizerProvider`, `craftTranslatorProvider`, `craftTranscriberProvider`) is unchanged.

## Test pointers

- Unit tests: `test/features/craft/` — covers `CraftFailure` messages, `WordBoundarySegmenter` grouping, dedup hashing, `TranscriptTimestampEstimator` (retained for legacy non-Craft uses), Auto-style prompt, Express capture/rewrite/save/reset flow, ASR + empty-transcript failure mapping, `loadForEdit` mode inference + editing save path (`craft_controller_test.dart`), engine-aware voice resolution — local engine sends/stores no voice, Azure and OpenAI ids stay in their own engine (`craft_voice_test.dart` + the `engine-aware voice` group in `craft_controller_test.dart`), `craftHistoryProvider` filter/sort (`craft_history_provider_test.dart`), and the differential equivalence of the text-length gate scans against `normalizeCraftText` (`craft_text_gate_perf_test.dart`).
- Widget tests: `test/features/craft/` — covers CraftScreen mode toggle, CaptureStage idle state, RewriteStage editable target + actions, AudioStage preview + actions, AdvancedTools responsive layout, TranslateTool / SynthesizeTool, and the voice picker per engine (`voice_picker_test.dart` — local hides the dropdown, Azure offers language-filtered voices, OpenAI offers the six names; `audio_stage_test.dart` — the local-engine chip drops its disclosure chevron).
- Repository tests: `test/features/craft/data/craft_library_repository_test.dart` — `getCraftEditSource` timeline reconstruction, `updateCraftedFromText` same-id update + stale-file cleanup.
- Home / hotkey tests: `test/features/library/home_screen_test.dart` (Craft header action navigation), `test/features/hotkeys/global_craft_hotkey_test.dart` (hotkey registration).
- Integration test surface: Craft import flow is exercised in the import-chooser integration test suite.

## Related

- [ADR-0081: Crafted Audio Cloud Sync](../decisions/0081-crafted-audio-cloud-sync.md) — historical; superseded by [ADR-0107](../decisions/0107-local-only-no-account-spine.md) (crafted audio stays local)
- [ADR-0061: Craft first-class Home entry, history, edit](../decisions/0061-craft-first-class-history.md)
- [ADR-0062: Remove Craft history record keeps practice audio](../decisions/0062-craft-history-remove-keeps-audio.md)
- [ADR-0060: Craft Voice-Express dual-mode redesign](../decisions/0060-craft-voice-express-dual-mode.md)
- [ADR-0043: Craft from Text Import](../decisions/0043-craft-from-text-import.md)
- [ADR-0063: Craft blank transcript without solid timings](../decisions/0063-craft-blank-transcript-without-solid-timings.md)
- [ADR-0055: Adaptive page layout system](../decisions/0055-adaptive-page-layout-system.md)
- [ADR-0014: AI Capabilities Layer](../decisions/0014-ai-capabilities-layer.md)
- [ADR-0033: BYOK AI Provider Settings](../decisions/0033-byok-ai-provider-settings.md)
- [AI capabilities](ai.md)
- [Library](library.md)
- [Transcript](transcript.md)
- [Settings](settings.md)
- [Spec 010: Craft from Text](../../specs/010-craft-from-text/)
- [Spec 011: Craft Studio Redesign](../../specs/011-craft-studio-redesign/)
- [Spec 028: Craft Voice-Express](../../specs/028-craft-voice-express/)
