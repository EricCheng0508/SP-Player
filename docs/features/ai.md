# AI capabilities (local-first + user endpoints)

SP Player has no Enjoy account, credits or cloud AI service. The upstream worker AI routes were retired by [ADR-0107](../decisions/0107-local-only-no-account-spine.md). AI services resolve local defaults or the user's explicitly saved endpoint; they do not silently switch providers.

## Current routing

| Feature | Default implementation | Entry |
|---|---|---|
| Offline subtitle generation and voice dictation | faster-whisper `large-v3-turbo`, managed local transcription service | `asrServiceProvider` / `LocalSubgenAsrCapability` |
| Live captions | Qwen3-ASR **1.7B**, bundled native streaming sidecar | `QwenLiveAsr` |
| Local reading assessment | Qwen3-ASR + ForcedAligner-Ultra, recognized-word alignment and pause statistics | `LocalAssessmentCapability` |
| Translation | llama.cpp + TranslateGemma 4B Q4_K_M when managed local is selected; otherwise the saved LLM | `translationServiceProvider` |
| Dictionary, contextual explanation, line explanation and Craft rewriting | Current LLM configuration; not a separate automatically selected model | LLM-backed capabilities |
| Text-to-speech | Windows SAPI when no speech configuration is present | `LocalTtsCapability` |
| Word pronunciation | Youdao online audio, cached locally | `PronounceService` |

Local reading assessment measures recognized-text agreement, omissions, insertions and pauses. It is **not phoneme-level pronunciation diagnosis**, and its Azure-shaped JSON is a compatibility/storage format, not proof that Azure was called. Azure speech configuration UI has been removed. The adapter, result types and legacy configuration branch remain readable for existing installations; this does not restore an Azure option or erase stored results/keys.

TranslateGemma is specialized for translation. Its reuse for dictionary JSON or general explanations is an existing limitation, not a validated guarantee of instruction-following quality. No replacement model or new translation pipeline is introduced here. Word pronunciation remains an online operation even when recognition and translation are local.

## Settings and components

Settings embeds `AiEnginesBody`; the standalone `/settings/ai-providers` route uses the same body. Local is on the left and Cloud on the right. Opening settings does not activate a new provider or wipe a key. The translation panel uses its natural content height, not a 172 px nested scroll box.

Dependencies are explained by feature: Whisper for offline subtitles/dictation; Qwen ASR for live captions; Qwen ASR plus Ultra for local assessment. Qwen's bundled executable is not a runtime ZIP download. Optional unpublished components are marked unavailable, not advertised as immediately installable. Component state subscriptions select only the displayed components so an unrelated download tick does not rebuild the section.

## Cloud profiles and protocol

A cloud profile carries endpoint, model and explicit API specification. OpenAI-, Anthropic- and Google-compatible requests use their matching adapters. Preset shortcuts and the existing advanced form share one model/endpoint source. A custom proxy's protocol can be chosen explicitly; its domain or model name is not used to guess a protocol.

Older untyped profiles retain the active same-endpoint protocol when one exists; otherwise their historical OpenAI-compatible behavior remains. Reading an old profile does not bulk-migrate it or replace a user's proxy protocol. Editing/saving records an explicit protocol.

Model discovery follows the selected API specification, rather than assuming every provider implements OpenAI `/models`. Requests remain subject to endpoint/key ownership checks, stale-result cancellation and localized errors. Tests mock discovery requests and do not use real credentials or paid endpoints.

The picker and outer card share `cloudLlmConfigStateProvider`. It awaits hydration and observes the actual LLM config, saved bookmarks and readable modality secret. **Configured means locally valid parameters and a readable non-empty key, not a successful connection or quality test.** Loading is distinct from unconfigured.

Profiles are bookmarks, not independent credential slots. The shared LLM secret cannot silently be sent to a newly selected endpoint. Same-endpoint edits may reuse its key; another endpoint requires re-entry. Deleting a bookmark leaves active configuration and its secret unchanged. Switching to managed local preserves the last cloud association and key; a placeholder local secret is stored only when no key exists.

Only the managed `http://127.0.0.1:8760/v1` endpoint is the bundled local translation service. A user endpoint such as `127.0.0.1:3425/v1` is a separate BYOK endpoint and is normalized to HTTP when needed. HTTP/private endpoints remain supported for local proxies.

## Persistence and errors

- Config goes through Drift `AiModalityConfigRepository`, key `ai.modality_configs_v1`.
- Secrets go through `ByokSecretStore` / secure storage, never into profile JSON, logs or docs.
- Serialized repository writes preserve other modalities and validate before writing.
- Feature code calls `*ServiceProvider`; HTTP vendor selection stays in the capability layer.
- `guardAiCall` maps 401 to rejected credentials, 402 to provider billing failure, and other API errors to `NetworkFailure`. There is no account refresh or Enjoy fallback.
- `runAiCall` handles feature-side errors and busy-state cleanup. Diagnostic playground output can include technical errors, but normal settings/state messages use localizations.

## Live translation presentation

The translation switch is an intention, not readiness. Status distinguishes disabled, initialization, missing/invalid configuration, configured local/remote provider, translating and failed requests. The latency copy is an explicit estimate dependent on hardware/provider, not a measured live metric.

The status bar wraps logical groups for narrow windows and larger text. Batch replies map exact numbered identifiers to input lines; reordered valid identifiers are accepted, but missing, duplicate, unexpected or empty entries and extra prose are rejected before any positional assignment. Invalid batches fall back to individual requests. No failed mapping is treated as successfully translated text.

## Verification

Regression coverage lives under `test/features/ai/` and `test/features/live_captions/`: profile serialization/activation, protocol-specific mocked requests, endpoint/key ownership, settings reachability/subscription isolation, batch mapping, and status/narrow-layout states. Compile, full test and Windows Release results belong in the implementation record; tests are not evidence of real model accuracy or latency.
