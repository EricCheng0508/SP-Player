import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_modal.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/data/db/settings_keys.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

bool _wizardShownThisSession = false;

Future<void> maybeShowSetupWizard(BuildContext context, WidgetRef ref) async {
  if (_wizardShownThisSession) return;
  try {
    final db = ref.read(appDatabaseProvider);
    final completed = await db.settingsDao.readSetting(
      SettingsKeys.setupWizardCompletedV1,
    );
    if (completed == true) return;
    await ref.read(componentRootSettingProvider.future);
    if (!context.mounted) return;
    final installed = ref.read(componentInstalledProvider);
    final modelsInstalled =
        installed[ComponentKind.qwenAsrModel] == true &&
        installed[ComponentKind.qwenAlignerModel] == true;
    final readiness = ref.read(qwenAsrReadinessProvider);
    if (modelsInstalled &&
        !readiness.isLoading &&
        readiness.asData?.value.isReady == true) {
      await db.settingsDao.writeSetting(
        SettingsKeys.setupWizardCompletedV1,
        true,
      );
      return;
    }
    _wizardShownThisSession = true;
    if (!context.mounted) return;
    await showEnjoyDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const SetupWizardDialog(),
    );
  } on Object {}
}

class SetupWizardDialog extends ConsumerStatefulWidget {
  const SetupWizardDialog({super.key});

  @override
  ConsumerState<SetupWizardDialog> createState() => _SetupWizardDialogState();
}

class _SetupWizardDialogState extends ConsumerState<SetupWizardDialog> {
  int _step = 0;
  bool _localTranslation = false;
  bool _finishing = false;

  bool get _ready {
    final root = ref.read(componentRootSettingProvider);
    if (root.isLoading || root.hasError) return false;
    final installed = ref.read(componentInstalledProvider);
    final readiness = ref.read(qwenAsrReadinessProvider);
    return !readiness.isLoading &&
        readiness.asData?.value.isReady == true &&
        installed[ComponentKind.qwenAsrModel] == true &&
        installed[ComponentKind.qwenAlignerModel] == true &&
        (!_localTranslation ||
            installed[ComponentKind.mtRuntime] == true &&
                installed[ComponentKind.mtModel] == true);
  }

  Future<void> _finish() async {
    if (_finishing || !_ready) return;
    setState(() => _finishing = true);
    try {
      if (_localTranslation)
        await ref.read(cloudLlmConfigActionsProvider).useLocal();
      if (!mounted) return;
      await ref
          .read(appDatabaseProvider)
          .settingsDao
          .writeSetting(SettingsKeys.setupWizardCompletedV1, true);
      if (mounted) Navigator.of(context).pop();
    } on Object {
      if (mounted)
        if (mounted)
          AppNotice.error(
            context,
            AppLocalizations.of(context)!.errorGenericLoadFailed,
          );
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    if (_step == 1) {
      final root = ref.watch(componentRootSettingProvider);
      if (!root.isLoading && !root.hasError)
        ref.watch(componentInstalledProvider);
      ref.watch(qwenAsrReadinessProvider);
    }
    final ready = _step == 1 && _ready;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.qwenSetupTitle, style: theme.textTheme.headlineSmall),
              const SizedBox(height: 4),
              Text(l10n.qwenSetupDescription, style: theme.textTheme.bodySmall),
              const SizedBox(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: _step == 0
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              l10n.qwenSetupTranslation,
                              style: theme.textTheme.titleMedium,
                            ),
                            RadioListTile<bool>(
                              value: false,
                              groupValue: _localTranslation,
                              onChanged: (value) =>
                                  setState(() => _localTranslation = value!),
                              title: Text(l10n.qwenSetupCloud),
                              subtitle: Text(l10n.qwenSetupCloudDescription),
                            ),
                            RadioListTile<bool>(
                              value: true,
                              groupValue: _localTranslation,
                              onChanged: (value) =>
                                  setState(() => _localTranslation = value!),
                              title: Text(l10n.qwenSetupLocal),
                              subtitle: Text(l10n.qwenSetupLocalDescription),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              l10n.qwenSetupInstall,
                              style: theme.textTheme.titleMedium,
                            ),
                            const SizedBox(height: 12),
                            const AsrLocalComponents(
                              kinds: [
                                ComponentKind.qwenAsrModel,
                                ComponentKind.qwenAlignerModel,
                              ],
                            ),
                            if (_localTranslation) ...[
                              const SizedBox(height: 12),
                              const AsrLocalComponents(
                                kinds: [
                                  ComponentKind.mtRuntime,
                                  ComponentKind.mtModel,
                                ],
                                allowArchiveImport: true,
                              ),
                            ],
                            const SizedBox(height: 12),
                            Text(
                              ready
                                  ? l10n.qwenSetupReady
                                  : l10n.qwenSetupWaiting,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: _finishing
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(l10n.qwenSetupLater),
                  ),
                  if (_step == 1)
                    TextButton(
                      onPressed: _finishing
                          ? null
                          : () => setState(() => _step = 0),
                      child: Text(l10n.qwenSetupBack),
                    ),
                  FilledButton(
                    onPressed: _finishing
                        ? null
                        : _step == 0
                        ? () => setState(() => _step = 1)
                        : ready
                        ? _finish
                        : null,
                    child: Text(
                      _step == 0 ? l10n.qwenSetupNext : l10n.qwenSetupFinish,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
