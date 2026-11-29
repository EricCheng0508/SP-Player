import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:enjoy_player/features/player/application/caption_overlay_settings.dart';

final subtitleTranslationOverrideProvider =
    NotifierProvider<SubtitleTranslationVisibility, bool?>(
      SubtitleTranslationVisibility.new,
    );
final subtitleTranslationVisibleProvider = Provider<bool>((ref) {
  final override = ref.watch(subtitleTranslationOverrideProvider);
  final saved = ref.watch(captionOverlaySettingsProvider).asData?.value;
  return override ?? saved != CaptionOverlayMode.original;
});

CaptionOverlayMode resolvedSubtitleOverlayMode(
  CaptionOverlayMode saved,
  bool? override,
) {
  if (saved == CaptionOverlayMode.off || override == null) return saved;
  return override ? CaptionOverlayMode.both : CaptionOverlayMode.original;
}

class SubtitleTranslationVisibility extends Notifier<bool?> {
  @override
  bool? build() {
    ref.listen(captionOverlaySettingsProvider, (previous, next) {
      final oldMode = previous?.asData?.value;
      final newMode = next.asData?.value;
      if (oldMode != null && newMode != null && oldMode != newMode)
        state = null;
    });
    return null;
  }

  void setVisible(bool visible) => state = visible;
}
