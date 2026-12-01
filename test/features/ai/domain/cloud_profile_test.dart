import 'dart:convert';

import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/presentation/settings/llm_presets.dart'
    as settings;
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final spec in LlmApiSpec.values) {
    test(
      '${spec.name} profile round trip preserves custom values and preset',
      () {
        final original = CloudLlmProfile(
          id: 'fixture',
          name: 'Custom proxy',
          apiSpec: spec,
          presetId: 'custom',
          endpoint: 'https://proxy.invalid/custom/v1',
          model: 'unchanged-model',
          hasKey: true,
        );
        final restored = CloudLlmProfile.fromJson(
          jsonDecode(jsonEncode(original.toJson())) as Map<String, dynamic>,
        )!;
        expect(restored.toJson(), original.toJson());
        final edited = restored.copyWith(name: 'Renamed proxy');
        expect(edited.apiSpec, spec);
        expect(edited.presetId, 'custom');
        expect(edited.endpoint, original.endpoint);
        expect(edited.model, original.model);
        expect(edited.hasKey, isTrue);
        expect(edited.toJson().keys, isNot(contains('apiKey')));
      },
    );
  }

  test(
    'legacy and unknown protocols remain untyped without provider guessing',
    () {
      for (final protocol in [null, 'unknown-protocol', 42]) {
        final profile = CloudLlmProfile.fromJson({
          'id': 'legacy',
          'name': 'Anthropic',
          'endpoint': 'https://api.anthropic.com/v1',
          'model': 'claude-custom',
          'apiSpec': protocol,
          'hasKey': true,
        })!;
        expect(profile.apiSpec, isNull);
        expect(profile.presetId, isNull);
        expect(profile.copyWith(model: 'edited-model').apiSpec, isNull);
        expect(profile.toJson().containsKey('apiSpec'), isFalse);
        expect(profile.endpoint, 'https://api.anthropic.com/v1');
        expect(profile.model, 'claude-custom');
        expect(profile.hasKey, isTrue);
      }
    },
  );

  test('presentation and cloud dialog share one preset catalog', () {
    expect(identical(llmPresets, settings.llmPresets), isTrue);
    expect(
      settings.presetById('anthropic')?.apiSpec,
      LlmApiSpec.anthropicCompatible,
    );
    expect(settings.presetById('google')?.apiSpec, LlmApiSpec.googleCompatible);
    for (final spec in LlmApiSpec.values) {
      expect(
        settings.presetsForSpec(spec).every((preset) => preset.apiSpec == spec),
        isTrue,
      );
    }
  });
}
