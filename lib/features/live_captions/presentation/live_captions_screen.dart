/// Live captions screen: history rail (left) + listening surface (right).
///
/// Mirrors the approved mockup (mockups/live-captions-ui.html): status pill,
/// source chips, translate toggle, bilingual caption cards with the in-flight
/// "listening" placeholder, and a compact engine/latency status bar.
library;

import 'package:enjoy_player/core/theme/live_captions_panel_colors.dart';

import 'package:enjoy_player/core/interaction/enjoy_pressable.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/window/desktop_window.dart'
    show kMainWindowMinimumSize;
import 'package:enjoy_player/features/live_captions/application/live_captions_controller.dart';
import 'package:enjoy_player/features/live_captions/data/live_captions_store.dart';
import 'package:enjoy_player/features/live_captions/application/live_engine_provider.dart';
import 'package:enjoy_player/features/live_captions/presentation/live_engine_selector.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:enjoy_player/features/live_captions/domain/live_caption_models.dart';

class LiveCaptionsScreen extends ConsumerStatefulWidget {
  const LiveCaptionsScreen({super.key});

  @override
  ConsumerState<LiveCaptionsScreen> createState() => _LiveCaptionsScreenState();
}

class _LiveCaptionsScreenState extends ConsumerState<LiveCaptionsScreen> {
  final _scroll = ScrollController();
  bool _selectionMode = false;
  final Set<String> _selectedIds = {};

  LiveCaptionSession? _resolveShown(
    LiveCaptionsState state,
    List<LiveCaptionSession> history,
  ) {
    final id = ref.watch(liveCaptionsViewingIdProvider);
    if (id == null || state.session?.id == id) return state.session;
    for (final s in history) {
      if (s.id == id) return s;
    }
    return state.session;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Entering the page always lands on the home (新会话) view.
      ref.read(liveCaptionsViewingIdProvider.notifier).state = null;
      unawaited(ref.read(liveCaptionsHistoryProvider.notifier).reload());
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<bool> _confirmDelete(BuildContext context) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除会话'),
        content: const Text('确定删除这条会话及其全部字幕记录吗？此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.red.shade600,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    final state = ref.watch(liveCaptionsControllerProvider);
    final historyNotifier = ref.read(liveCaptionsHistoryProvider.notifier);
    final history =
        ref.watch(liveCaptionsHistoryProvider).asData?.value ?? const [];

    final shown = _resolveShown(state, history);
    final viewingId = ref.watch(liveCaptionsViewingIdProvider);
    final listening =
        state.phase == LiveCaptionsPhase.listening ||
        state.phase == LiveCaptionsPhase.starting;
    final inSessionView = viewingId != null && shown != null;

    if (!inSessionView) {
      // 首页：新会话 + 历史会话列表（监听中的会话置顶）。
      return Padding(
        padding: const EdgeInsets.all(20),
        child: _HomeView(
          history: history,
          currentSession: state.session,
          listening: listening,
          selectionMode: _selectionMode,
          selectedIds: _selectedIds,
          onToggleSelection: (id) => setState(() {
            _selectedIds.contains(id)
                ? _selectedIds.remove(id)
                : _selectedIds.add(id);
          }),
          onEnterSelection: () => setState(() {
            _selectionMode = true;
            _selectedIds.clear();
          }),
          onExitSelection: () => setState(() {
            _selectionMode = false;
            _selectedIds.clear();
          }),
          onSelectAll: () {
            final allIds = [
              if (state.session != null) state.session!.id,
              ...history.map((s) => s.id),
            ];
            setState(() {
              final allSelected =
                  allIds.isNotEmpty && allIds.every(_selectedIds.contains);
              if (allSelected) {
                _selectedIds.clear();
              } else {
                _selectedIds
                  ..clear()
                  ..addAll(allIds);
              }
            });
          },
          onDeleteSelected: () async {
            if (_selectedIds.isEmpty) return;
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: Text('删除 ${_selectedIds.length} 条会话'),
                content: const Text('确定删除选中的会话及其全部字幕记录吗？此操作不可恢复。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.red.shade600,
                    ),
                    onPressed: () => Navigator.of(dialogContext).pop(true),
                    child: const Text('删除'),
                  ),
                ],
              ),
            );
            if (confirmed != true) return;
            final notifier = ref.read(liveCaptionsControllerProvider.notifier);
            final targets = history
                .where((s) => _selectedIds.contains(s.id))
                .toList();
            for (final session in targets) {
              await notifier.deleteSession(session);
            }
            _selectionMode = false;
            _selectedIds.clear();
            if (!mounted) return;
            setState(() {});
            await historyNotifier.reload();
          },
          onNew: () {
            if (ref.read(liveCaptionsControllerProvider).busy) return;
            if (!ref.read(liveEngineCanStartProvider)) return;
            ref.read(liveCaptionsViewingIdProvider.notifier).state = null;
            unawaited(() async {
              final notifier = ref.read(
                liveCaptionsControllerProvider.notifier,
              );
              await notifier.beginNewSession();
              if (!mounted) return;
              // Enter the session the moment it exists. Tapping 新会话 must
              // never leave the user on the history list waiting to tap in,
              // and a start failure is reported inside the session view.
              final sessionId = ref
                  .read(liveCaptionsControllerProvider)
                  .session
                  ?.id;
              if (sessionId != null) {
                ref.read(liveCaptionsViewingIdProvider.notifier).state =
                    sessionId;
              }
              if (ref.read(liveCaptionsControllerProvider).phase !=
                  LiveCaptionsPhase.idle) {
                await historyNotifier.reload();
                return;
              }
              await notifier.start();
              await historyNotifier.reload();
            }());
          },
          onSelect: (session) =>
              ref.read(liveCaptionsViewingIdProvider.notifier).state =
                  session.id,
          onDelete: (session) async {
            final confirmed = await _confirmDelete(context);
            if (!confirmed) return;
            await ref
                .read(liveCaptionsControllerProvider.notifier)
                .deleteSession(session);
            await historyNotifier.reload();
          },
          onExport: (session) async {
            final path = await ref
                .read(liveCaptionsStoreProvider)
                .exportText(session);
            if (!mounted) return;
            ScaffoldMessenger.of(
              this.context,
            ).showSnackBar(SnackBar(content: Text('已导出到 $path')));
          },
        ),
      );
    }

    // 会话视图：← 返回 + 聊天流。
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Container(
        decoration: BoxDecoration(
          color: t.paper,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: t.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SessionTopBar(
              session: shown,
              live: identical(shown, state.session),
              listening: listening,
              onBack: () {
                // 返回即结束:退出会话视图时自动停止监听(用户拍板行为)。
                if (listening) {
                  unawaited(
                    ref
                        .read(liveCaptionsControllerProvider.notifier)
                        .stop()
                        .whenComplete(
                          ref.read(liveCaptionsHistoryProvider.notifier).reload,
                        ),
                  );
                }
                ref.read(liveCaptionsViewingIdProvider.notifier).state = null;
              },
            ),
            if (identical(shown, state.session))
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: LiveEngineSelector(),
              ),
            if (identical(shown, state.session)) const _ControlsRow(),
            if (identical(shown, state.session)) const _CaptureErrorBanner(),
            Expanded(
              child: _CaptionStream(
                session: shown,
                live: identical(shown, state.session),
                scroll: _scroll,
                onRetryTranslation: identical(shown, state.session)
                    ? (line) => ref
                          .read(liveCaptionsControllerProvider.notifier)
                          .retryTranslation(line)
                    : null,
              ),
            ),
            LiveCaptionsStatusBar(state: state),
          ],
        ),
      ),
    );
  }
}

final class _CaptureErrorBanner extends ConsumerWidget {
  const _CaptureErrorBanner({this.showRetry = false});

  final bool showRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(liveCaptionsControllerProvider);
    final error = state.error;
    if (error == null) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final noSource = state.errorKind == LiveCaptionsErrorKind.sourceRequired;
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('live-capture-error'),
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            noSource
                ? l10n.liveSourceRequired
                : state.phase == LiveCaptionsPhase.listening
                ? l10n.liveCapturePartialFailure
                : l10n.liveCaptureFailed,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: colors.error,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (!noSource) ...[
            const SizedBox(height: 4),
            Text(l10n.liveCaptureRetryHint),
            Material(
              type: MaterialType.transparency,
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  l10n.liveCaptureDetails,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SelectableText(error),
                  ),
                ],
              ),
            ),
          ],
          if (showRetry || state.phase == LiveCaptionsPhase.listening)
            TextButton(
              key: const ValueKey('live-home-retry'),
              onPressed:
                  state.busy ||
                      !ref.watch(liveEngineCanStartProvider) ||
                      (!state.systemEnabled && !state.micEnabled)
                  ? null
                  : () async {
                      final controller = ref.read(
                        liveCaptionsControllerProvider.notifier,
                      );
                      await controller.retryCapture();
                      if (showRetry && context.mounted) {
                        ref
                            .read(liveCaptionsViewingIdProvider.notifier)
                            .state = ref
                            .read(liveCaptionsControllerProvider)
                            .session
                            ?.id;
                      }
                    },
              child: Text(l10n.liveRetryCapture),
            ),
        ],
      ),
    );
  }
}

final class _CardMenu extends StatelessWidget {
  const _CardMenu({required this.onDelete, required this.onExport});

  final VoidCallback onDelete;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      padding: EdgeInsets.zero,
      iconSize: 18,
      onSelected: (value) {
        if (value == 'delete') onDelete();
        if (value == 'export') onExport();
      },
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'export', child: Text('导出文本')),
        PopupMenuItem(value: 'delete', child: Text('删除')),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Controls row: source chips + translate toggle (always visible)
// ---------------------------------------------------------------------------

final class _ControlsRow extends ConsumerWidget {
  const _ControlsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(liveCaptionsControllerProvider);
    final controller = ref.read(liveCaptionsControllerProvider.notifier);
    final ready = ref.watch(liveEngineCanStartProvider);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _SourceChip(
            label: '🔊 ${l10n.liveSourceSystem}',
            checked: state.systemEnabled,
            onTap: state.busy || (!state.systemEnabled && !ready)
                ? null
                : () => controller.setSystemEnabled(!state.systemEnabled),
          ),
          _SourceChip(
            label: '🎤 ${l10n.liveSourceMic}',
            checked: state.micEnabled,
            onTap: state.busy || (!state.micEnabled && !ready)
                ? null
                : () => controller.setMicEnabled(!state.micEnabled),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: state.translate,
                    onChanged: controller.setTranslate,
                  ),
                  Text(
                    l10n.liveTranslationToggle,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
              Text(
                l10n.liveTranslationOriginalOnly,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: t.ink3),
              ),
            ],
          ),
          const _LanguagePinControl(),
        ],
      ),
    );
  }
}

/// 识别语言 pin（自动 / 中文 / English）。多语言模型偶发把英文听成中文，
/// 这里允许把解码偏置到指定语言；更改后下次开始监听生效。
final class _LanguagePinControl extends ConsumerWidget {
  const _LanguagePinControl();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language =
        ref.watch(liveCaptionsLanguageProvider).asData?.value ?? 'auto';
    void select(String value) => unawaited(
      ref.read(liveCaptionsLanguageProvider.notifier).persist(value),
    );

    final choices = <(String, String)>[
      ('auto', '自动'),
      ('zh', '中文'),
      ('en', 'English'),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < choices.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          _LanguagePinChip(
            label: choices[i].$2,
            checked: language == choices[i].$1,
            onTap: () => select(choices[i].$1),
          ),
        ],
      ],
    );
  }
}

final class _LanguagePinChip extends StatelessWidget {
  const _LanguagePinChip({
    required this.label,
    required this.checked,
    required this.onTap,
  });

  final String label;
  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return EnjoyPressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: ShapeDecoration(
          color: checked
              ? t.original.withValues(alpha: 0.12)
              : Colors.transparent,
          shape: StadiumBorder(
            side: BorderSide(color: checked ? t.original : t.line, width: 1.2),
          ),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            fontSize: 12,
            color: checked ? t.original : t.ink2,
            fontWeight: checked ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

final class _SourceChip extends StatelessWidget {
  const _SourceChip({
    required this.label,
    required this.checked,
    required this.onTap,
  });

  final String label;
  final bool checked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return EnjoyPressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: ShapeDecoration(
          color: checked
              ? t.brandInk.withValues(alpha: 0.10)
              : Colors.transparent,
          shape: StadiumBorder(
            side: BorderSide(color: checked ? t.brandInk : t.line),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (checked)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(EnjoyIcons.check, size: 14, color: t.brandInk),
              ),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: checked ? FontWeight.w600 : FontWeight.w400,
                color: checked ? t.brandInk : t.ink2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Caption stream
// ---------------------------------------------------------------------------

/// Chat-style stream (mockup v5): system → left white bubbles, mic →
/// right green bubbles; listen-toggle events render as grey dividers.
/// Auto-follow with a 「回到最新」 pill once the user scrolls up.
final class _CaptionStream extends ConsumerStatefulWidget {
  const _CaptionStream({
    required this.session,
    required this.live,
    required this.scroll,
    required this.onRetryTranslation,
  });

  final LiveCaptionSession session;
  final bool live;
  final ScrollController scroll;
  final void Function(LiveCaptionLine)? onRetryTranslation;

  @override
  ConsumerState<_CaptionStream> createState() => _CaptionStreamState();
}

class _CaptionStreamState extends ConsumerState<_CaptionStream> {
  bool _follow = true;
  double _lastMax = 0;
  bool _programmaticScroll = false;

  ScrollController get _scroll => widget.scroll;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    _lastMax = _scroll.position.maxScrollExtent;
    if (_programmaticScroll) return;
    final atBottom =
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 80;
    if (atBottom != _follow && mounted) setState(() => _follow = atBottom);
  }

  void _jumpToBottom() {
    if (!_scroll.hasClients) return;
    _programmaticScroll = true;
    if (mounted) setState(() => _follow = true);
    unawaited(
      _scroll
          .animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() => _programmaticScroll = false),
    );
  }

  List<_StreamItem> _buildItems(List<LiveCaptionLine> lines) =>
      buildLiveStreamItems(lines);

  @override
  Widget build(BuildContext context) {
    final controllerState = ref.watch(liveCaptionsControllerProvider);
    final translate = controllerState.translate;
    final listening =
        controllerState.phase == LiveCaptionsPhase.listening ||
        controllerState.phase == LiveCaptionsPhase.starting;
    final lines = widget.session.lines;
    final items = _buildItems(lines);

    final tokens = EnjoyThemeTokens.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_follow && widget.live && listening) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final target = _scroll.position.maxScrollExtent;
        if (target <= _lastMax) return;
        _lastMax = target;
        _programmaticScroll = true;
        if (reduceMotion) {
          _scroll.jumpTo(target);
          _programmaticScroll = false;
        } else {
          unawaited(
            _scroll
                .animateTo(
                  target,
                  duration: tokens.motionFast,
                  curve: Curves.easeOut,
                )
                .whenComplete(() => _programmaticScroll = false),
          );
        }
      });
    }

    return Stack(
      children: [
        Column(
          children: [
            Expanded(
              child: lines.isEmpty
                  ? _EmptyState(
                      listening: listening,
                      idle: controllerState.phase == LiveCaptionsPhase.idle,
                      onStart:
                          widget.live &&
                              !controllerState.busy &&
                              ref.watch(liveEngineCanStartProvider)
                          ? () => ref
                                .read(liveCaptionsControllerProvider.notifier)
                                .start()
                          : null,
                    )
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                      itemCount:
                          items.length + (widget.live && listening ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == items.length) {
                          return const _ListeningPlaceholder();
                        }
                        final item = items[index];
                        if (item is _DividerItem) {
                          return _EventDivider(line: item.line);
                        }
                        if (item is _BubbleItem) {
                          return _ChatBubble(
                            item: item,
                            showTranslation: translate,
                            onRetryLine: widget.onRetryTranslation,
                          );
                        }
                        return const SizedBox.shrink();
                      },
                    ),
            ),
          ],
        ),
        if (!_follow && widget.live && listening)
          Positioned(
            right: 18,
            bottom: 16,
            child: FilledButton.tonalIcon(
              onPressed: _jumpToBottom,
              icon: const Icon(EnjoyIcons.arrowDown, size: 16),
              label: const Text('回到最新'),
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.surface,
                elevation: 3,
              ),
            ),
          ),
      ],
    );
  }
}

/// Consecutive same-source lines whose starts are within 1.5 s merge into
/// one bubble (only rapid fragments glue; each normal utterance gets its
/// own bubble); event rows become dividers. Shared by the in-page stream
/// and the float window.
List<_StreamItem> buildLiveStreamItems(List<LiveCaptionLine> lines) {
  final items = <_StreamItem>[];
  _BubbleItem? open;
  for (final line in lines) {
    if (line.event != null) {
      open = null;
      items.add(_DividerItem(line));
      continue;
    }
    if (open != null &&
        open.source == line.source &&
        line.offsetSeconds - open.lines.last.offsetSeconds < 1.5) {
      open.lines.add(line);
    } else {
      open = _BubbleItem([line]);
      items.add(open);
    }
  }
  return items;
}

/// Chat stream items: merged bubbles + event dividers.
sealed class _StreamItem {}

class _BubbleItem extends _StreamItem {
  _BubbleItem(this.lines);

  final List<LiveCaptionLine> lines;

  LiveCaptionSource get source => lines.first.source;

  String get text => [for (final l in lines) l.text].join(' ');

  String? get translation => lines.any((l) => l.translation == null)
      ? null
      : [for (final l in lines) l.translation!].join(' ');

  bool get failed => lines.any((l) => l.failedTranslation);

  bool get starred => lines.any((l) => l.starred);

  LiveCaptionLine? get failedLine =>
      lines.where((l) => l.failedTranslation).firstOrNull;
}

class _DividerItem extends _StreamItem {
  _DividerItem(this.line);

  final LiveCaptionLine line;
}

final class _EventDivider extends StatelessWidget {
  const _EventDivider({required this.line});

  final LiveCaptionLine line;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: ShapeDecoration(
            color: t.sunk.withValues(alpha: 0.7),
            shape: StadiumBorder(side: BorderSide(color: t.line)),
          ),
          child: Text(
            line.event ?? line.text,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: t.ink3, fontSize: 11.5),
          ),
        ),
      ),
    );
  }
}

final class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.listening,
    required this.idle,
    required this.onStart,
  });

  final bool listening;
  final bool idle;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(EnjoyIcons.cc, size: 44, color: t.ink3.withValues(alpha: 0.6)),
          const SizedBox(height: 12),
          if (listening)
            const Text('正在聆听，说几句话试试…')
          else ...[
            const Text('勾选监听来源，点「开始监听」'),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: onStart,
              icon: const Icon(EnjoyIcons.play, size: 20),
              label: const Text('开始监听'),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            AppLocalizations.of(context)!.liveLatencyEstimate,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: t.ink3),
          ),
        ],
      ),
    );
  }
}

final class _ListeningPlaceholder extends ConsumerStatefulWidget {
  const _ListeningPlaceholder();

  @override
  ConsumerState<_ListeningPlaceholder> createState() =>
      _ListeningPlaceholderState();
}

class _ListeningPlaceholderState extends ConsumerState<_ListeningPlaceholder>
    with SingleTickerProviderStateMixin {
  late final AnimationController _wave = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _wave
        ..stop()
        ..value = 1;
    } else if (!_wave.isAnimating) {
      _wave.repeat();
    }
  }

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    // 流式 partial:识别中的半句实时显示出来(端点后转为正式字幕气泡)。
    final partial = ref
        .watch(liveCaptionsControllerProvider)
        .partialText
        .values
        .lastOrNull;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: t.line,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
      ),
      child: Row(
        children: [
          for (var i = 0; i < 5; i++)
            Padding(
              padding: const EdgeInsets.only(right: 3),
              child: FadeTransition(
                opacity: Tween(begin: 0.25, end: 1.0).animate(
                  CurvedAnimation(
                    parent: _wave,
                    curve: Interval(
                      i * 0.12,
                      i * 0.12 + 0.4,
                      curve: Curves.easeInOut,
                    ),
                  ),
                ),
                child: Container(
                  width: 3,
                  height: 14 + (i % 3) * 4,
                  decoration: ShapeDecoration(
                    color: t.brandInk,
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              (partial != null && partial.isNotEmpty) ? partial : '正在聆听…',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: partial != null && partial.isNotEmpty ? t.ink : t.ink3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One chat bubble (mockup v5): mic → right green, system → left white.
/// Tap text to copy; right-click / long-press opens 复制/收藏 actions.
final class _ChatBubble extends ConsumerWidget {
  const _ChatBubble({
    required this.item,
    required this.showTranslation,
    required this.onRetryLine,
  });

  final _BubbleItem item;
  final bool showTranslation;
  final void Function(LiveCaptionLine)? onRetryLine;

  void _copy(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)),
    );
  }

  void _toggleStar(BuildContext context, WidgetRef ref) {
    for (final line in item.lines) {
      line.starred = !item.starred;
    }
    // Trigger a rebuild; the session JSON persists stars on the next save.
    ref.read(liveCaptionsControllerProvider.notifier).touch();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(item.starred ? '已收藏本段' : '已取消收藏'),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  void _openMenu(BuildContext context, WidgetRef ref, Offset position) {
    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx + 8,
        position.dy + 8,
      ),
      items: [
        const PopupMenuItem(value: 'copyEn', child: Text('复制原文')),
        if (showTranslation && item.translation != null)
          const PopupMenuItem(value: 'copyZh', child: Text('复制译文')),
        PopupMenuItem(
          value: 'star',
          child: Text(item.starred ? '取消收藏本段' : '★ 收藏本段'),
        ),
      ],
    ).then((value) {
      if (!context.mounted) return;
      if (value == 'copyEn') _copy(context, item.text);
      if (value == 'copyZh' && item.translation != null) {
        _copy(context, item.translation!);
      }
      if (value == 'star') _toggleStar(context, ref);
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final me = item.source == LiveCaptionSource.mic;
    final l10n = AppLocalizations.of(context)!;
    final readiness = ref.watch(liveTranslationReadinessProvider);
    final pending = item.translation == null && !item.failed;
    final failedLine = item.failedLine;

    final enText = SelectionArea(
      child: GestureDetector(
        onTap: () => _copy(context, item.text),
        child: Text(
          item.text,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        ),
      ),
    );

    final Widget zhWidget;
    if (!showTranslation) {
      zhWidget = const SizedBox.shrink();
    } else if (pending) {
      zhWidget = Text(
        readiness.isLoading
            ? l10n.liveTranslationChecking
            : readiness.hasError
            ? l10n.liveTranslationConfigFailed
            : readiness.asData?.value == LiveTranslationReadiness.notConfigured
            ? l10n.liveTranslationNotConfigured
            : l10n.liveTranslationRequesting,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: t.ink3,
          fontStyle: FontStyle.italic,
        ),
      );
    } else if (item.failed) {
      zhWidget = Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            l10n.liveTranslationFailed,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: t.danger),
          ),
          if (onRetryLine != null && failedLine != null)
            TextButton(
              onPressed: () => onRetryLine!(failedLine),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                l10n.liveTranslationRetry,
                style: const TextStyle(fontSize: 12),
              ),
            ),
        ],
      );
    } else {
      zhWidget = GestureDetector(
        onTap: () => _copy(context, item.translation!),
        child: Text(
          item.translation!,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: t.ink2, fontSize: 12.5),
        ),
      );
    }

    final bubble = EnjoyPressable(
      borderRadius: BorderRadius.circular(14),
      onLongPress: () => _openMenu(
        context,
        ref,
        context.findRenderObject() != null
            ? ((context.findRenderObject()! as RenderBox).localToGlobal(
                Offset.zero,
              ))
            : Offset.zero,
      ),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 780),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: me ? t.youSoft.withValues(alpha: 0.85) : t.paper,
          borderRadius: BorderRadius.only(
            topLeft: me ? const Radius.circular(14) : const Radius.circular(4),
            topRight: me ? const Radius.circular(4) : const Radius.circular(14),
            bottomLeft: const Radius.circular(14),
            bottomRight: const Radius.circular(14),
          ),
          border: Border.all(color: me ? t.you.withValues(alpha: 0.5) : t.line),
        ),
        child: Column(
          crossAxisAlignment: me
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item.starred)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(
                      EnjoyIcons.premium,
                      size: 14,
                      color: t.brandInk,
                    ),
                  ),
                Flexible(child: enText),
              ],
            ),
            if (showTranslation)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: AnimatedSize(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : t.motionFast,
                  curve: Curves.easeOut,
                  alignment: Alignment.topLeft,
                  child: zhWidget,
                ),
              ),
          ],
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: me ? Alignment.centerRight : Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          textDirection: me ? TextDirection.rtl : TextDirection.ltr,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: me ? t.youSoft : t.originalSoft,
                shape: BoxShape.circle,
                border: Border.all(color: me ? t.you : t.line),
              ),
              child: Text(
                me ? '🎤' : '🔊',
                style: const TextStyle(fontSize: 14),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(child: bubble),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Bottom status bar
// ---------------------------------------------------------------------------

final class LiveCaptionsStatusBar extends ConsumerWidget {
  const LiveCaptionsStatusBar({super.key, required this.state});

  final LiveCaptionsState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final l10n = AppLocalizations.of(context)!;
    final readiness = ref.watch(liveTranslationReadinessProvider);
    final engine =
        state.engine ?? ref.watch(liveCaptionEngineProvider).asData?.value;
    final lines =
        state.session?.lines.where((line) => line.event == null) ??
        const <LiveCaptionLine>[];
    final failed = lines.any((line) => line.failedTranslation);
    final pending = lines.any(
      (line) => line.translation == null && !line.failedTranslation,
    );
    final String translation;
    if (!state.translate) {
      translation = l10n.liveTranslationOff;
    } else if (readiness.isLoading) {
      translation = l10n.liveTranslationChecking;
    } else if (readiness.hasError) {
      translation = l10n.liveTranslationConfigFailed;
    } else if (readiness.asData?.value ==
        LiveTranslationReadiness.notConfigured) {
      translation = l10n.liveTranslationNotConfigured;
    } else if (failed) {
      translation = l10n.liveTranslationFailed;
    } else if (pending) {
      translation = l10n.liveTranslationRequesting;
    } else if (readiness.asData?.value == LiveTranslationReadiness.localReady) {
      translation = l10n.liveTranslationLocalReady;
    } else {
      translation = l10n.liveTranslationRemoteReady;
    }
    final translationFailed =
        state.translate &&
        !readiness.isLoading &&
        (readiness.hasError ||
            (readiness.asData?.value !=
                    LiveTranslationReadiness.notConfigured &&
                failed));
    return Container(
      key: const ValueKey('live-status-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.line)),
      ),
      child: DefaultTextStyle(
        style: Theme.of(
          context,
        ).textTheme.bodySmall!.copyWith(color: t.ink3, fontSize: 11.5),
        child: Wrap(
          spacing: 14,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              engine == null
                  ? l10n.liveEngineChecking
                  : liveEngineLabel(l10n, engine),
            ),
            Semantics(
              liveRegion: true,
              child: Text(
                translation,
                key: const ValueKey('live-translation-status'),
                softWrap: true,
                style: TextStyle(color: translationFailed ? t.danger : t.ink2),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                l10n.liveLatencyEstimate,
                key: const ValueKey('live-latency-estimate'),
                softWrap: true,
              ),
            ),
            _LevelMeter(
              label: l10n.liveSourceSystem,
              level: ref
                  .read(liveCaptionsControllerProvider.notifier)
                  .systemLevel,
            ),
            _LevelMeter(
              label: l10n.liveSourceMic,
              level: ref.read(liveCaptionsControllerProvider.notifier).micLevel,
            ),
            if (state.phase == LiveCaptionsPhase.listening &&
                state.session != null)
              Text(l10n.liveTranslationLineCount(lines.length)),
          ],
        ),
      ),
    );
  }
}

/// Tiny live input-level bar driven by a `ValueNotifier<double>` (RMS 0..1).
final class _LevelMeter extends StatelessWidget {
  const _LevelMeter({required this.label, required this.level});

  final String label;
  final ValueNotifier<double> level;

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(label, softWrap: false, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 5),
        AnimatedBuilder(
          animation: level,
          builder: (context, _) {
            final v = level.value.clamp(0.0, 1.0);
            return Container(
              width: 56,
              height: 6,
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: t.sunk,
                borderRadius: BorderRadius.circular(3),
              ),
              child: FractionallySizedBox(
                widthFactor: v,
                child: Container(
                  decoration: BoxDecoration(
                    color: v > 0.05
                        ? t.original
                        : t.ink3.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Floating captions window (形态三): the app window becomes a small dark
// frameless always-on-top card. Drag the header to move; drag the bottom-right
// grip to resize; Esc / ✕ restores the previous window geometry.
// ---------------------------------------------------------------------------

Future<void> enterFloatMode(WidgetRef ref) async {
  final bounds = await windowManager.getBounds();
  ref.read(floatWindowBoundsProvider.notifier).state = bounds;
  await windowManager.setAlwaysOnTop(true);
  await windowManager.setSkipTaskbar(true);
  await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
  await windowManager.setMinimumSize(const Size(320, 220));
  await windowManager.setSize(const Size(440, 330));
  ref.read(floatCaptionsModeProvider.notifier).state = true;
}

Future<void> exitFloatMode(WidgetRef ref) async {
  ref.read(floatCaptionsModeProvider.notifier).state = false;
  await windowManager.setAlwaysOnTop(false);
  await windowManager.setSkipTaskbar(false);
  await windowManager.setTitleBarStyle(TitleBarStyle.normal);
  await windowManager.setMinimumSize(kMainWindowMinimumSize);
  final bounds = ref.read(floatWindowBoundsProvider.notifier).state;
  if (bounds != null) {
    await windowManager.setBounds(bounds);
  }
}

final class FloatCaptionsHost extends ConsumerStatefulWidget {
  const FloatCaptionsHost({super.key});

  @override
  ConsumerState<FloatCaptionsHost> createState() => _FloatCaptionsHostState();
}

class _FloatCaptionsHostState extends ConsumerState<FloatCaptionsHost> {
  final _scroll = ScrollController();
  Size? _resizeStart;
  Offset? _resizeStartGlobal;
  bool _pinned = true;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _scroll.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      unawaited(exitFloatMode(ref));
      return true;
    }
    return false;
  }

  Future<void> _togglePin() async {
    _pinned = !_pinned;
    await windowManager.setAlwaysOnTop(_pinned);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(liveCaptionsControllerProvider);
    final listening =
        state.phase == LiveCaptionsPhase.listening ||
        state.phase == LiveCaptionsPhase.starting;
    final session = state.session;
    final items = session == null
        ? const <_StreamItem>[]
        : buildLiveStreamItems(session.lines);

    return Material(
      color: liveCaptionsPanelSurface,
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Drag header.
              DragToMoveArea(
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  color: liveCaptionsPanelHeader,
                  child: Row(
                    children: [
                      FadeTransition(
                        opacity: AlwaysStoppedAnimation(listening ? 1.0 : 0.5),
                        child: Icon(
                          EnjoyIcons.dot,
                          size: 9,
                          color: listening
                              ? Colors.green.shade600
                              : Colors.grey.shade600,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '实时字幕 · ${_pinned ? '置顶' : '普通'}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: liveCaptionsPanelTextFaint,
                        ),
                      ),
                      const Spacer(),
                      _FloatIconBtn(
                        icon: EnjoyIcons.bookmarkFill,
                        tooltip: _pinned ? '取消置顶' : '置顶',
                        active: _pinned,
                        onTap: _togglePin,
                      ),
                      _FloatIconBtn(
                        icon: EnjoyIcons.close,
                        tooltip: '退出悬浮 (Esc)',
                        onTap: () => unawaited(exitFloatMode(ref)),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Text(
                          listening ? '正在聆听…' : '会话未开始',
                          style: const TextStyle(
                            color: liveCaptionsPanelTextSoft,
                            fontSize: 13,
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                        itemCount: items.length + (listening ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == items.length) {
                            return const Padding(
                              padding: EdgeInsets.only(top: 6),
                              child: Center(
                                child: Text(
                                  '…',
                                  style: TextStyle(
                                    color: liveCaptionsPanelTextDim,
                                  ),
                                ),
                              ),
                            );
                          }
                          final item = items[index];
                          if (item is _DividerItem) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 5),
                              child: Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: liveCaptionsPanelLine,
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    item.line.event ?? item.line.text,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      color: liveCaptionsPanelTextSoft,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }
                          if (item is _BubbleItem) {
                            return _FloatBubble(item: item);
                          }
                          return const SizedBox.shrink();
                        },
                      ),
              ),
              Container(
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                color: liveCaptionsPanelHeader,
                alignment: Alignment.centerLeft,
                child: const Text(
                  'Esc 退出 · 拖标题移动 · 右下角缩放',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: liveCaptionsPanelTextDim2,
                  ),
                ),
              ),
            ],
          ),
          // Resize grip.
          Positioned(
            right: 0,
            bottom: 0,
            width: 20,
            height: 20,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeDownRight,
              child: GestureDetector(
                onPanStart: (details) async {
                  _resizeStart = await windowManager.getSize();
                  _resizeStartGlobal = details.globalPosition;
                },
                onPanUpdate: (details) async {
                  final start = _resizeStart;
                  final startGlobal = _resizeStartGlobal;
                  if (start == null || startGlobal == null) return;
                  // Absolute global-position based sizing: immune to the
                  // window reflow feedback loop that shakes accumulated
                  // local deltas.
                  final dx = details.globalPosition.dx - startGlobal.dx;
                  final dy = details.globalPosition.dy - startGlobal.dy;
                  await windowManager.setSize(
                    Size(
                      (start.width + dx).clamp(320, 900).toDouble(),
                      (start.height + dy).clamp(220, 700).toDouble(),
                    ),
                  );
                },
                onPanEnd: (_) => _resizeStartGlobal = null,
                child: Icon(
                  EnjoyIcons.expand,
                  size: 13,
                  color: Colors.grey.shade600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dark bubble for the float window (mock 形态三).
final class _FloatBubble extends StatelessWidget {
  const _FloatBubble({required this.item});

  final _BubbleItem item;

  @override
  Widget build(BuildContext context) {
    final me = item.source == LiveCaptionSource.mic;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        textDirection: me ? TextDirection.rtl : TextDirection.ltr,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: me ? liveCaptionsPanelBubbleMe : liveCaptionsPanelBubble,
              shape: BoxShape.circle,
            ),
            child: Text(me ? '🎤' : '🔊', style: const TextStyle(fontSize: 10)),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: me
                    ? liveCaptionsPanelBubbleMe.withValues(alpha: 0.55)
                    : liveCaptionsPanelBubble.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.text,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  if (item.translation != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        item.translation!,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: me
                              ? liveCaptionsPanelTranslationMe
                              : liveCaptionsPanelTranslation,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Small icon button for the float header.
final class _FloatIconBtn extends StatelessWidget {
  const _FloatIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: EnjoyPressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? Colors.white.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 15,
            color: active ? Colors.white : liveCaptionsPanelTextMuted,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Home view: hero 新会话 + divider + history session cards (mockup v9)
// ---------------------------------------------------------------------------

final class _HomeView extends ConsumerWidget {
  const _HomeView({
    required this.history,
    required this.currentSession,
    required this.listening,
    required this.onNew,
    required this.onSelect,
    required this.onDelete,
    required this.onExport,
    required this.selectionMode,
    required this.selectedIds,
    required this.onToggleSelection,
    required this.onEnterSelection,
    required this.onExitSelection,
    required this.onDeleteSelected,
    required this.onSelectAll,
  });

  final List<LiveCaptionSession> history;
  final LiveCaptionSession? currentSession;
  final bool listening;
  final VoidCallback onNew;
  final void Function(LiveCaptionSession) onSelect;
  final void Function(LiveCaptionSession) onDelete;
  final void Function(LiveCaptionSession) onExport;
  final bool selectionMode;
  final Set<String> selectedIds;
  final void Function(String id) onToggleSelection;
  final VoidCallback onEnterSelection;
  final VoidCallback onExitSelection;
  final VoidCallback onDeleteSelected;
  final VoidCallback onSelectAll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final current = currentSession;
    final ready = ref.watch(liveEngineCanStartProvider);
    final state = ref.watch(liveCaptionsControllerProvider);
    final rows =
        history.where((s) => current == null || s.id != current.id).toList()
          ..sort((a, b) => b.startedAt.compareTo(a.startedAt));

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Column(
                  children: [
                    Icon(EnjoyIcons.cc, size: 44, color: t.ink3),
                    const SizedBox(height: 10),
                    Text(
                      '实时字幕',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '开始监听系统声音或麦克风，\n实时生成中英双语字幕。',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: t.ink3,
                        height: 1.6,
                      ),
                    ),
                    const SizedBox(height: 16),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: const LiveEngineSelector(),
                    ),
                    const SizedBox(height: 18),
                    FilledButton.icon(
                      onPressed: ready && !state.busy ? onNew : null,
                      icon: const Icon(EnjoyIcons.add, size: 18),
                      label: const Text('新会话'),
                    ),
                  ],
                ),
              ),
              const _CaptureErrorBanner(showRetry: true),
              const SizedBox(height: 22),
              Row(
                children: [
                  Text(
                    selectionMode ? '已选 ${selectedIds.length} 项' : '历史会话',
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  if (selectionMode) ...[
                    TextButton(
                      onPressed: onSelectAll,
                      child: Text(
                        selectedIds.length >=
                                    (current != null ? 1 : 0) + rows.length &&
                                selectedIds.isNotEmpty
                            ? '全不选'
                            : '全选',
                      ),
                    ),
                    TextButton(
                      onPressed: onExitSelection,
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 4),
                    FilledButton.icon(
                      onPressed: selectedIds.isEmpty ? null : onDeleteSelected,
                      icon: const Icon(EnjoyIcons.delete, size: 16),
                      label: Text(
                        '删除${selectedIds.isEmpty ? '' : ' ${selectedIds.length} 项'}',
                      ),
                      style: FilledButton.styleFrom(
                        foregroundColor: Colors.white,
                        backgroundColor: Colors.red.shade600,
                      ),
                    ),
                  ] else
                    TextButton.icon(
                      onPressed: onEnterSelection,
                      icon: const Icon(EnjoyIcons.list, size: 16),
                      label: const Text('管理'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (current != null) ...[
                _HomeSessionCard(
                  session: current,
                  highlighted: true,
                  listening: listening,
                  selectionMode: selectionMode,
                  checked: selectedIds.contains(current.id),
                  onToggle: () => onToggleSelection(current.id),
                  onTap: selectionMode
                      ? () => onToggleSelection(current.id)
                      : () => onSelect(current),
                  onDelete: () => onDelete(current),
                  onExport: () => onExport(current),
                ),
                const SizedBox(height: 8),
              ],
              ...rows.map(
                (s) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _HomeSessionCard(
                    session: s,
                    highlighted: false,
                    listening: false,
                    selectionMode: selectionMode,
                    checked: selectedIds.contains(s.id),
                    onToggle: () => onToggleSelection(s.id),
                    onTap: selectionMode
                        ? () => onToggleSelection(s.id)
                        : () => onSelect(s),
                    onDelete: () => onDelete(s),
                    onExport: () => onExport(s),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Session view top bar: ← 返回 + title + 停止/悬浮 (mockup v9)
// ---------------------------------------------------------------------------

final class _SessionTopBar extends ConsumerWidget {
  const _SessionTopBar({
    required this.session,
    required this.live,
    required this.listening,
    required this.onBack,
  });

  final LiveCaptionSession session;
  final bool live;
  final bool listening;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final state = ref.watch(liveCaptionsControllerProvider);
    final l10n = AppLocalizations.of(context)!;
    final currentSources = live
        ? <LiveCaptionSource>[
            if (state.phase == LiveCaptionsPhase.listening
                ? state.systemActive
                : state.systemEnabled)
              LiveCaptionSource.system,
            if (state.phase == LiveCaptionsPhase.listening
                ? state.micActive
                : state.micEnabled)
              LiveCaptionSource.mic,
          ]
        : session.sources;
    final sub = currentSources.isEmpty
        ? l10n.liveNoSources
        : currentSources
              .map(
                (s) => s == LiveCaptionSource.system
                    ? l10n.liveSourceSystem
                    : l10n.liveSourceMic,
              )
              .join(' + ');

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.line)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            onPressed: onBack,
            icon: const Icon(EnjoyIcons.back, size: 20),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  session.title,
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  live
                      ? '${listening ? l10n.liveListening : l10n.liveStopped} · $sub'
                      : '${session.duration.inMinutes} 分 · ${session.lines.length} 句',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: t.ink3, fontSize: 11),
                ),
              ],
            ),
          ),
          if (live)
            IconButton(
              tooltip: '悬浮字幕（置顶小窗，Esc 退出）',
              onPressed: () => unawaited(enterFloatMode(ref)),
              icon: const Icon(EnjoyIcons.fullscreenExit, size: 18),
              color: t.brandInk,
            ),
          if (live && (listening || state.phase == LiveCaptionsPhase.stopping))
            OutlinedButton.icon(
              key: const ValueKey('live-stop'),
              onPressed: state.busy
                  ? null
                  : () {
                      unawaited(
                        ref
                            .read(liveCaptionsControllerProvider.notifier)
                            .stop()
                            .whenComplete(
                              ref
                                  .read(liveCaptionsHistoryProvider.notifier)
                                  .reload,
                            ),
                      );
                    },
              icon: Icon(EnjoyIcons.stop, size: 16, color: Colors.red.shade700),
              label: Text(
                state.phase == LiveCaptionsPhase.stopping
                    ? l10n.liveStopping
                    : l10n.liveStop,
                style: TextStyle(color: Colors.red.shade700),
              ),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: Colors.red.shade200),
              ),
            ),
          if (live && !listening && state.phase != LiveCaptionsPhase.stopping)
            FilledButton.icon(
              key: const ValueKey('live-resume'),
              onPressed:
                  state.busy ||
                      !ref.watch(liveEngineCanStartProvider) ||
                      (!state.systemEnabled && !state.micEnabled)
                  ? null
                  : () => unawaited(
                      ref.read(liveCaptionsControllerProvider.notifier).start(),
                    ),
              icon: const Icon(EnjoyIcons.play, size: 16),
              label: Text(
                state.error != null
                    ? l10n.liveRetryCapture
                    : session.lines.isEmpty
                    ? l10n.liveStart
                    : l10n.liveContinue,
              ),
            ),
        ],
      ),
    );
  }
}

/// Home history card with selection-mode support (checkbox + brand border).
final class _HomeSessionCard extends ConsumerWidget {
  const _HomeSessionCard({
    required this.session,
    required this.highlighted,
    required this.listening,
    required this.selectionMode,
    required this.checked,
    required this.onToggle,
    required this.onTap,
    required this.onDelete,
    required this.onExport,
  });

  final LiveCaptionSession session;
  final bool highlighted;
  final bool listening;
  final bool selectionMode;
  final bool checked;
  final VoidCallback onToggle;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = EnjoyThemeTokens.of(context);
    final isLive = highlighted && listening;
    return EnjoyPressable(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: checked
              ? t.brandInk.withValues(alpha: 0.06)
              : (highlighted ? t.paper : t.paper),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: checked
                ? t.brandInk
                : (highlighted ? t.brandInk.withValues(alpha: 0.5) : t.line),
            width: checked ? 1.4 : 1,
          ),
        ),
        child: Row(
          children: [
            if (selectionMode)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Icon(
                  checked ? EnjoyIcons.checkCircleFill : EnjoyIcons.checkCircle,
                  size: 20,
                  color: checked ? t.brandInk : t.ink3,
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        session.title,
                        style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (isLive) ...[
                        const SizedBox(width: 8),
                        Icon(
                          EnjoyIcons.dot,
                          size: 9,
                          color: Colors.green.shade600,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '监听中',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.green.shade700,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${session.duration.inMinutes} 分 ${session.duration.inSeconds % 60} 秒 · '
                    '${session.lines.length} 句 · ${session.translated ? '已译' : '未译'}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: t.ink3,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (!selectionMode)
              _CardMenu(onDelete: onDelete, onExport: onExport),
          ],
        ),
      ),
    );
  }
}
