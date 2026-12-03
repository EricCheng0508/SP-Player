import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/core/notices/app_notice.dart';
import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/widgets/enjoy_modal.dart';
import 'package:enjoy_player/features/local_components/application/component_runtime_controller.dart';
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
  final Set<String> _verifying = {};

  bool get _qwen => widget.kinds.any(
    (kind) => const {
      ComponentKind.qwenAsrRuntime,
      ComponentKind.qwenAsrModel,
      ComponentKind.qwenAlignerModel,
    }.contains(kind),
  );
  bool get _whisper => widget.kinds.any(
    (kind) =>
        const {ComponentKind.asrRuntime, ComponentKind.asrModel}.contains(kind),
  );
  bool get _translation => widget.kinds.any(
    (kind) =>
        const {ComponentKind.mtRuntime, ComponentKind.mtModel}.contains(kind),
  );

  List<_ComponentUnit> get _units {
    final kinds = {
      ...widget.kinds,
      if (_qwen) ComponentKind.qwenAsrRuntime,
      if (_translation) ComponentKind.mtRuntime,
      if (_translation) ComponentKind.mtModel,
    };
    final units = <_ComponentUnit>[];
    final byId = <String, _ComponentUnit>{};
    for (final spec in kComponentSpecs) {
      if (!kinds.contains(spec.kind)) continue;
      final id = spec.uiGroupId ?? spec.kind.name;
      final existing = byId[id];
      if (existing == null) {
        final next = _ComponentUnit(id, [spec]);
        byId[id] = next;
        units.add(next);
      } else {
        existing.specs.add(spec);
      }
    }
    return units;
  }

  void _refresh({bool runtime = false}) {
    if (!mounted) return;
    ref.invalidate(componentInstalledProvider);
    if (runtime) ref.invalidate(componentRuntimeVersionProvider);
    widget.onChanged?.call();
  }

  Future<void> _installUnit(
    _ComponentUnit unit, {
    bool archive = false,
    bool update = false,
  }) async {
    if (_operations.contains(unit.id) ||
        unit.activeProgress(ref.read(componentProgressProvider)) != null) {
      return;
    }
    final l10n = AppLocalizations.of(context)!;
    if (update && !archive) {
      final confirmed = await showEnjoyConfirmDialog(
        context: context,
        title: l10n.componentsUpdateTitle,
        message: l10n.componentsUpdateDescription,
        confirmLabel: l10n.componentsUpdateRuntime,
        cancelLabel: l10n.localComponentCancel,
      );
      if (!confirmed || !mounted || _operations.contains(unit.id)) return;
    }
    setState(() => _operations.add(unit.id));
    _cancelled.remove(unit.id);
    ComponentSpec? current;
    try {
      await ref.read(componentRootSettingProvider.future);
      if (!mounted) return;
      final store = ref.read(componentStoreProvider);
      final notifier = ref.read(componentProgressProvider.notifier);
      for (final spec in unit.specs) {
        if (_cancelled.contains(unit.id)) break;
        if (spec.isBundled) continue;
        final runtime = spec.kind == ComponentKind.asrRuntime;
        if (store.isInstalled(spec) && !(runtime && (update || archive))) {
          continue;
        }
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
        void progress(ComponentProgress value) =>
            notifier.update(spec.kind, value);
        if (runtime) {
          await store.updateRuntime(
            ref.read(componentRuntimeControllerProvider).release,
            progress,
            archivePath: path,
          );
        } else if (archive) {
          await store.importArchive(spec, path!, progress);
        } else {
          await store.install(spec, progress);
        }
        if (archive) break;
      }
    } on Object catch (error, stack) {
      logNamed(
        'local.components',
      ).warning('component installation failed', error, stack);
      if (mounted && current != null) {
        final previous = ref.read(componentProgressProvider)[current.kind];
        final message =
            _cancelled.contains(unit.id) ||
                error is ComponentUpdateCancelledException
            ? l10n.localComponentCancelled
            : error is RuntimeInUseException
            ? l10n.componentsRuntimeInUse
            : current.kind == ComponentKind.asrRuntime
            ? l10n.componentsRuntimeUpdateFailed
            : l10n.localComponentInstallFailed;
        ref
            .read(componentProgressProvider.notifier)
            .update(
              current.kind,
              ComponentProgress(
                phase: ComponentDownloadPhase.failed,
                fileLabel: previous?.fileLabel ?? current.displayName,
                receivedBytes: previous?.receivedBytes ?? 0,
                totalBytes: previous?.totalBytes ?? 0,
                error: message,
              ),
            );
      }
    } finally {
      if (mounted) {
        setState(() => _operations.remove(unit.id));
        _refresh(runtime: unit.isRuntime);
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

  Future<void> _verifyUnit(_ComponentUnit unit) async {
    if (_operations.contains(unit.id) ||
        unit.activeProgress(ref.read(componentProgressProvider)) != null) {
      return;
    }
    setState(() {
      _operations.add(unit.id);
      _verifying.add(unit.id);
    });
    try {
      await ref.read(componentRootSettingProvider.future);
      if (!mounted) return;
      final store = ref.read(componentStoreProvider);
      var verified = true;
      for (final spec in unit.specs) {
        verified = await store.verifyInstalled(spec) && verified;
      }
      if (!verified && mounted) {
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.componentsVerifyFailed,
        );
      }
    } on Object catch (error, stack) {
      logNamed(
        'local.components',
      ).warning('component verification failed', error, stack);
      if (mounted) {
        AppNotice.error(
          context,
          AppLocalizations.of(context)!.componentsVerifyFailed,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _operations.remove(unit.id);
          _verifying.remove(unit.id);
        });
        _refresh(runtime: unit.isRuntime);
      }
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
    if (!confirmed || !mounted || _operations.contains(unit.id)) return;
    setState(() => _operations.add(unit.id));
    try {
      await ref.read(componentRootSettingProvider.future);
      if (!mounted) return;
      final store = ref.read(componentStoreProvider);
      for (final spec in unit.specs) {
        if (!spec.isBundled) await store.remove(spec);
      }
    } on Object catch (error, stack) {
      logNamed(
        'local.components',
      ).warning('component removal failed', error, stack);
      if (mounted) AppNotice.error(context, l10n.errorGenericLoadFailed);
    } finally {
      if (mounted) {
        setState(() => _operations.remove(unit.id));
        _refresh(runtime: unit.isRuntime);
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
      for (final entry in next.entries) {
        if (entry.value.phase == ComponentDownloadPhase.done &&
            previous?[entry.key]?.phase != ComponentDownloadPhase.done) {
          ref.invalidate(componentInstalledProvider);
          if (entry.key == ComponentKind.asrRuntime) {
            ref.invalidate(
              componentRuntimeVersionProvider(ComponentKind.asrRuntime),
            );
          }
        }
      }
    });
    Widget row(_ComponentUnit unit) => _ComponentUnitRow(
      key: ValueKey(unit.id),
      unit: unit,
      allowArchiveImport: widget.allowArchiveImport,
      busyInstalling: _operations.contains(unit.id),
      verifying: _verifying.contains(unit.id),
      onInstall: () => _installUnit(unit),
      onUpdate: () => _installUnit(unit, update: true),
      onImportArchive: () => _installUnit(unit, archive: true),
      onCancel: () => _cancelUnit(unit),
      onVerify: () => _verifyUnit(unit),
      onDelete: () => _deleteUnit(unit),
    );
    final units = _units;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_whisper || _qwen) ...[
          const _ComponentUsageMap(),
          const SizedBox(height: 12),
        ],
        if (_whisper) ...[
          _ComponentGroup(
            title: l10n.componentsWhisperGroup,
            hint: l10n.componentsWhisperHint,
          ),
          const _RuntimeUpdateCheck(),
          for (final unit in units.where((u) => u.isWhisper)) row(unit),
        ],
        if (_qwen) ...[
          _ComponentGroup(
            title: l10n.componentsQwenGroup,
            hint: l10n.componentsQwenHint,
          ),
          for (final unit in units.where((u) => u.isQwen)) row(unit),
        ],
        for (final unit in units.where((u) => !u.isWhisper && !u.isQwen))
          row(unit),
        if (_whisper || _qwen)
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Text(
              l10n.componentsSafetyHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class _ComponentGroup extends StatelessWidget {
  const _ComponentGroup({required this.title, required this.hint});
  final String title;
  final String hint;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(hint, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );
}

class _ComponentUsageMap extends StatelessWidget {
  const _ComponentUsageMap();
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    Widget card(String label, String engine) => Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          const SizedBox(height: 3),
          Text(
            engine,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final cards = [
          card(l10n.componentsUsageOffline, 'Whisper large-v3-turbo'),
          card(l10n.componentsUsageLive, 'Qwen3-ASR 1.7B'),
          card(l10n.componentsUsageScore, 'Qwen3-ASR + ForcedAligner'),
        ];
        if (constraints.maxWidth < 640) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                cards[i],
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: cards[i]),
            ],
          ],
        );
      },
    );
  }
}

class _RuntimeUpdateCheck extends ConsumerWidget {
  const _RuntimeUpdateCheck();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(componentRuntimeControllerProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: state.checking
              ? null
              : ref
                    .read(componentRuntimeControllerProvider.notifier)
                    .checkForUpdates,
          icon: const Icon(EnjoyIcons.refresh, size: 18),
          label: Text(
            state.checking
                ? l10n.componentsCheckingUpdates
                : l10n.componentsCheckUpdates,
          ),
        ),
        if (state.error != null)
          Text(
            l10n.componentsUpdateCheckFailed,
            style: Theme.of(context).textTheme.bodySmall,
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
    required this.verifying,
    required this.onInstall,
    required this.onUpdate,
    required this.onImportArchive,
    required this.onCancel,
    required this.onVerify,
    required this.onDelete,
  });
  final _ComponentUnit unit;
  final bool allowArchiveImport;
  final bool busyInstalling;
  final bool verifying;
  final VoidCallback onInstall;
  final VoidCallback onUpdate;
  final VoidCallback onImportArchive;
  final VoidCallback onCancel;
  final VoidCallback onVerify;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    componentUnitRowBuildCount++;
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final installed = {
      for (final spec in unit.specs)
        spec.kind: ref.watch(_kindInstalledProvider(spec.kind)),
    };
    final progressMap = {
      for (final spec in unit.specs)
        spec.kind: ref.watch(_kindProgressProvider(spec.kind)),
    };
    final complete = unit.specs.every((spec) => installed[spec.kind] == true);
    final partial = unit.specs.any((spec) => installed[spec.kind] == true);
    final active = unit.activeProgress(progressMap);
    final failed =
        unit.specs.first.kind == ComponentKind.asrRuntime || !complete
        ? unit.failedProgress(progressMap)
        : null;
    final busy = active != null || busyInstalling;
    final installable = unit.specs
        .where((spec) => installed[spec.kind] != true)
        .every((spec) => spec.available);
    final bundled = unit.specs.every((spec) => spec.isBundled);
    final runtime = unit.specs.first.kind == ComponentKind.asrRuntime;
    final version = unit.isRuntime
        ? ref.watch(componentRuntimeVersionProvider(unit.specs.first.kind))
        : null;
    final release = runtime
        ? ref.watch(componentRuntimeControllerProvider)
        : null;
    final localVersion = version?.asData?.value?.runtimeVersion;
    final localNumber = int.tryParse(localVersion?.split('-v').last ?? '');
    final availableNumber = int.tryParse(
      release?.release.runtimeVersion.split('-v').last ?? '',
    );
    final current =
        localVersion != null && localVersion == release?.release.runtimeVersion;
    final newer =
        localNumber != null &&
        availableNumber != null &&
        localNumber > availableNumber;
    final updateAvailable =
        runtime && complete && !current && !newer && version?.isLoading != true;
    final progress = active?.$2 ?? failed?.$2;
    final archive =
        allowArchiveImport &&
        !bundled &&
        unit.specs.any(
          (spec) =>
              spec.extract &&
              spec.files.isNotEmpty &&
              (runtime || installed[spec.kind] != true),
        );
    final detail = progress == null
        ? null
        : [
            (active ?? failed)!.$1.displayName,
            if (progress.fileLabel.isNotEmpty) progress.fileLabel,
            '${_formatBytes(progress.receivedBytes)} / ${_formatBytes(progress.totalBytes)}',
            if (progress.speedBps != null)
              '${_formatBytes(progress.speedBps!)}/s',
          ].join(' · ');
    final status = bundled
        ? complete
              ? l10n.componentsBundledStatus
              : l10n.localComponentMissing
        : complete
        ? runtime
              ? l10n.componentsInstalled
              : l10n.localComponentVerified
        : partial
        ? l10n.localComponentPartial
        : l10n.localComponentMissing;
    final note = unit.note(l10n);
    final badge = bundled
        ? l10n.componentsBundledLabel
        : unit.specs.first.kind == ComponentKind.qwenAlignerModel
        ? l10n.componentsScoreOnly
        : unit.specs.first.kind == ComponentKind.qwenAsrModel
        ? l10n.componentsSharedAsr
        : null;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              unit.label(l10n),
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (badge != null)
              Text(
                badge,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(note, style: theme.textTheme.bodySmall),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            bundled
                ? status
                : '$status · ${runtime ? release!.release.spec.sizeHint : unit.sizeHint(l10n)}',
            style: theme.textTheme.bodySmall,
          ),
        ),
        if (unit.isRuntime && complete)
          Text(
            version!.isLoading
                ? l10n.componentsVersionReading
                : localVersion == null
                ? l10n.componentsVersionUnknown
                : l10n.componentsRuntimeInstalled(localVersion),
            style: theme.textTheme.bodySmall,
          ),
        if (runtime)
          Text(
            release!.checkedOnline
                ? l10n.componentsOnlineRelease(release.release.runtimeVersion)
                : l10n.componentsAppRelease(release.release.runtimeVersion),
            style: theme.textTheme.bodySmall,
          ),
        if (runtime && complete && (current || newer))
          Text(
            newer ? l10n.componentsRuntimeNewer : l10n.componentsRuntimeCurrent,
            style: theme.textTheme.bodySmall,
          ),
      ],
    );
    final actions = Wrap(
      spacing: 4,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (bundled)
          Text(l10n.componentsFollowApp, style: theme.textTheme.bodySmall)
        else if (verifying)
          Text(l10n.componentsVerifying, style: theme.textTheme.bodySmall)
        else if (busy)
          TextButton(
            onPressed: active == null ? null : onCancel,
            child: Text(l10n.localComponentCancel),
          )
        else if (updateAvailable)
          FilledButton.tonal(
            onPressed: onUpdate,
            child: Text(
              failed != null
                  ? l10n.retry
                  : localVersion == null
                  ? l10n.componentsRepairRuntime
                  : l10n.componentsUpdateRuntime,
            ),
          )
        else if (complete)
          OutlinedButton(
            onPressed: version?.isLoading == true ? null : onVerify,
            child: Text(l10n.componentsVerify),
          )
        else if (!installable)
          Text(
            l10n.localComponentNotPublished,
            style: theme.textTheme.bodySmall,
          )
        else
          FilledButton.tonal(
            onPressed: onInstall,
            child: Text(
              failed != null
                  ? l10n.retry
                  : partial
                  ? l10n.localComponentResume
                  : l10n.localComponentDownload,
            ),
          ),
        if (!bundled && !busy)
          PopupMenuButton<String>(
            tooltip: l10n.componentsMore,
            icon: const Icon(EnjoyIcons.more),
            onSelected: (action) {
              switch (action) {
                case 'import':
                  onImportArchive();
                case 'verify':
                  onVerify();
                case 'delete':
                  onDelete();
              }
            },
            itemBuilder: (context) => [
              if (archive)
                PopupMenuItem(
                  value: 'import',
                  child: Text(
                    runtime
                        ? l10n.componentsRuntimeImport
                        : l10n.liveEngineImportZip,
                  ),
                ),
              PopupMenuItem(
                value: 'verify',
                child: Text(l10n.componentsVerify),
              ),
              if (complete || partial)
                PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    l10n.localComponentDelete,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
            ],
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final description = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Icon(
                      complete ? EnjoyIcons.checkCircle : EnjoyIcons.download,
                      size: 22,
                      color: complete
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: body),
                  if (constraints.maxWidth >= 520) ...[
                    const SizedBox(width: 12),
                    actions,
                  ],
                ],
              );
              if (constraints.maxWidth >= 520) return description;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  description,
                  Padding(
                    padding: const EdgeInsets.only(left: 34, top: 8),
                    child: actions,
                  ),
                ],
              );
            },
          ),
          if (busy)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(value: active?.$2.fraction),
            ),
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
        ],
      ),
    );
  }
}

class _ComponentUnit {
  _ComponentUnit(this.id, this.specs);
  final String id;
  final List<ComponentSpec> specs;
  bool get isWhisper => const {
    ComponentKind.asrRuntime,
    ComponentKind.asrModel,
  }.contains(specs.first.kind);
  bool get isQwen => const {
    ComponentKind.qwenAsrRuntime,
    ComponentKind.qwenAsrModel,
    ComponentKind.qwenAlignerModel,
  }.contains(specs.first.kind);
  bool get isRuntime => const {
    ComponentKind.asrRuntime,
    ComponentKind.qwenAsrRuntime,
  }.contains(specs.first.kind);
  String label(AppLocalizations l10n) => switch (id) {
    'asrRuntime' => l10n.componentsWhisperRuntime,
    'qwenAsrRuntime' => l10n.componentsQwenRuntime,
    'localTranslation' => l10n.localTranslationGroup,
    _ => specs.first.uiGroupLabel ?? specs.first.displayName,
  };
  String sizeHint(AppLocalizations l10n) => id == 'localTranslation'
      ? l10n.localTranslationGroupSize
      : specs.first.uiGroupSizeHint ?? specs.first.sizeHint;
  String? note(AppLocalizations l10n) => switch (id) {
    'asrRuntime' => l10n.aiComponentsAsrRuntimeNote,
    'asrModel' => l10n.aiComponentsAsrModelNote,
    'qwenAsrRuntime' => l10n.componentsQwenRuntimeNote,
    'qwenAsrModel' => l10n.aiComponentsQwenAsrNote,
    'qwenAlignerModel' => l10n.componentsAlignerNote,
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
              value.phase == ComponentDownloadPhase.extracting)) {
        return (spec, value);
      }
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
  if (bytes >= 1000000000) {
    return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1000000) return '${(bytes / 1000000).toStringAsFixed(1)} MB';
  if (bytes >= 1000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
  return '$bytes B';
}
