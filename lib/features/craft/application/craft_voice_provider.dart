/// Resolves which TTS engine Craft will actually use, so the voice UI can offer
/// only the choices that engine accepts.
///
/// The mapping mirrors `resolveTtsCapability` in
/// `lib/features/ai/application/ai_capability_providers.dart`: with no speech
/// BYOK config the local Windows SAPI capability runs, otherwise the configured
/// speech kind decides.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/features/ai/application/ai_capability_providers.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/speech_byok_kind.dart';
import 'package:enjoy_player/features/craft/domain/craft_voice.dart';

/// Engine that [config] resolves to. Null config = the zero-config local path.
CraftTtsEngine craftTtsEngineFor(SpeechByokConfig? config) =>
    switch (config?.kind) {
      null => CraftTtsEngine.localSystem,
      SpeechByokKind.azureSpeech => CraftTtsEngine.azureNeural,
      SpeechByokKind.openAiCompatible => CraftTtsEngine.openAiSpeech,
    };

/// The voice catalog for the effective TTS engine.
///
/// Rebuilds when the AI modality config changes, so switching engines in
/// Settings → AI immediately changes what Craft offers.
final craftVoiceCatalogProvider = Provider<CraftVoiceCatalog>((ref) {
  final configs = ref.watch(aiModalityConfigsProvider);
  return CraftVoiceCatalog(craftTtsEngineFor(configs.tts.speechByok));
});
