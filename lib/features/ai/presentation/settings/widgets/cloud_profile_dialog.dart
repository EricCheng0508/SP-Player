/// Cloud service profile dialog: pick an existing profile or create/edit one.
///
/// One dialog serves both families (speech / llm). The dialog owns the
/// profile list persistence; API keys are returned to the caller, which
/// stores them through ByokSecretStore per modality.
library;

import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';
import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_modal.dart';

import 'dart:async';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/data/api/api_client_provider.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/presentation/settings/byok_validation_messages.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/llm_api_spec.dart';

/// Result of the picker: the chosen profile and an optionally entered key.
class CloudProfileSelection {
  const CloudProfileSelection({this.speech, this.llm, this.apiKey});

  final CloudSpeechProfile? speech;
  final CloudLlmProfile? llm;

  /// Key typed in the form (null = unchanged / use stored key).
  final String? apiKey;
}

Future<CloudProfileSelection?> showCloudProfileDialog({
  required BuildContext context,
  required WidgetRef ref,
  required bool speech,
  String? selectedId,
}) {
  return showEnjoyDialog<CloudProfileSelection>(
    context: context,
    builder: (_) => _CloudProfileDialog(
      speakerRef: ref,
      speech: speech,
      selectedId: selectedId,
    ),
  );
}

class _CloudProfileDialog extends ConsumerStatefulWidget {
  const _CloudProfileDialog({
    required this.speakerRef,
    required this.speech,
    this.selectedId,
  });

  final WidgetRef speakerRef;
  final bool speech;
  final String? selectedId;

  @override
  ConsumerState<_CloudProfileDialog> createState() =>
      _CloudProfileDialogState();
}

class _CloudProfileDialogState extends ConsumerState<_CloudProfileDialog> {
  CloudProfiles get _profiles =>
      ref.read(cloudProfilesProvider).value ?? const CloudProfiles();
  bool _saving = false;
  CloudSpeechProfile? _editingSpeech;
  CloudLlmProfile? _editingLlm;
  bool _formOpen = false;

  CloudVendor _vendor = CloudVendor.openAiCompatible;
  String? _presetId = 'openai';
  LlmApiSpec _apiSpec = LlmApiSpec.openAiCompatible;
  final _endpoint = TextEditingController();
  final _region = TextEditingController();
  final _key = TextEditingController();
  final _asrModel = TextEditingController(text: 'whisper-1');
  final _ttsModel = TextEditingController(text: 'tts-1');
  final _llmModel = TextEditingController(text: 'gpt-4o-mini');
  final _name = TextEditingController();

  bool _fetchingModels = false;
  int _modelFetchGeneration = 0;
  List<String> _fetchedModels = const [];
  String? _fetchError;

  void _resetModelFetch() {
    _modelFetchGeneration++;
    _fetchingModels = false;
    _fetchedModels = const [];
    _fetchError = null;
  }

  void _modelInputsChanged() {
    if (mounted) setState(_resetModelFetch);
  }

  @override
  void initState() {
    super.initState();
    _endpoint.addListener(_modelInputsChanged);
    _region.addListener(_modelInputsChanged);
    _key.addListener(_modelInputsChanged);
  }

  @override
  void dispose() {
    _modelFetchGeneration++;
    _endpoint.removeListener(_modelInputsChanged);
    _region.removeListener(_modelInputsChanged);
    _key.removeListener(_modelInputsChanged);
    _endpoint.dispose();
    _region.dispose();
    _key.dispose();
    _asrModel.dispose();
    _ttsModel.dispose();
    _llmModel.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _persist(CloudProfiles next) async {
    await writeCloudProfiles(widget.speakerRef, next);
  }

  void _openNew() {
    setState(() {
      _formOpen = true;
      _editingSpeech = null;
      _editingLlm = null;
      _vendor = CloudVendor.openAiCompatible;
      _presetId = llmPresets.first.id;
      _apiSpec = llmPresets.first.apiSpec;
      _endpoint.text = widget.speech ? '' : llmPresets.first.baseUrl;
      _region.clear();
      _key.clear();
      _name.clear();
      _asrModel.text = 'whisper-1';
      _ttsModel.text = 'tts-1';
      _llmModel.text = llmPresets.first.model;
      _resetModelFetch();
    });
  }

  void _openEditSpeech(CloudSpeechProfile p) {
    setState(() {
      _formOpen = true;
      _editingSpeech = p;
      _editingLlm = null;
      _vendor = p.vendor;
      _presetId = null;
      _endpoint.text = p.endpoint;
      _region.text = p.region;
      _name.text = p.name;
      _key.clear();
      _asrModel.text = p.asrModel;
      _ttsModel.text = p.ttsModel;
      _resetModelFetch();
    });
  }

  void _openEditLlm(CloudLlmProfile p) {
    final owner = ref
        .read(cloudLlmConfigStateProvider)
        .value
        ?.keyOwnerFor(cloudLlmProfileBaseUrl(p));
    setState(() {
      _formOpen = true;
      _editingLlm = p;
      _editingSpeech = null;
      _vendor = p.vendor;
      _presetId =
          p.presetId ??
          (p.apiSpec == null ? owner?.presetId : null) ??
          'custom';
      _apiSpec = p.apiSpec ?? owner?.apiSpec ?? LlmApiSpec.openAiCompatible;
      _endpoint.text = p.endpoint;
      _region.text = p.region;
      _name.text = p.name;
      _key.clear();
      _llmModel.text = p.model;
      _resetModelFetch();
    });
  }

  void _applyPreset(LlmPreset preset) {
    setState(() {
      _presetId = preset.id;
      _apiSpec = preset.apiSpec;
      _endpoint.text = preset.id == 'azureOpenAi' ? '' : preset.baseUrl;
      _llmModel.text = preset.model;
      _vendor = preset.id == 'azureOpenAi'
          ? CloudVendor.azure
          : CloudVendor.openAiCompatible;
      _resetModelFetch();
    });
  }

  Future<void> _fetchModels() async {
    if (_fetchingModels || _saving || !_formOpen) return;
    final l10n = AppLocalizations.of(context)!;
    if (_vendor == CloudVendor.azure) {
      setState(() => _fetchError = l10n.cloudProtocolQueryUnsupported);
      return;
    }
    final endpoint = canonicalCloudLlmEndpoint(_endpoint.text);
    final apiSpec = _apiSpec;
    if (endpoint.isEmpty) {
      setState(() => _fetchError = l10n.byokValidationBaseUrlRequired);
      return;
    }
    final generation = ++_modelFetchGeneration;
    bool currentRequest() =>
        mounted && _formOpen && generation == _modelFetchGeneration;
    var key = _key.text.trim();
    setState(() {
      _fetchingModels = true;
      _fetchError = null;
      _fetchedModels = const [];
    });
    try {
      if (key.isEmpty && !widget.speech) {
        final current = await ref.read(cloudLlmConfigStateProvider.future);
        if (!currentRequest()) return;
        if (current.keyOwnerFor(endpoint) == null) {
          setState(
            () => _fetchError = AppLocalizations.of(
              context,
            )!.byokValidationApiKeyRequired,
          );
          return;
        }
        try {
          key =
              await ref
                  .read(byokSecretStoreProvider)
                  .readApiKey(ModalityKind.llm) ??
              '';
        } on Object {
          key = '';
        }
        if (!currentRequest()) return;
        if (key.trim().isEmpty) {
          setState(
            () => _fetchError = AppLocalizations.of(
              context,
            )!.byokValidationApiKeyRequired,
          );
          return;
        }
      }
      final models = await fetchCloudLlmModels(
        client: ref.read(httpClientProvider),
        endpoint: endpoint,
        apiSpec: apiSpec,
        apiKey: key,
        isCurrent: currentRequest,
      );
      if (!currentRequest()) return;
      setState(() {
        _fetchedModels = models;
        if (models.isEmpty) _fetchError = l10n.cloudProtocolQueryEmpty;
      });
    } on UnsupportedError {
      if (currentRequest()) {
        setState(() => _fetchError = l10n.cloudProtocolQueryUnsupported);
      }
    } on TimeoutException {
      if (currentRequest()) {
        setState(() => _fetchError = l10n.cloudProtocolQueryTimeout);
      }
    } on CloudLlmModelHttpException catch (error) {
      if (currentRequest()) {
        setState(
          () => _fetchError = l10n.cloudProtocolQueryHttp(error.statusCode),
        );
      }
    } on Object {
      if (currentRequest()) {
        setState(() => _fetchError = l10n.cloudProtocolQueryFailed);
      }
    } finally {
      if (currentRequest()) setState(() => _fetchingModels = false);
    }
  }

  Future<void> _deleteSpeech(CloudSpeechProfile p) async {
    await _persist(
      _profiles.copyWith(speech: [..._profiles.speech]..remove(p)),
    );
  }

  Future<void> _deleteLlm(CloudLlmProfile p) async {
    await _persist(_profiles.copyWith(llm: [..._profiles.llm]..remove(p)));
  }

  void _selectExistingSpeech(CloudSpeechProfile p) {
    Navigator.of(context).pop(CloudProfileSelection(speech: p));
  }

  Future<void> _selectExistingLlm(CloudLlmProfile p) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final result = await ref.read(cloudLlmConfigActionsProvider).apply(p);
      if (!mounted) return;
      if (!result.isValid) {
        _openEditLlm(p);
        AppNotice.error(
          context,
          formatByokValidationErrors(
            AppLocalizations.of(context)!,
            result.errors,
          ),
        );
        return;
      }
      AppNotice.success(
        context,
        AppLocalizations.of(context)!.settingsAiProvidersSaveSuccess,
      );
      Navigator.of(context).pop(CloudProfileSelection(llm: p));
    } on Object {
      if (mounted)
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.errorGenericLoadFailed,
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveForm() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _saveFormUnchecked();
    } on Object {
      if (mounted)
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.errorGenericLoadFailed,
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveFormUnchecked() async {
    final key = _key.text.trim();
    final name = _name.text.trim();
    final endpoint = _endpoint.text.trim();
    final region = _region.text.trim();
    final isAzure = _vendor == CloudVendor.azure;
    if (widget.speech && !isAzure && endpoint.isEmpty) return;
    if (widget.speech && isAzure && region.isEmpty) return;
    final label = name.isNotEmpty
        ? name
        : isAzure
        ? 'Azure · $region'
        : endpoint.replaceFirst(RegExp(r'^https?://'), '');

    if (widget.speech) {
      final base =
          _editingSpeech ??
          CloudSpeechProfile(
            id: DateTime.now().microsecondsSinceEpoch.toString(),
            name: label,
          );
      final updated = base.copyWith(
        name: label,
        vendor: _vendor,
        endpoint: isAzure ? '' : endpoint,
        region: region,
        asrModel: _asrModel.text.trim().isEmpty
            ? 'whisper-1'
            : _asrModel.text.trim(),
        ttsModel: _ttsModel.text.trim().isEmpty
            ? 'tts-1'
            : _ttsModel.text.trim(),
        hasKey: base.hasKey || key.isNotEmpty,
      );
      final list = [..._profiles.speech];
      final idx = list.indexWhere((p) => p.id == updated.id);
      if (idx >= 0) {
        list[idx] = updated;
      } else {
        list.insert(0, updated);
      }
      await _persist(_profiles.copyWith(speech: list));
      if (!mounted) return;
      Navigator.of(context).pop(
        CloudProfileSelection(
          speech: updated,
          apiKey: key.isEmpty ? null : key,
        ),
      );
    } else {
      final base =
          _editingLlm ??
          CloudLlmProfile(
            id: DateTime.now().microsecondsSinceEpoch.toString(),
            name: label,
          );
      final updated = base.copyWith(
        name: label,
        vendor: _vendor,
        endpoint: isAzure ? '' : canonicalCloudLlmEndpoint(endpoint),
        region: region,
        model: _llmModel.text.trim(),
        hasKey: base.hasKey || key.isNotEmpty,
        apiSpec: _apiSpec,
        presetId: _presetId ?? 'custom',
      );
      if (isAzure && region.isEmpty) {
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.byokValidationRegionRequired,
        );
        return;
      }
      final result = await ref
          .read(cloudLlmConfigActionsProvider)
          .apply(updated, apiKey: key.isEmpty ? null : key);
      if (!mounted) return;
      if (!result.isValid) {
        AppNotice.error(
          context,
          formatByokValidationErrors(
            AppLocalizations.of(context)!,
            result.errors,
          ),
        );
        return;
      }
      final list = [..._profiles.llm];
      final idx = list.indexWhere((p) => p.id == updated.id);
      if (idx >= 0) {
        list[idx] = updated;
      } else {
        list.insert(0, updated);
      }
      await _persist(_profiles.copyWith(llm: list));
      if (!mounted) return;
      AppNotice.success(
        context,
        AppLocalizations.of(context)!.settingsAiProvidersSaveSuccess,
      );
      Navigator.of(context).pop(CloudProfileSelection(llm: updated));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final speech = widget.speech;
    final l10n = AppLocalizations.of(context)!;
    final profiles = ref.watch(cloudProfilesProvider);
    final cloudState = speech ? null : ref.watch(cloudLlmConfigStateProvider);
    final active = cloudState?.value;
    final loading = profiles.isLoading || (cloudState?.isLoading ?? false);

    return AlertDialog(
      title: Text(
        speech
            ? '配置云端语音服务'
            : AppLocalizations.of(context)!.aiCloudLlmDialogTitle,
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                speech
                    ? '识别与合成共用同一个端点与密钥，模型分别填写。'
                    : AppLocalizations.of(context)!.aiCloudLlmDialogDescription,
                style: tt.bodySmall?.copyWith(color: t.ink3, height: 1.35),
              ),
              SizedBox(height: t.space12),
              if (!_formOpen) ...[
                Text('已保存的配置', style: tt.labelMedium?.copyWith(color: t.ink3)),
                const SizedBox(height: 4),
                if (loading) Text(l10n.loading),
                if (!speech &&
                    !loading &&
                    active?.config != null &&
                    active?.isLocal == false &&
                    active?.profile == null)
                  _profileRow(
                    context,
                    title: l10n.cloudLlmCurrentConfiguration,
                    subtitle: active!.summary!,
                    hasKey: active.configured,
                    status: active.configured
                        ? l10n.cloudLlmConfigured
                        : l10n.cloudLlmNotConfigured,
                    selected: true,
                    onTap: () {},
                    onEdit: () => _openEditLlm(
                      CloudLlmProfile(
                        id: DateTime.now().microsecondsSinceEpoch.toString(),
                        name: l10n.cloudLlmCurrentConfiguration,
                        endpoint: active.config!.baseUrl,
                        model: active.config!.model,
                        apiSpec: active.config!.apiSpec,
                        presetId: active.config!.presetId,
                      ),
                    ),
                  ),
                if (speech)
                  for (final p in _profiles.speech)
                    _profileRow(
                      context,
                      title: p.name,
                      subtitle: p.summary,
                      hasKey: p.hasKey,
                      selected: p.id == widget.selectedId,
                      onTap: () => _selectExistingSpeech(p),
                      onEdit: () => _openEditSpeech(p),
                      onDelete: () => _deleteSpeech(p),
                    )
                else
                  for (final p in _profiles.llm)
                    _profileRow(
                      context,
                      title: p.name,
                      subtitle: p.summary,
                      hasKey:
                          active?.isCurrent(p) == true &&
                          active?.configured == true &&
                          !loading,
                      status: loading
                          ? l10n.loading
                          : active?.isCurrent(p) == true
                          ? active?.configured == true
                                ? l10n.cloudLlmConfigured
                                : l10n.cloudLlmNotConfigured
                          : l10n.cloudLlmSaved,
                      selected: active?.isCurrent(p) ?? false,
                      onTap: _saving || loading
                          ? null
                          : () => _selectExistingLlm(p),
                      onEdit: loading ? null : () => _openEditLlm(p),
                      onDelete: () => _deleteLlm(p),
                    ),
                if (!loading &&
                    (speech ? _profiles.speech : _profiles.llm).isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      '还没有保存的配置。',
                      style: tt.bodySmall?.copyWith(color: t.ink3),
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _saving || loading ? null : _openNew,
                    icon: const Icon(EnjoyIcons.add, size: 18),
                    label: const Text('新建配置'),
                  ),
                ),
                if (!speech)
                  Text(
                    l10n.cloudLlmRemoveSavedHint,
                    style: tt.bodySmall?.copyWith(color: t.ink3),
                  ),
              ] else
                _buildForm(context),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (_formOpen)
          FilledButton(
            onPressed: _saving ? null : _saveForm,
            child: const Text('保存并使用'),
          ),
      ],
    );
  }

  Widget _profileRow(
    BuildContext context, {
    required String title,
    required String subtitle,
    required bool hasKey,
    required bool selected,
    required VoidCallback? onTap,
    required VoidCallback? onEdit,
    VoidCallback? onDelete,
    String? status,
  }) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return EnjoyPressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(EnjoyIcons.cloud, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: hasKey
                              ? cs.primaryContainer.withValues(alpha: .5)
                              : cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          status ?? (hasKey ? '已配置' : '缺密钥'),
                          style: tt.labelSmall?.copyWith(
                            fontSize: 10,
                            color: hasKey ? cs.onPrimaryContainer : t.ink3,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(color: t.ink3),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: _saving ? null : onEdit,
              child: const Text('编辑'),
            ),
            if (onDelete != null)
              TextButton(
                onPressed: _saving ? null : onDelete,
                child: const Text('删除'),
              ),
            if (selected) Icon(EnjoyIcons.check, size: 18, color: cs.primary),
          ],
        ),
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final isAzure = _vendor == CloudVendor.azure;
    final l10n = AppLocalizations.of(context)!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              _editingSpeech != null || _editingLlm != null ? '编辑配置' : '新建配置',
              style: tt.labelMedium?.copyWith(color: t.ink3),
            ),
            const Spacer(),
            TextButton(
              onPressed: _saving
                  ? null
                  : () => setState(() {
                      _formOpen = false;
                      _resetModelFetch();
                    }),
              child: const Text('返回列表'),
            ),
          ],
        ),
        if (widget.speech) ...[
          Text('协议', style: tt.labelMedium?.copyWith(color: t.ink3)),
          const SizedBox(height: 6),
          EnjoySegmentedControl<CloudVendor>(
            segments: const [
              EnjoySegment<CloudVendor>(
                value: CloudVendor.openAiCompatible,
                label: 'OpenAI 兼容',
              ),
              EnjoySegment<CloudVendor>(
                value: CloudVendor.azure,
                label: 'Azure Speech',
              ),
            ],
            value: _vendor,
            onChanged: (v) => setState(() => _vendor = v),
            compact: true,
          ),
          const SizedBox(height: 8),
        ] else ...[
          Text('预设', style: tt.labelMedium?.copyWith(color: t.ink3)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in llmPresets)
                ChoiceChip(
                  label: Text(preset.label),
                  selected: _presetId == preset.id,
                  onSelected: _saving ? null : (_) => _applyPreset(preset),
                  visualDensity: VisualDensity.compact,
                ),
              ChoiceChip(
                label: Text(l10n.cloudProtocolCustom),
                selected: _presetId == 'custom',
                onSelected: _saving
                    ? null
                    : (_) => setState(() {
                        _presetId = 'custom';
                        if (isAzure) {
                          _endpoint.text = cloudLlmProfileBaseUrl(
                            CloudLlmProfile(
                              id: '',
                              name: '',
                              vendor: _vendor,
                              region: _region.text,
                            ),
                          );
                        }
                        _vendor = CloudVendor.openAiCompatible;
                        _resetModelFetch();
                      }),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<LlmApiSpec>(
            key: ValueKey(_apiSpec),
            initialValue: _apiSpec,
            decoration: InputDecoration(labelText: l10n.cloudProtocolLabel),
            items: [
              DropdownMenuItem(
                value: LlmApiSpec.openAiCompatible,
                child: Text(l10n.cloudProtocolOpenAi),
              ),
              DropdownMenuItem(
                value: LlmApiSpec.anthropicCompatible,
                child: Text(l10n.cloudProtocolAnthropic),
              ),
              DropdownMenuItem(
                value: LlmApiSpec.googleCompatible,
                child: Text(l10n.cloudProtocolGoogle),
              ),
            ],
            onChanged: _saving || isAzure
                ? null
                : (spec) {
                    if (spec == null) return;
                    setState(() {
                      _apiSpec = spec;
                      _presetId = 'custom';
                      _resetModelFetch();
                    });
                  },
          ),
          const SizedBox(height: 12),
        ],
        if (!isAzure) ...[
          TextField(
            controller: _endpoint,
            decoration: const InputDecoration(
              labelText: '端点地址',
              hintText: 'https://api.openai.com/v1',
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
          ),
          const SizedBox(height: 10),
        ] else ...[
          TextField(
            controller: _region,
            decoration: const InputDecoration(
              labelText: '区域',
              hintText: 'eastasia',
            ),
            autocorrect: false,
          ),
          const SizedBox(height: 10),
        ],
        TextField(
          controller: _key,
          decoration: InputDecoration(
            labelText: 'API 密钥',
            hintText: widget.speech
                ? '留空 = 沿用原密钥'
                : AppLocalizations.of(context)!.cloudLlmApiKeyHint,
          ),
          obscureText: true,
          autocorrect: false,
        ),
        const SizedBox(height: 10),
        if (widget.speech) ...[
          TextField(
            controller: _asrModel,
            decoration: const InputDecoration(
              labelText: '识别模型',
              hintText: 'whisper-1',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _ttsModel,
            decoration: const InputDecoration(
              labelText: '合成模型',
              hintText: 'tts-1',
            ),
          ),
        ] else ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: TextField(
                  controller: _llmModel,
                  decoration: const InputDecoration(
                    labelText: '翻译模型',
                    hintText: 'gpt-4o-mini',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (_fetchingModels)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                OutlinedButton(
                  onPressed: _saving ? null : _fetchModels,
                  child: const Text('拉取模型'),
                ),
            ],
          ),
          if (_fetchError != null) ...[
            const SizedBox(height: 6),
            Text(_fetchError!, style: tt.bodySmall?.copyWith(color: cs.error)),
          ],
          if (_fetchedModels.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              constraints: const BoxConstraints(maxHeight: 168),
              decoration: BoxDecoration(
                border: Border.all(color: cs.outlineVariant),
                borderRadius: BorderRadius.circular(10),
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _fetchedModels.length,
                itemBuilder: (context, index) {
                  final model = _fetchedModels[index];
                  final selected = model == _llmModel.text.trim();
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text(
                      model,
                      overflow: TextOverflow.ellipsis,
                      style: tt.bodySmall,
                    ),
                    trailing: selected
                        ? Icon(EnjoyIcons.check, size: 16, color: cs.primary)
                        : null,
                    onTap: () => setState(() => _llmModel.text = model),
                  );
                },
              ),
            ),
          ],
        ],
        const SizedBox(height: 10),
        TextField(
          controller: _name,
          decoration: const InputDecoration(
            labelText: '名称（可选）',
            hintText: '例如：公司代理',
          ),
        ),
        const SizedBox(height: 6),
        Text(
          widget.speech
              ? isAzure
                    ? 'Azure 用区域 + 密钥定位服务。'
                    : '任何 OpenAI 兼容端点均可。'
              : l10n.cloudProtocolEndpointHint,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}
