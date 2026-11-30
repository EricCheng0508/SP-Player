import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';

/// Persisted 原文/双语 preference for the transcript panel rows. Independent
/// of the video caption overlay mode so each side can be controlled on its
/// own (and the overlay can be turned off entirely).
final transcriptPanelTranslationProvider =
    AsyncNotifierProvider<TranscriptPanelTranslation, bool>(
      TranscriptPanelTranslation.new,
    );

class TranscriptPanelTranslation extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    final db = settingsDatabaseFor(
      ref,
      SettingsKeys.transcriptPanelTranslation,
    );
    return db.settingsDao.readSetting(SettingsKeys.transcriptPanelTranslation);
  }

  Future<void> setVisible(bool visible) async {
    final db = ref.read(deviceGlobalAppDatabaseProvider);
    await db.settingsDao.writeSetting(
      SettingsKeys.transcriptPanelTranslation,
      visible,
    );
    state = AsyncData(visible);
  }
}

/// Live override from the transcript panel's 原文/双语 segmented control.
/// Panel-scoped only: it no longer leaks into the video caption overlay,
/// which has its own independent mode (with 关闭) in the display settings.
final subtitleTranslationOverrideProvider =
    NotifierProvider<SubtitleTranslationVisibility, bool?>(
      SubtitleTranslationVisibility.new,
    );

/// Whether the transcript panel rows show their translation column
/// (原文 vs 双语). Persisted independently of the video overlay mode.
final subtitleTranslationVisibleProvider = Provider<bool>((ref) {
  final override = ref.watch(subtitleTranslationOverrideProvider);
  final saved = ref.watch(transcriptPanelTranslationProvider).asData?.value;
  return override ?? saved ?? true;
});

/// The video caption overlay purely follows the persisted overlay mode
/// (off / original / translation / both) — panel toggles don't touch it.
CaptionOverlayMode resolvedSubtitleOverlayMode(
  CaptionOverlayMode saved,
  bool? override,
) => saved;

class SubtitleTranslationVisibility extends Notifier<bool?> {
  @override
  bool? build() {
    ref.listen(transcriptPanelTranslationProvider, (previous, next) {
      final oldMode = previous?.asData?.value;
      final newMode = next.asData?.value;
      if (oldMode != null && newMode != null && oldMode != newMode) {
        state = null;
      }
    });
    return null;
  }

  void setVisible(bool visible) => state = visible;
}
