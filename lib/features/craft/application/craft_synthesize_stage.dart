/// Synthesize stage of the Craft controller: the speech inputs, the TTS
/// pipeline, and the audio handoff that turns a translation into a preview.
library;

import 'dart:async';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/features/craft/application/craft_controller_core.dart';
import 'package:enjoy_player/features/craft/application/craft_preferences_provider.dart';
import 'package:enjoy_player/features/craft/application/craft_service_providers.dart';
import 'package:enjoy_player/features/craft/domain/craft_job_state.dart';
import 'package:enjoy_player/features/craft/domain/craft_request.dart';
import 'package:enjoy_player/features/craft/domain/craft_stage.dart';

/// Voice inputs, the TTS pipeline, and the audio handoff.
mixin CraftSynthesizeMixin on CraftControllerCore {
  void setSynthText(String text) {
    state = state.copyWith(synthText: text, clearFailure: true);
  }

  void setSynthLanguage(String lang) {
    prefsHydrationMutated = true;
    state = state.copyWith(
      synthLanguage: lang,
      selectedVoice: voiceMatchingLanguage(lang, state.selectedVoice),
      clearPreview: true,
      clearFailure: true,
    );
  }

  /// Selects a voice, remembering it under [forLanguage]'s base code so the
  /// pick survives sessions. Defaults to [CraftJobState.synthLanguage]; the
  /// RewriteStage picker passes [CraftJobState.targetLanguage] explicitly
  /// because synthLanguage may still be stale there.
  ///
  /// A pick the effective engine cannot honour (an Azure id while the local
  /// SAPI engine or an OpenAI-compatible endpoint is configured) is dropped
  /// instead of stored, so Craft never shows or records a voice that will not
  /// speak. Returns nothing to pick when the engine has no choice at all.
  void setSelectedVoice(String? voice, {String? forLanguage}) {
    prefsHydrationMutated = true;
    final language = forLanguage ?? state.synthLanguage;
    final catalog = voiceCatalog;
    final resolved = catalog.acceptsVoice(voice) ? voice : null;
    state = state.copyWith(
      selectedVoice: resolved,
      clearSelectedVoice: resolved == null,
      clearPreview: true,
    );
    if (!catalog.supportsVoiceSelection) return;
    unawaited(
      ref
          .read(craftPreferencesCtrlProvider.notifier)
          .setVoice(baseLanguage(language), resolved),
    );
  }

  Future<void> synthesize() async {
    final normalized = normalizeCraftText(state.synthText);
    if (normalized.length < craftMinTextLength) return;

    state = state.copyWith(
      isSynthesizing: true,
      clearFailure: true,
      clearPreview: true,
    );

    try {
      final synthesizer = ref.read(craftSynthesizerProvider);
      // Resolve at call time: the engine (and therefore which ids it honours)
      // comes from the AI config, so a Settings change applies to the next run.
      final result = await synthesizer.synthesize(
        text: normalized,
        language: state.synthLanguage,
        voice: effectiveVoiceFor(state.synthLanguage),
      );
      state = state.copyWith(
        previewAudioBytes: result.audioBytes,
        previewFormat: result.format,
        previewWordBoundaries: result.wordBoundaries,
        isSynthesizing: false,
      );
    } catch (e, st) {
      logNamed('craft.synthesize').warning('Synthesize failed: $e', e, st);
      state = state.copyWith(isSynthesizing: false, failure: mapTtsFailure(e));
    }
  }

  /// Copy [translatedText] → [synthText] and synthesize.
  /// Auto-selects a default voice if none is set.
  Future<void> generateAudio() async {
    if (state.translatedText == null || state.translatedText!.isEmpty) return;

    final target = state.targetLanguage;

    state = state.copyWith(
      stage: CraftStage.audio,
      synthText: state.translatedText!,
      synthLanguage: target,
      selectedVoice: voiceMatchingLanguage(target, state.selectedVoice),
      clearPreview: true,
      clearFailure: true,
    );
    await synthesize();
  }
}
