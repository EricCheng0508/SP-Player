import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'package:enjoy_player/core/validation/byok_http.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/ai_provider.dart';
import 'package:enjoy_player/features/ai/domain/ai_service_config.dart';
import 'package:enjoy_player/features/ai/domain/byok_config_validator.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';
import 'package:enjoy_player/features/ai/domain/modality_byok_config.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/local_components/data/managed_llama_server.dart';

String canonicalCloudLlmEndpoint(String value) {
  final endpoint = normalizeByokBaseUrl(value);
  final bareLoopback = RegExp(
    r'^(?:localhost|127(?:\.\d{1,3}){3}|\[::1\])(?::\d+)?(?:/|$)',
    caseSensitive: false,
  );
  return bareLoopback.hasMatch(endpoint) ? 'http://$endpoint' : endpoint;
}

String cloudLlmProfileBaseUrl(CloudLlmProfile profile) =>
    profile.vendor == CloudVendor.azure && profile.endpoint.trim().isEmpty
    ? 'https://${profile.region.trim()}.openai.azure.com/openai/v1'
    : canonicalCloudLlmEndpoint(profile.endpoint);

bool cloudLlmEndpointMatches(String endpoint, LlmByokConfig? config) =>
    config != null &&
    canonicalCloudLlmEndpoint(endpoint).isNotEmpty &&
    canonicalCloudLlmEndpoint(endpoint) ==
        canonicalCloudLlmEndpoint(config.baseUrl);

LlmByokConfig? cloudLlmKeyOwnerFor(
  String endpoint,
  LlmByokConfig? active,
  LlmByokConfig? retained,
) {
  for (final candidate in [active, retained]) {
    if (candidate != null &&
        !isLocalLlmEndpoint(candidate.baseUrl) &&
        cloudLlmEndpointMatches(endpoint, candidate)) {
      return candidate;
    }
  }
  return null;
}

bool cloudLlmProfileMatches(CloudLlmProfile profile, LlmByokConfig? config) =>
    cloudLlmEndpointMatches(cloudLlmProfileBaseUrl(profile), config) &&
    profile.model.trim() == config!.model.trim() &&
    (profile.apiSpec == null || profile.apiSpec == config.apiSpec);

Future<List<String>> fetchCloudLlmModels({
  required http.Client client,
  required String endpoint,
  required LlmApiSpec apiSpec,
  required String apiKey,
  bool Function()? isCurrent,
}) async {
  final base = canonicalCloudLlmEndpoint(endpoint);
  if (!isByokBaseUrlAllowed(base)) throw const FormatException();
  final root = Uri.parse(base);
  if (apiSpec == LlmApiSpec.openAiCompatible &&
      root.pathSegments.contains('deployments')) {
    throw UnsupportedError('models');
  }
  final basePath = root.path.replaceFirst(RegExp(r'/+$'), '');
  final modelsUri = root.replace(path: '$basePath/models');
  final key = apiKey.trim();
  final headers = <String, String>{
    'Accept': 'application/json',
    ...switch (apiSpec) {
      LlmApiSpec.openAiCompatible => {
        if (key.isNotEmpty) 'Authorization': 'Bearer $key',
      },
      LlmApiSpec.anthropicCompatible => {
        'x-api-key': key,
        'anthropic-version': '2023-06-01',
      },
      LlmApiSpec.googleCompatible => {'x-goog-api-key': key},
    },
  };
  final ids = <String>{};
  final cursors = <String>{};
  String? cursor;
  final elapsed = Stopwatch()..start();
  for (var page = 0; page < 20; page++) {
    if (isCurrent != null && !isCurrent()) return const [];
    final uri = cursor == null
        ? modelsUri
        : modelsUri.replace(
            queryParameters: {
              ...modelsUri.queryParameters,
              (apiSpec == LlmApiSpec.googleCompatible
                      ? 'pageToken'
                      : 'after_id'):
                  cursor,
            },
          );
    final remaining = const Duration(seconds: 20) - elapsed.elapsed;
    if (remaining <= Duration.zero) throw TimeoutException('models');
    final response = await client.get(uri, headers: headers).timeout(remaining);
    if (isCurrent != null && !isCurrent()) return const [];
    if ([404, 405, 501].contains(response.statusCode)) {
      throw UnsupportedError('models');
    }
    if (response.statusCode != 200) {
      throw CloudLlmModelHttpException(response.statusCode);
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    final rows = decoded is Map
        ? decoded[apiSpec == LlmApiSpec.googleCompatible ? 'models' : 'data']
        : decoded;
    if (rows is! List) throw const FormatException();
    for (final row in rows) {
      if (apiSpec == LlmApiSpec.googleCompatible) {
        if (row is! Map) continue;
        final methods = row['supportedGenerationMethods'];
        if (methods is! List || !methods.contains('generateContent')) continue;
        final name = row['name'];
        if (name is String && name.isNotEmpty) {
          ids.add(name.startsWith('models/') ? name.substring(7) : name);
        }
      } else {
        final id = row is String ? row : (row is Map ? row['id'] : null);
        if (id is String && id.isNotEmpty) ids.add(id);
      }
    }
    cursor = null;
    if (decoded is Map) {
      final next = switch (apiSpec) {
        LlmApiSpec.googleCompatible => decoded['nextPageToken'],
        LlmApiSpec.anthropicCompatible =>
          decoded['has_more'] == true ? decoded['last_id'] : null,
        LlmApiSpec.openAiCompatible => null,
      };
      if (next is String && next.isNotEmpty) cursor = next;
    }
    if (cursor == null) break;
    if (!cursors.add(cursor)) throw const FormatException();
  }
  return ids.toList()..sort();
}

class CloudLlmModelHttpException implements Exception {
  const CloudLlmModelHttpException(this.statusCode);

  final int statusCode;
}

class CloudLlmConfigState {
  const CloudLlmConfigState({
    required this.config,
    required this.configured,
    this.profile,
    this.retainedCloudConfig,
  });

  final LlmByokConfig? config;
  final bool configured;
  final CloudLlmProfile? profile;
  final LlmByokConfig? retainedCloudConfig;

  LlmByokConfig? keyOwnerFor(String endpoint) =>
      cloudLlmKeyOwnerFor(endpoint, config, retainedCloudConfig);

  bool get isLocal => config != null && isLocalLlmEndpoint(config!.baseUrl);

  bool isCurrent(CloudLlmProfile candidate) =>
      !isLocal && cloudLlmProfileMatches(candidate, config);

  String? get summary {
    final active = config;
    if (active == null || isLocal) return null;
    final endpoint = normalizeByokBaseUrl(active.baseUrl);
    return '${profile == null ? '' : '${profile!.name} · '}$endpoint · ${active.model}';
  }
}

final cloudLlmConfigStateProvider = FutureProvider<CloudLlmConfigState>((
  ref,
) async {
  final controller = ref.watch(aiModalityConfigCtrlProvider.notifier);
  ref.watch(aiModalityConfigCtrlProvider);
  final profilesFuture = ref.watch(cloudProfilesProvider.future);
  final secrets = ref.watch(byokSecretStoreProvider);
  await controller.hydrated;
  final snapshot = ref.read(aiModalityConfigCtrlProvider);
  final service = snapshot.llm;
  final config = service.llmByok;
  var hasReadableKey = false;
  try {
    hasReadableKey =
        (await secrets.readApiKey(ModalityKind.llm))?.trim().isNotEmpty ??
        false;
  } on Object {
    hasReadableKey = false;
  }
  CloudProfiles profiles;
  try {
    profiles = await profilesFuture;
  } on Object {
    profiles = const CloudProfiles();
  }
  final local = config != null && isLocalLlmEndpoint(config.baseUrl);
  final validation = const ByokConfigValidator().validate(
    modality: ModalityKind.llm,
    config: service,
    hasExistingApiKey: hasReadableKey,
  );
  CloudLlmProfile? matched;
  if (!local) {
    for (final profile in profiles.llm) {
      if (cloudLlmProfileMatches(profile, config)) {
        matched = profile;
        break;
      }
    }
  }
  return CloudLlmConfigState(
    config: config,
    configured:
        service.provider == AIProvider.byok &&
        config != null &&
        !local &&
        validation.isValid,
    profile: matched,
    retainedCloudConfig: snapshot.retainedCloudLlm,
  );
});

final cloudLlmConfigActionsProvider = Provider<CloudLlmConfigActions>(
  CloudLlmConfigActions.new,
);

class CloudLlmConfigActions {
  CloudLlmConfigActions(this._ref);

  final Ref _ref;

  Future<ByokValidationResult> apply(
    CloudLlmProfile profile, {
    String? apiKey,
  }) async {
    final controller = _ref.read(aiModalityConfigCtrlProvider.notifier);
    await controller.hydrated;
    final snapshot = _ref.read(aiModalityConfigCtrlProvider);
    final endpoint = cloudLlmProfileBaseUrl(profile);
    final owner = cloudLlmKeyOwnerFor(
      endpoint,
      snapshot.llm.llmByok,
      snapshot.retainedCloudLlm,
    );
    var hasReadableKey = false;
    if (owner != null) {
      try {
        hasReadableKey =
            (await _ref
                    .read(byokSecretStoreProvider)
                    .readApiKey(ModalityKind.llm))
                ?.trim()
                .isNotEmpty ??
            false;
      } on Object {
        hasReadableKey = false;
      }
    }
    final config = AIServiceConfig(
      provider: AIProvider.byok,
      llmByok: LlmByokConfig(
        apiSpec:
            profile.apiSpec ?? owner?.apiSpec ?? LlmApiSpec.openAiCompatible,
        baseUrl: endpoint,
        model: profile.model.trim(),
        presetId:
            profile.presetId ??
            (profile.apiSpec == null ? owner?.presetId : null),
      ),
    );
    final validation = const ByokConfigValidator().validate(
      modality: ModalityKind.llm,
      config: config,
      hasExistingApiKey: hasReadableKey,
      apiKey: apiKey,
    );
    if (!validation.isValid) return validation;
    final result = await controller.saveModality(
      modality: ModalityKind.llm,
      config: config,
      apiKey: apiKey,
    );
    if (result.isValid && _ref.mounted) {
      _ref.invalidate(cloudLlmConfigStateProvider);
    }
    return result;
  }

  Future<ByokValidationResult> useLocal() async {
    final controller = _ref.read(aiModalityConfigCtrlProvider.notifier);
    await controller.hydrated;
    final hasStoredKey = await _ref
        .read(byokSecretStoreProvider)
        .hasApiKey(ModalityKind.llm);
    final result = await controller.saveModality(
      modality: ModalityKind.llm,
      config: const AIServiceConfig(
        provider: AIProvider.byok,
        llmByok: LlmByokConfig(
          apiSpec: LlmApiSpec.openAiCompatible,
          baseUrl: kLocalLlmBaseUrl,
          model: kLocalLlmModelId,
        ),
      ),
      apiKey: hasStoredKey ? null : 'local',
    );
    if (result.isValid && _ref.mounted) {
      _ref.invalidate(cloudLlmConfigStateProvider);
    }
    return result;
  }
}
