import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_modal.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/asr/application/asr_failure_messages.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

int componentUnitRowBuildCount = 0;
int componentSectionBuildCount = 0;

final _kindInstalledProvider = Provider.family<bool, ComponentKind>(
  (ref, kind) =>
      ref.watch(componentInstalledProvider.select((map) => map[kind] == true)),
);

final _kindProgressProvider =
    Provider.family<ComponentProgress?, ComponentKind>(
      (ref, kind) =>
          ref.watch(componentProgressProvider.select((map) => map[kind])),
    );

class AsrLocalComponents extends ConsumerStatefulWidget {
  const AsrLocalComponents({
    super.key,
    this.kinds = const [],
    this.onChanged,
    this.allowArchiveImport = false,
  });

  final List<ComponentKind> kinds;
  final VoidCallback? onChanged;
  final bool allowArchiveImport;

  @override
  ConsumerState<AsrLocalComponents> createState() => _AsrLocalComponentsState();
}

class _AsrLocalComponentsState extends ConsumerState<AsrLocalComponents> {
  final Set<String> _operations = {};
  final Set<String> _cancelled = {};
  bool _checking = false;

  bool get _qwen => widget.kinds.any(
    (kind) => const {
      ComponentKind.qwenAsrRuntime,
      ComponentKind.qwenAsrModel,
      ComponentKind.qwenAlignerModel,
    }.contains(kind),
  );

  bool get _translation => widget.kinds.any(
    (kind) =>
        const {ComponentKind.mtRuntime, ComponentKind.mtModel}.contains(kind),
  );

  List<_ComponentUnit> get _units {
    final kinds = {
      ...widget.kinds,
      if (_qwen) ComponentKind.qwenAsrModel,
      if (_qwen) ComponentKind.qwenAlignerModel,
      if (_translation) ComponentKind.mtRuntime,
      if (_translation) ComponentKind.mtModel,
    };
    final units = <_ComponentUnit>[];
    final byId = <String, _ComponentUnit>{};
    for (final spec in kComponentSpecs) {
      if (!kinds.contains(spec.kind) || spec.isBundled) continue;
      final id = spec.uiGroupId ?? spec.kind.name;
      final unit = byId[id];
      if (unit == null) {
        final next = _ComponentUnit(id, [spec]);
        byId[id] = next;
        units.add(next);
      } else {
        unit.specs.add(spec);
      }
    }
    return units;
  }

  Set<ComponentKind> get _displayedKinds => {
    for (final unit in _units)
      for (final spec in unit.specs) spec.kind,
  };

  void _refresh() {
    if (!mounted) return;
    ref.invalidate(componentInstalledProvider);
    ref.invalidate(qwenAsrReadinessProvider);
    widget.onChanged?.call();
  }

  Future<void> _installUnit(_ComponentUnit unit, {bool archive = false}) async {
    final map = ref.read(componentProgressProvider);
    if (_operations.contains(unit.id) || unit.activeProgress(map) != null)
      return;
    setState(() => _operations.add(unit.id));
    _cancelled.remove(unit.id);
    final l10n = AppLocalizations.of(context)!;
    ComponentSpec? current;
    try {
      await ref.read(componentRootSettingProvider.future);
      if (!mounted) return;
      final store = ref.read(componentStoreProvider);
      final notifier = ref.read(componentProgressProvider.notifier);
      for (final spec in unit.specs) {
        if (_cancelled.contains(unit.id)) break;
        if (store.isInstalled(spec)) continue;
        if (archive && (!spec.extract || spec.files.isEmpty)) continue;
        current = spec;
        String? path;
        if (archive) {
          final picked = await FilePicker.pickFile(
            type: FileType.custom,
            allowedExtensions: ['zip'],
          );
          path = picked?.path;
          if (path == null || !mounted) return;
        }
        notifier.update(
          spec.kind,
          ComponentProgress(
            phase: archive
                ? ComponentDownloadPhase.extracting
                : ComponentDownloadPhase.downloading,
            fileLabel: spec.displayName,
          ),
        );
        void update(ComponentProgress progress) {
          notifier.update(spec.kind, progress);
        }

        if (archive) {
          await store.importArchive(spec, path!, update);
          break;
        }
        await store.install(spec, update);
      }
    } on Object catch (error, stack) {
      logNamed(
        'local.components',
      ).warning('component installation failed', error, stack);
      if (mounted && current != null) {
        final notifier = ref.read(componentProgressProvider.notifier);
        final previous = ref.read(componentProgressProvider)[current.kind];
        notifier.update(
          current.kind,
          ComponentProgress(
            phase: ComponentDownloadPhase.failed,
            fileLabel: previous?.fileLabel ?? current.displayName,
            receivedBytes: previous?.receivedBytes ?? 0,
            totalBytes: previous?.totalBytes ?? 0,
            error: _cancelled.contains(unit.id)
                ? l10n.localComponentCancelled
                : l10n.localComponentInstallFailed,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _operations.remove(unit.id));
        _refresh();
      }
    }
  }

  void _cancelUnit(_ComponentUnit unit) {
    _cancelled.add(unit.id);
    final store = ref.read(componentStoreProvider);
    for (final spec in unit.specs) {
      store.cancel(spec.kind);
    }
  }

  Future<void> _deleteUnit(_ComponentUnit unit) async {
    if (_operations.contains(unit.id)) return;
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showEnjoyConfirmDialog(
      context: context,
      title: l10n.localComponentDeleteTitle(unit.label(l10n)),
      message: l10n.localComponentDeleteDescription,
      confirmLabel: l10n.localComponentDelete,
      cancelLabel: l10n.localComponentCancel,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _operations.add(unit.id));
    try {
      await ref.read(componentRootSettingProvider.future);
      if (!mounted) return;
      final store = ref.read(componentStoreProvider);
      for (final spec in unit.specs) {
        if (!spec.isBundled && store.isInstalled(spec))
          await store.remove(spec);
      }
    } on Object catch (error, stack) {
      logNamed(
        'local.components',
      ).warning('component removal failed', error, stack);
      if (mounted) AppNotice.error(context, l10n.errorGenericLoadFailed);
    } finally {
      if (mounted) {
        setState(() => _operations.remove(unit.id));
        _refresh();
      }
    }
  }

  Future<void> _checkQwen({bool restart = false}) async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final service = await ref.read(qwenAsrServiceProvider.future);
      if (!mounted) return;
      if (restart) {
        await service.restart();
      } else {
        for (final kind in [
          ComponentKind.qwenAsrModel,
          ComponentKind.qwenAlignerModel,
        ]) {
          await service.store.verifyInstalled(specOf(kind));
        }
      }
    } on QwenAsrFailure catch (error) {
      if (mounted)
        AppNotice.error(
          context,
          asrMessageForKey(AppLocalizations.of(context)!, error.messageKey),
        );
    } on Object catch (error, stack) {
      logNamed(
        'local.components',
      ).warning('Qwen verification failed', error, stack);
      if (mounted)
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.errorGenericLoadFailed,
        );
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    componentSectionBuildCount++;
    final l10n = AppLocalizations.of(context)!;
    final root = ref.watch(componentRootSettingProvider);
    if (root.isLoading) return Text(l10n.loading);
    if (root.hasError) return Text(l10n.errorGenericLoadFailed);
    ref.listen(componentProgressProvider, (previous, next) {
      if (next.entries.any(
        (entry) =>
            entry.value.phase == ComponentDownloadPhase.done &&
            previous?[entry.key]?.phase != ComponentDownloadPhase.done,
      )) {
        ref.invalidate(componentInstalledProvider);
        ref.invalidate(qwenAsrReadinessProvider);
      }
    });
    if (_qwen) {
      ref.listen(qwenAsrReadinessProvider, (previous, next) {
        if (next.asData?.value.isReady == true &&
            previous?.asData?.value.isReady != true &&
            !(ref.read(
                      componentInstalledProvider,
                    )[ComponentKind.qwenAsrModel] ==
                    true &&
                ref.read(
                      componentInstalledProvider,
                    )[ComponentKind.qwenAlignerModel] ==
                    true)) {
          ref.invalidate(componentInstalledProvider);
          ref.invalidate(qwenAsrReadinessProvider);
        }
      });
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_qwen)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              l10n.qwenRuntimeBundled,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        for (final unit in _units)
          _ComponentUnitRow(
            key: ValueKey(unit.id),
            unit: unit,
            allowArchiveImport: widget.allowArchiveImport,
            busyInstalling: _operations.contains(unit.id),
            checking: _checking,
            onInstall: () => _installUnit(unit),
            onImportArchive: () => _installUnit(unit, archive: true),
            onCancel: () => _cancelUnit(unit),
            onDelete: () => _deleteUnit(unit),
          ),
        if (_qwen)
          _QwenReadiness(
            checking: _checking,
            operationsActive: _operations.isNotEmpty,
            displayedKinds: _displayedKinds,
            onVerify: () => _checkQwen(),
            onRetry: () => _checkQwen(restart: true),
          ),
      ],
    );
  }
}

class _QwenReadiness extends ConsumerWidget {
  const _QwenReadiness({
    required this.checking,
    required this.operationsActive,
    required this.displayedKinds,
    required this.onVerify,
    required this.onRetry,
  });

  final bool checking;
  final bool operationsActive;
  final Set<ComponentKind> displayedKinds;
  final VoidCallback onVerify;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final readiness = ref.watch(qwenAsrReadinessProvider);
    final modelsInstalled =
        ref.watch(_kindInstalledProvider(ComponentKind.qwenAsrModel)) &&
        ref.watch(_kindInstalledProvider(ComponentKind.qwenAlignerModel));
    final transferring = ref.watch(
      componentProgressProvider.select(
        (map) => map.entries.any(
          (entry) =>
              displayedKinds.contains(entry.key) &&
              (entry.value.phase == ComponentDownloadPhase.downloading ||
                  entry.value.phase == ComponentDownloadPhase.extracting),
        ),
      ),
    );
    final value = readiness.isLoading ? null : readiness.asData?.value;
    final ready = modelsInstalled && value?.isReady == true;
    final loading =
        checking || readiness.isLoading || value?.errorKey == null && !ready;
    final status = loading
        ? l10n.qwenLoading
        : ready
        ? l10n.liveEngineReady
        : l10n.liveEngineLoadFailed;
    final devices = value?.health;
    final hardware = ready
        ? l10n.qwenHardware(
            '${devices?['asr_device'] ?? '—'}',
            '${devices?['aligner_device'] ?? '—'}',
          )
        : null;
    final busy = checking || operationsActive || transferring;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.qwenLoadStatus(status), style: theme.textTheme.bodySmall),
        if (!loading && value?.errorKey != null)
          Text(
            asrMessageForKey(l10n, value!.errorKey),
            style: theme.textTheme.bodySmall,
          ),
        if (hardware != null)
          Tooltip(
            message: hardware,
            child: Text(
              hardware,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (!modelsInstalled)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: busy ? null : onVerify,
              child: Text(l10n.qwenVerifyFiles),
            ),
          )
        else if (!ready && !loading)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: busy ? null : onRetry,
              child: Text(l10n.qwenRetryLoading),
            ),
          ),
      ],
    );
  }
}

class _ComponentUnitRow extends ConsumerWidget {
  const _ComponentUnitRow({
    super.key,
    required this.unit,
    required this.allowArchiveImport,
    required this.busyInstalling,
    required this.checking,
    required this.onInstall,
    required this.onImportArchive,
    required this.onCancel,
    required this.onDelete,
  });

  final _ComponentUnit unit;
  final bool allowArchiveImport;
  final bool busyInstalling;
  final bool checking;
  final VoidCallback onInstall;
  final VoidCallback onImportArchive;
  final VoidCallback onCancel;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    componentUnitRowBuildCount++;
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final installed = <ComponentKind, bool>{
      for (final spec in unit.specs)
        spec.kind: ref.watch(_kindInstalledProvider(spec.kind)),
    };
    final progressByKind = <ComponentKind, ComponentProgress?>{
      for (final spec in unit.specs)
        spec.kind: ref.watch(_kindProgressProvider(spec.kind)),
    };
    final complete = unit.specs.every((spec) => installed[spec.kind] == true);
    final partial = unit.specs.any((spec) => installed[spec.kind] == true);
    final installable = unit.specs
        .where((spec) => installed[spec.kind] != true)
        .every((spec) => spec.available);
    final active = unit.activeProgress(progressByKind);
    final failed = complete ? null : unit.failedProgress(progressByKind);
    final busy = active != null || busyInstalling;
    final progress = active?.$2 ?? failed?.$2;
    final detail = progress == null
        ? null
        : [
            (active ?? failed)!.$1.displayName,
            if (progress.fileLabel.isNotEmpty) progress.fileLabel,
            '${_formatBytes(progress.receivedBytes)} / ${_formatBytes(progress.totalBytes)}',
            if (progress.speedBps != null)
              '${_formatBytes(progress.speedBps!)}/s',
          ].join(' · ');
    final status = complete
        ? l10n.localComponentVerified
        : partial
        ? l10n.localComponentPartial
        : l10n.localComponentMissing;
    final note = unit.note(l10n);
    final archive =
        allowArchiveImport &&
        installable &&
        unit.specs.any(
          (spec) =>
              spec.extract &&
              spec.files.isNotEmpty &&
              installed[spec.kind] != true,
        );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                complete ? EnjoyIcons.checkCircle : EnjoyIcons.download,
                size: 22,
                color: complete
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(unit.label(l10n), style: theme.textTheme.bodyMedium),
                    if (note != null)
                      Text(
                        note,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.35,
                        ),
                      ),
                    Text(
                      '$status · ${unit.sizeHint(l10n)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (busy)
                TextButton(
                  onPressed: active == null ? null : onCancel,
                  child: Text(l10n.localComponentCancel),
                )
              else if (complete)
                IconButton(
                  tooltip: l10n.localComponentDelete,
                  icon: const Icon(EnjoyIcons.delete),
                  onPressed: onDelete,
                )
              else if (!installable)
                Text(
                  l10n.localComponentNotPublished,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                )
              else
                FilledButton.tonal(
                  onPressed: checking ? null : onInstall,
                  child: Text(
                    failed != null
                        ? l10n.retry
                        : partial
                        ? l10n.localComponentResume
                        : l10n.localComponentDownload,
                  ),
                ),
            ],
          ),
          if (busy) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: active?.$2.fraction),
          ],
          if (detail != null)
            Tooltip(
              message: detail,
              child: Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (failed != null)
            Text(
              l10n.localComponentFailure(
                failed.$2.error ?? l10n.localComponentInstallFailed,
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          if (!busy && !complete && archive)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: onImportArchive,
                child: Text(l10n.liveEngineImportZip),
              ),
            ),
        ],
      ),
    );
  }
}

class _ComponentUnit {
  _ComponentUnit(this.id, this.specs);
  final String id;
  final List<ComponentSpec> specs;
  String label(AppLocalizations l10n) => switch (id) {
    'qwenAsr' => l10n.qwenModelGroup,
    'localTranslation' => l10n.localTranslationGroup,
    _ => specs.first.uiGroupLabel ?? specs.first.displayName,
  };
  String sizeHint(AppLocalizations l10n) => id == 'localTranslation'
      ? l10n.localTranslationGroupSize
      : specs.first.uiGroupSizeHint ?? specs.first.sizeHint;
  String? note(AppLocalizations l10n) => switch (id) {
    'asrRuntime' => l10n.aiComponentsAsrRuntimeNote,
    'asrModel' => l10n.aiComponentsAsrModelNote,
    'qwenAsr' => l10n.aiComponentsQwenAsrNote,
    'localTranslation' => l10n.aiComponentsLocalTranslationNote,
    _ => null,
  };

  (ComponentSpec, ComponentProgress)? activeProgress(
    Map<ComponentKind, ComponentProgress?> map,
  ) {
    for (final spec in specs) {
      final value = map[spec.kind];
      if (value != null &&
          (value.phase == ComponentDownloadPhase.downloading ||
              value.phase == ComponentDownloadPhase.extracting))
        return (spec, value);
    }
    return null;
  }

  (ComponentSpec, ComponentProgress)? failedProgress(
    Map<ComponentKind, ComponentProgress?> map,
  ) {
    for (final spec in specs) {
      final value = map[spec.kind];
      if (value?.phase == ComponentDownloadPhase.failed) return (spec, value!);
    }
    return null;
  }
}

String _formatBytes(int bytes) {
  if (bytes >= 1000000000)
    return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
  if (bytes >= 1000000) return '${(bytes / 1000000).toStringAsFixed(1)} MB';
  if (bytes >= 1000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
  return '$bytes B';
}
