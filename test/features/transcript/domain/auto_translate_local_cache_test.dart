/// Regression for the local TranslateGemma row shift.
///
/// The managed local server is served with `--no-jinja`, so the numbered batch
/// contract became a plain-text request the model answered with syntactically
/// valid but shifted numbering — each Chinese line landed on the NEXT English
/// cue. The fix sends one cue per request; these tests pin the cache-version
/// rule that decides which already-stored translations are proven affected and
/// may be rewritten without the user asking.
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/features/transcript/domain/auto_translate.dart';

void main() {
  group('isAffectedLocalTranslateCache', () {
    test('the current local version is not affected', () {
      expect(
        isAffectedLocalTranslateCache(kLocalFullTranslateCacheVersion),
        isFalse,
      );
    });

    test('an older local version is affected', () {
      expect(
        isAffectedLocalTranslateCache('local-numbered-batches-v1'),
        isTrue,
      );
      expect(isAffectedLocalTranslateCache('local-native-cue-v1'), isTrue);
    });

    test('an absent stamp is never affected', () {
      expect(isAffectedLocalTranslateCache(null), isFalse);
      expect(isAffectedLocalTranslateCache(''), isFalse);
    });

    test('a cloud or foreign stamp is never affected', () {
      expect(isAffectedLocalTranslateCache('cloud-v1'), isFalse);
      expect(isAffectedLocalTranslateCache('manual'), isFalse);
      expect(isAffectedLocalTranslateCache('translategemma'), isFalse);
    });
  });

  group('local per-cue translation constants', () {
    test('one cue per request', () {
      expect(kLocalFullTranslateBatchSize, 1);
    });

    test('the local pool is bounded and shallower than the cloud pool', () {
      expect(kLocalFullTranslateConcurrency, greaterThan(0));
      expect(
        kLocalFullTranslateConcurrency,
        lessThan(kFullTranslateConcurrency),
      );
    });
  });
}
