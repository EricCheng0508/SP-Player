/// Whether an AI translation track's cached text came from the local per-cue
/// translation path.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/db/app_database_provider.dart';
import '../../../data/db/settings_keys.dart';
import '../domain/auto_translate.dart';

/// True when [aiTranscriptId] carries the local per-cue cache stamp.
///
/// The stamp is written when a full-video translation run finishes. A missing
/// or foreign stamp means the cache came from another path (or not at all), so
/// the picker never claims "local" without proof.
final localTranslatedTrackProvider = FutureProvider.autoDispose
    .family<bool, String?>((ref, aiTranscriptId) async {
      if (aiTranscriptId == null || aiTranscriptId.isEmpty) return false;
      final db = ref.watch(appDatabaseProvider);
      final stamp = await db.settingsDao.readSetting(
        SettingsKeys.translationCacheVersions.keyFor(aiTranscriptId),
      );
      return stamp == kLocalFullTranslateCacheVersion;
    });
