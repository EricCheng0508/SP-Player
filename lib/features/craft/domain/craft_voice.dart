/// Which TTS engine actually synthesizes Craft audio, and the voice ids that
/// engine really accepts.
///
/// Craft used to offer the Azure Neural catalog unconditionally. That was a
/// fake control on two of the three engines: the zero-config local Windows SAPI
/// path ignores `voice` entirely (it picks an installed system voice by
/// language) and the OpenAI-compatible `/audio/speech` path rejects Azure ids.
/// [CraftVoiceCatalog] is the single source of truth for "what can the learner
/// actually pick right now", derived from the same speech BYOK config that
/// `resolveTtsCapability` reads.
library;

import 'package:flutter/foundation.dart';

import 'azure_voice.dart';

/// The TTS engine that will run a Craft synthesis.
enum CraftTtsEngine {
  /// `LocalTtsCapability` — Windows SAPI. Picks the first installed voice whose
  /// culture matches the request language; `TtsRequest.voice` is ignored.
  localSystem,

  /// `ByokTtsAzureCapability` — Azure Speech. Accepts the Azure Neural catalog
  /// ids (`en-US-JennyNeural`).
  azureNeural,

  /// `ByokTtsOpenAiCapability` — OpenAI-compatible `/audio/speech`. Accepts the
  /// OpenAI speech voice names (`alloy`, `nova`, …), not Azure ids.
  openAiSpeech,
}

/// One voice the learner can pick for the effective engine.
@immutable
class CraftVoiceOption {
  const CraftVoiceOption({required this.id, required this.label});

  /// Id sent to the engine, e.g. `'en-US-JennyNeural'` or `'alloy'`.
  final String id;

  /// Display label, e.g. `'Jenny (US, Female)'` or `'Alloy'`.
  final String label;
}

/// Voice names accepted by the OpenAI `/audio/speech` endpoint.
///
/// These are the six long-standing names supported by `tts-1` and by every
/// OpenAI-compatible speech server; the newer `gpt-4o-mini-tts`-only names are
/// deliberately omitted because self-hosted endpoints reject them.
const List<CraftVoiceOption> kOpenAiSpeechVoices = [
  CraftVoiceOption(id: 'alloy', label: 'Alloy'),
  CraftVoiceOption(id: 'echo', label: 'Echo'),
  CraftVoiceOption(id: 'fable', label: 'Fable'),
  CraftVoiceOption(id: 'onyx', label: 'Onyx'),
  CraftVoiceOption(id: 'nova', label: 'Nova'),
  CraftVoiceOption(id: 'shimmer', label: 'Shimmer'),
];

/// Voice used when the learner has not picked one on an OpenAI-compatible
/// engine — matches `ByokTtsOpenAiCapability`'s own fallback.
const String kOpenAiDefaultVoice = 'alloy';

bool isOpenAiSpeechVoice(String voiceId) =>
    kOpenAiSpeechVoices.any((v) => v.id == voiceId);

/// True when [voiceId] belongs to any Craft voice catalog (Azure Neural or
/// OpenAI speech).
///
/// Deliberately engine-agnostic: a remembered pick must survive a restart where
/// the AI config hydrates *after* Craft state, and an engine switch must not
/// silently erase the learner's choice from the persisted preferences.
bool isKnownCraftVoiceId(String voiceId) =>
    isOpenAiSpeechVoice(voiceId) || kAzureVoices.any((v) => v.id == voiceId);

/// The selectable voices for the engine that will actually run synthesis.
@immutable
class CraftVoiceCatalog {
  const CraftVoiceCatalog(this.engine);

  final CraftTtsEngine engine;

  /// Whether the learner can choose a voice at all.
  ///
  /// False only for [CraftTtsEngine.localSystem], where the engine picks a
  /// system voice by language and any id we send is discarded — so the UI must
  /// not offer a dropdown instead of pretending a choice exists.
  bool get supportsVoiceSelection => engine != CraftTtsEngine.localSystem;

  /// Voices offered for [language] (a full tag such as `'en-US'`).
  List<CraftVoiceOption> optionsFor(String language) => switch (engine) {
    CraftTtsEngine.localSystem => const [],
    CraftTtsEngine.azureNeural => [
      for (final v in voicesForLanguage(_baseLanguage(language)))
        CraftVoiceOption(id: v.id, label: v.label),
    ],
    CraftTtsEngine.openAiSpeech => kOpenAiSpeechVoices,
  };

  /// Engine default for [language], or null when nothing can be selected.
  String? defaultVoiceFor(String language) => switch (engine) {
    CraftTtsEngine.localSystem => null,
    CraftTtsEngine.azureNeural => defaultVoiceForLanguage(
      _baseLanguage(language),
    )?.id,
    CraftTtsEngine.openAiSpeech => kOpenAiDefaultVoice,
  };

  /// Whether [voiceId] is a real choice for [language] on this engine.
  bool isSelectable(String? voiceId, String language) {
    if (voiceId == null || voiceId.isEmpty) return false;
    return optionsFor(language).any((o) => o.id == voiceId);
  }

  /// Whether this engine knows [voiceId] at all, ignoring the language.
  ///
  /// Used when persisting a pick: the learner may choose a voice before the
  /// language settles, but an id belonging to a *different* engine must never
  /// be stored — that is the fake-option bug this catalog exists to prevent.
  bool acceptsVoice(String? voiceId) {
    if (voiceId == null || voiceId.isEmpty) return false;
    return switch (engine) {
      CraftTtsEngine.localSystem => false,
      CraftTtsEngine.azureNeural => kAzureVoices.any((v) => v.id == voiceId),
      CraftTtsEngine.openAiSpeech => isOpenAiSpeechVoice(voiceId),
    };
  }

  /// [selected] when this engine accepts it for [language], else the engine
  /// default (null when nothing is selectable).
  String? resolveSelection(String language, String? selected) =>
      isSelectable(selected, language) ? selected : defaultVoiceFor(language);

  /// The voice id that must be sent to synthesis for [language].
  ///
  /// Null for [CraftTtsEngine.localSystem] — the local engine selects a system
  /// voice by language, so sending an id would only record a voice that never
  /// spoke. A stale pick from another engine (an Azure id after switching to
  /// OpenAI, say) is replaced by this engine's default rather than forwarded.
  String? effectiveVoice({
    required String language,
    required String? selected,
  }) {
    if (!supportsVoiceSelection) return null;
    return resolveSelection(language, selected);
  }

  /// Display label for [voiceId] from any Craft catalog; null when empty.
  String? labelFor(String? voiceId) => craftVoiceLabelFor(voiceId);

  static String _baseLanguage(String language) =>
      language.split('-').first.toLowerCase();
}

/// Whether [voiceId] is a valid remembered pick for [baseLang] (`'en'`).
///
/// Azure Neural ids are locale-bound (`en-US-JennyNeural` belongs to `en`), so
/// a cross-language entry is corruption and is dropped. OpenAI speech names are
/// language-agnostic — the endpoint takes no locale — so any base key accepts
/// them.
bool isCraftVoiceForBaseLanguage(String baseLang, String voiceId) {
  final base = baseLang.toLowerCase();
  final azure = kAzureVoices.where((v) => v.id == voiceId).firstOrNull;
  if (azure != null) return azure.baseLang == base;
  return isOpenAiSpeechVoice(voiceId);
}

/// Display label for [voiceId] across every Craft voice catalog, falling back
/// to the id itself; null when [voiceId] is null or empty.
///
/// Engine-agnostic on purpose: a saved library item remembers the voice that
/// produced it, and that may have come from an engine other than the current
/// one.
String? craftVoiceLabelFor(String? voiceId) {
  if (voiceId == null || voiceId.isEmpty) return null;
  for (final v in kAzureVoices) {
    if (v.id == voiceId) return v.label;
  }
  for (final v in kOpenAiSpeechVoices) {
    if (v.id == voiceId) return v.label;
  }
  return voiceId;
}
