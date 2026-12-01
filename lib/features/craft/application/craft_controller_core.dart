/// Shared core of the Craft controller stages: the preference-hydration
/// latch plus the language, voice, and TTS-failure helpers every stage reuses.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';

import 'package:enjoy_player/data/api/api_exception.dart';
import 'package:enjoy_player/features/ai/application/ai_call_runner.dart';
import 'package:enjoy_player/features/ai/domain/byok_not_configured_failure.dart';
import 'package:enjoy_player/features/craft/application/craft_preferences_provider.dart';
import 'package:enjoy_player/features/craft/application/craft_voice_provider.dart';
import 'package:enjoy_player/features/craft/domain/craft_failure.dart';
import 'package:enjoy_player/features/craft/domain/craft_job_state.dart';
import 'package:enjoy_player/features/craft/domain/craft_voice.dart';

/// Hydration latch and the shared language / voice helpers every Craft
/// stage mixin builds on.
mixin CraftControllerCore on Notifier<CraftJobState> {
  /// Set by every user-intent setter so a late preference hydration never
  /// clobbers choices the user already made this session.
  @protected
  bool prefsHydrationMutated = false;

  @protected
  String baseLanguage(String tag) => tag.split('-').first.toLowerCase();

  @protected
  bool sameBaseLanguage(String a, String b) =>
      baseLanguage(a) == baseLanguage(b);

  /// The voice catalog for the TTS engine that will actually synthesize.
  /// Read (not watched) — controller methods resolve the voice at the moment
  /// they call the engine, so a Settings change takes effect on the next call.
  @protected
  CraftVoiceCatalog get voiceCatalog => ref.read(craftVoiceCatalogProvider);

  /// The voice id that synthesis must receive for [language].
  ///
  /// Null when the effective engine picks its own voice (local Windows SAPI);
  /// a remembered pick the engine cannot honour is replaced by its default
  /// rather than forwarded — see [CraftVoiceCatalog.effectiveVoice].
  @protected
  String? effectiveVoiceFor(String language) => voiceCatalog.effectiveVoice(
    language: language,
    selected: state.selectedVoice,
  );

  /// Keep [current] when the effective engine still offers it for [language];
  /// otherwise fall back to the remembered pick for that language, then the
  /// engine default.
  ///
  /// Returns null when the engine has no voice choice at all, so Craft never
  /// records or sends an id the engine ignores.
  @protected
  String? voiceMatchingLanguage(String language, String? current) {
    final catalog = voiceCatalog;
    if (!catalog.supportsVoiceSelection) return null;
    if (catalog.isSelectable(current, language)) return current;
    final base = baseLanguage(language);
    final remembered = ref.read(craftPreferencesCtrlProvider).voices[base];
    if (catalog.isSelectable(remembered, language)) return remembered;
    return catalog.defaultVoiceFor(language);
  }

  @protected
  CraftFailure mapTtsFailure(Object error) {
    if (error is ByokNotConfiguredFailure) {
      return const CraftTtsFailure(action: CraftFailureAction.openAiSettings);
    }
    if (error is ApiException && error.statusCode == 401) {
      return const CraftTtsFailure(action: CraftFailureAction.openAiSettings);
    }
    return const CraftTtsFailure();
  }

  /// Runs one Craft AI call and maps its failure modes in a single place.
  ///
  /// [logLabel] names the logger and [surface] names the operation in the
  /// warning text, so each caller keeps its own log wording. [call] performs
  /// the request, [onSuccess] patches the state after a successful call, and
  /// [genericFailure] builds the failure for any error. [clearTranslating]
  /// and [clearTranscribing] name the busy flags the failure arm resets.
  ///
  /// Returns the call result, or null when the call failed.
  @protected
  Future<T?> runCraftAiCall<T>({
    required String logLabel,
    required String surface,
    required Future<T> Function() call,
    required CraftFailure Function() genericFailure,
    CraftJobState Function(T result)? onSuccess,
    bool clearTranslating = true,
    bool clearTranscribing = false,
  }) {
    return runAiCall<T>(
      logLabel: logLabel,
      surface: surface,
      call: call,
      onSuccess: onSuccess == null
          ? null
          : (result) {
              state = onSuccess(result);
            },
      onGeneric: (e, st) {
        state = state.copyWith(
          isTranslating: clearTranslating ? false : null,
          isTranscribing: clearTranscribing ? false : null,
          failure: genericFailure(),
        );
        return null;
      },
    );
  }
}
