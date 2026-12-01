import 'package:enjoy_player/core/theme/widgets/enjoy_segmented_control.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/layout/enjoy_page_kind.dart';
import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_page.dart';
import 'package:enjoy_player/features/ai/application/ai_modality_config_controller.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/presentation/settings/byok_validation_messages.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/cloud_profile_dialog.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/features/live_captions/presentation/live_engine_selector.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

/// AI configuration and local speech services.
class AiEnginesBody extends ConsumerStatefulWidget {
  const AiEnginesBody({super.key});

  @override
  ConsumerState<AiEnginesBody> createState() => _AiEnginesBodyState();
}

class _AiEnginesBodyState extends ConsumerState<AiEnginesBody> {
  bool? _cloudPaneOverride;
  bool _applying = false;

  Future<void> _pickLlm() async {
    final selection = await showCloudProfileDialog(
      context: context,
      ref: ref,
      speech: false,
    );
    if (!mounted || selection?.llm == null) return;
    setState(() => _cloudPaneOverride = true);
  }

  Future<void> _useCloudTranslation() async {
    if (_applying) return;
    final current = ref.read(cloudLlmConfigStateProvider).value;
    final saved = current?.retainedCloudConfig;
    if (current?.configured == true || saved == null) {
      setState(() => _cloudPaneOverride = true);
      return;
    }
    setState(() => _applying = true);
    try {
      final result = await ref
          .read(cloudLlmConfigActionsProvider)
          .apply(
            CloudLlmProfile(
              id: 'retained-cloud',
              name: '',
              endpoint: saved.baseUrl,
              model: saved.model,
            ),
          );
      if (!mounted) return;
      setState(() => _cloudPaneOverride = true);
      if (!result.isValid) {
        AppNotice.error(
          context,
          formatByokValidationErrors(
            AppLocalizations.of(context)!,
            result.errors,
          ),
        );
      }
    } on Object {
      if (mounted) {
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.errorGenericLoadFailed,
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _useLocalTranslation() async {
    setState(() => _applying = true);
    try {
      final result = await ref.read(cloudLlmConfigActionsProvider).useLocal();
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
      setState(() => _cloudPaneOverride = false);
    } on Object {
      if (mounted)
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.errorGenericLoadFailed,
        );
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final cloudState = ref.watch(cloudLlmConfigStateProvider);
    final state = cloudState.value;
    final savedProfiles =
        ref.watch(cloudProfilesProvider).value?.llm ??
        const <CloudLlmProfile>[];
    final savedConfig = state?.retainedCloudConfig;
    final savedSummary = savedConfig == null
        ? savedProfiles.isEmpty
              ? null
              : savedProfiles.first.summary
        : '${canonicalCloudLlmEndpoint(savedConfig.baseUrl)} · ${savedConfig.model}';
    final savedInactive =
        (state?.isLocal == true || state?.config == null) &&
        savedSummary != null;
    ref.listen(aiModalityConfigCtrlProvider, (_, _) {
      if (_cloudPaneOverride != null) setState(() => _cloudPaneOverride = null);
    });
    final mtCloud = _cloudPaneOverride ?? (state?.configured ?? false);

    return Container(
      decoration: ShapeDecoration(
        color: t.paper,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(t.radiusCard),
          side: BorderSide(color: t.brandInk),
        ),
      ),
      padding: EdgeInsets.all(t.space16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _EngineSection(
            icon: EnjoyIcons.sparkle,
            title: l10n.aiTranslationTitle,
            subtitle: l10n.aiTranslationDescription,
            isLocal: !mtCloud,
            onChanged: _applying || cloudState.isLoading
                ? null
                : (local) async {
                    if (local) {
                      await _useLocalTranslation();
                    } else {
                      await _useCloudTranslation();
                    }
                  },
            localBody: cloudState.isLoading
                ? Text(l10n.loading)
                : cloudState.hasError
                ? Text(l10n.errorGenericLoadFailed)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.aiLocalTranslationDescription,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const AsrLocalComponents(
                        kinds: [ComponentKind.mtRuntime, ComponentKind.mtModel],
                        allowArchiveImport: true,
                      ),
                    ],
                  ),
            cloudBody: _CloudBox(
              title: l10n.aiCloudLlmTitle,
              meta: cloudState.isLoading
                  ? l10n.loading
                  : cloudState.hasError
                  ? l10n.errorGenericLoadFailed
                  : state?.summary ??
                        savedSummary ??
                        l10n.aiCloudLlmUnconfiguredHint,
              configured: state?.configured ?? false,
              status: cloudState.isLoading
                  ? l10n.loading
                  : cloudState.hasError
                  ? l10n.errorGenericLoadFailed
                  : state?.configured == true
                  ? l10n.cloudLlmConfigured
                  : savedInactive
                  ? l10n.aiCloudSavedInactive
                  : l10n.cloudLlmNotConfigured,
              onTap: _applying ? null : _pickLlm,
            ),
          ),
          Divider(height: t.space24 + 16, color: t.line),
          _LocalOnlySection(
            icon: EnjoyIcons.waveform,
            title: '语音服务（识别与合成）',
            subtitle: '识别视频语音生成字幕；Craft 用它把文本合成练习音频',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AsrLocalComponents(
                  kinds: [
                    ComponentKind.qwenAsrRuntime,
                    ComponentKind.qwenAsrModel,
                    ComponentKind.qwenAlignerModel,
                    ComponentKind.asrRuntime,
                    ComponentKind.asrModel,
                  ],
                  allowArchiveImport: true,
                ),
                const SizedBox(height: 12),
                const LiveEngineSelector(),
                const _OptionalComponentsGroup(),
                const SizedBox(height: 6),
                Text(
                  '合成使用 Windows 系统自带语音，无需下载；音色跟随系统语音包。',
                  style: tt.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: t.space16),
          Row(
            children: [
              Icon(EnjoyIcons.lock, size: 16, color: t.ink3),
              SizedBox(width: t.space8),
              Expanded(
                child: Text(
                  l10n.settingsAiProvidersPrivacyNotice,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tt.bodySmall?.copyWith(color: t.ink3, height: 1.3),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Header + body without the local/cloud toggle — for the speech card, which
/// is local-only since ADR-0106 dropped the Azure cloud speech block.
class _LocalOnlySection extends StatelessWidget {
  const _LocalOnlySection({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Icon(icon, size: 19, color: cs.onSurfaceVariant),
            ),
            SizedBox(width: t.space12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: tt.titleSmall?.copyWith(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: t.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: tt.bodySmall?.copyWith(color: t.ink3, height: 1.35),
                  ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: t.space12),
        child,
      ],
    );
  }
}

/// Collapsible "可选增强组件" group — optional engines (vocal separation,
/// transcript matching) that don't affect recognition when absent. Collapsed
/// by default so the required rows stay the visual focus.
class _OptionalComponentsGroup extends StatefulWidget {
  const _OptionalComponentsGroup();

  @override
  State<_OptionalComponentsGroup> createState() =>
      _OptionalComponentsGroupState();
}

class _OptionalComponentsGroupState extends State<_OptionalComponentsGroup> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(top: 4),
      decoration: ShapeDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(t.radiusTile),
          side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EnjoyPressable(
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  AnimatedRotation(
                    turns: _expanded ? 0.25 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: Icon(
                      EnjoyIcons.chevronRight,
                      size: 16,
                      color: t.ink3,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '可选增强组件',
                    style: tt.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: t.ink,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '2',
                      style: tt.labelSmall?.copyWith(
                        fontSize: 11,
                        color: cs.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '人声分离 · 台本对齐——不装不影响识别，需要时再下载',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.bodySmall?.copyWith(color: t.ink3),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, color: t.line),
                  const AsrLocalComponents(
                    kinds: [
                      ComponentKind.vocalSeparation,
                      ComponentKind.ctcAlignerRuntime,
                      ComponentKind.ctcAlignerModel,
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Fixed-height section: header, engine toggle, and one pane at a time.
class _EngineSection extends StatelessWidget {
  const _EngineSection({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.isLocal,
    required this.onChanged,
    required this.localBody,
    required this.cloudBody,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool isLocal;
  final ValueChanged<bool>? onChanged;
  final Widget localBody;
  final Widget cloudBody;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    final l10n = AppLocalizations.of(context)!;
    final localSeg = EnjoySegment<bool>(
      value: true,
      label: l10n.aiSettingsLocalTab,
    );
    final cloudSeg = EnjoySegment<bool>(
      value: false,
      label: l10n.aiSettingsCloudTab,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.55),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Icon(icon, size: 19, color: cs.onSurfaceVariant),
            ),
            SizedBox(width: t.space12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: tt.titleSmall?.copyWith(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: t.ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: tt.bodySmall?.copyWith(color: t.ink3, height: 1.35),
                  ),
                ],
              ),
            ),
          ],
        ),
        SizedBox(height: t.space12),
        EnjoySegmentedControl<bool>(
          segments: [localSeg, cloudSeg],
          value: isLocal,
          onChanged: onChanged,
          compact: true,
        ),
        SizedBox(height: t.space12),
        SizedBox(
          height: 172,
          child: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: isLocal ? localBody : cloudBody,
            ),
          ),
        ),
      ],
    );
  }
}

/// Compact cloud service box: summary + state badge + chevron.
class _CloudBox extends StatelessWidget {
  const _CloudBox({
    required this.title,
    required this.meta,
    required this.configured,
    required this.status,
    this.onTap,
  });

  final String title;
  final String meta;
  final bool configured;
  final String status;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    return EnjoyPressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(t.radiusTile),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: ShapeDecoration(
          color: cs.primaryContainer.withValues(alpha: 0.18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(t.radiusTile),
            side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
          ),
        ),
        child: Row(
          children: [
            Icon(EnjoyIcons.cloud, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(color: t.ink3),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: configured
                    ? cs.primaryContainer.withValues(alpha: 0.6)
                    : cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                status,
                style: tt.labelSmall?.copyWith(
                  fontSize: 11,
                  color: configured ? cs.onPrimaryContainer : t.ink3,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Icon(EnjoyIcons.caretUpDown, size: 18, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// Standalone route wrapper (deep links keep working); the settings page
/// embeds [AiEnginesBody] directly instead of linking to this screen.
class AiProvidersScreen extends StatelessWidget {
  const AiProvidersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final t = EnjoyThemeTokens.of(context);
    return EnjoyPage(
      kind: EnjoyPageKind.hub,
      title: l10n.settingsAiProvidersTitle,
      showBack: true,
      body: (context, metrics) => ListView(
        padding: metrics.padding(top: t.space16, bottom: t.space32),
        children: const [AiEnginesBody()],
      ),
    );
  }
}
