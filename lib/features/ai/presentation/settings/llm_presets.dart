import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';

export 'package:enjoy_player/features/ai/domain/cloud_profile.dart'
    show LlmPreset, llmPresets;

List<LlmPreset> presetsForSpec(LlmApiSpec spec) =>
    llmPresets.where((p) => p.apiSpec == spec).toList();

LlmPreset? presetById(String? id) {
  if (id == null || id.isEmpty) return null;
  for (final preset in llmPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}
