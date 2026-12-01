/// The dock's ruler row: mono elapsed · outlined capsule track · mono total.
/// [bright] adapts the capsule and the mono times to dark translucent
/// surfaces (the OS-fullscreen transport bar).
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show Listenable, ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:enjoy_player/core/interaction/haptics.dart';
import 'package:enjoy_player/core/riverpod/async_value_x.dart';
import 'package:enjoy_player/core/interaction/mouse_tracker_safe.dart';
import 'package:enjoy_player/core/platform/mobile_platform.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/core/theme/typography.dart';
import 'package:enjoy_player/core/utils/time_format.dart';
import 'package:enjoy_player/data/subtitle/transcript_line.dart';
import 'package:enjoy_player/features/player/application/echo_mode_provider.dart';
import 'package:enjoy_player/features/player/application/player_interactions.dart';
import 'package:enjoy_player/features/player/application/player_lens_provider.dart';
import 'package:enjoy_player/features/player/application/player_state_providers.dart';
import 'package:enjoy_player/features/player/application/position_buckets.dart';
import 'package:enjoy_player/features/player/application/ruler_geometry.dart';
import 'package:enjoy_player/features/player/application/transport_slider_position_provider.dart';
import 'package:enjoy_player/features/player/domain/playback_session.dart';
import 'package:enjoy_player/features/player/domain/player_lens.dart';
import 'package:enjoy_player/features/transcript/application/transcript_line_recording_counts_provider.dart';
import 'package:enjoy_player/features/transcript/application/transcript_lines_provider.dart';

/// Horizontal seek inside a lightly outlined rounded capsule with a circular
/// thumb; the Echo loop marker and practised dots appear only while a
/// practice lens is active.
class SentenceRuler extends ConsumerStatefulWidget {
  const SentenceRuler({required this.chrome, this.bright = false, super.key});

  final PlaybackChrome chrome;
  final bool bright;

  @override
  ConsumerState<SentenceRuler> createState() => _SentenceRulerState();
}

class _SentenceRulerState extends ConsumerState<SentenceRuler> {
  static const Duration _pendingSeekHold = Duration(milliseconds: 1500);
  static const double _capsuleInset = 12;
  static const double _capsuleHeight = 24;

  final _fraction = ValueNotifier<double>(0);
  final _bufferedFraction = ValueNotifier<double>(0);
  final _hovered = ValueNotifier<bool>(false);
  final _elapsedText = ValueNotifier<String>('0:00');

  double? _dragFraction;
  double? _pendingSeekFraction;
  Timer? _pendingSeekTimer;
  int? _scrubSecond;

  Duration _lastPosition = Duration.zero;
  double _durationSec = 1;
  double _trackWidth = 300;

  RulerGeometry? _geometry;
  List<TranscriptLine>? _geometryLines;
  EchoState? _geometryEcho;
  Map<int, int>? _geometryPracticed;

  bool get _hapticScrub => isMobilePlatform;

  @override
  void initState() {
    super.initState();
    _durationSec = widget.chrome.durationSeconds > 0
        ? widget.chrome.durationSeconds
        : 1.0;
    ref.listenManual(transportSliderPositionProvider, (previous, next) {
      final pos = next.valueOrNull;
      if (pos != null) _onPosition(pos);
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _pendingSeekTimer?.cancel();
    _fraction.dispose();
    _bufferedFraction.dispose();
    _hovered.dispose();
    _elapsedText.dispose();
    super.dispose();
  }

  bool _streamCaughtUp(Duration pos) {
    final pending = _pendingSeekFraction;
    if (pending == null) return false;
    final targetMs = (pending * _durationSec * 1000).round();
    return (pos.inMilliseconds - targetMs).abs() <= kPositionBucketScrubberMs;
  }

  void _onPosition(Duration pos) {
    _lastPosition = pos;
    if (_pendingSeekFraction != null && _streamCaughtUp(pos)) {
      _pendingSeekTimer?.cancel();
      _pendingSeekTimer = null;
      _pendingSeekFraction = null;
    }
    _applyFraction();
    _updateElapsedText();
  }

  void _applyFraction() {
    final hold = _dragFraction ?? _pendingSeekFraction;
    if (hold != null) {
      if (_fraction.value != hold) _fraction.value = hold;
      return;
    }
    final raw = (_lastPosition.inMilliseconds / 1000 / _durationSec).clamp(
      0.0,
      1.0,
    );
    final step = 1 / (_trackWidth <= 1 ? 300.0 : _trackWidth);
    final quantized = ((raw / step).round() * step).clamp(0.0, 1.0);
    if (_fraction.value != quantized) _fraction.value = quantized;
  }

  void _updateElapsedText() {
    final hold = _dragFraction ?? _pendingSeekFraction;
    final shown = hold != null
        ? Duration(milliseconds: (hold * _durationSec * 1000).round())
        : _lastPosition;
    final text = formatDurationHms(shown);
    if (text != _elapsedText.value) _elapsedText.value = text;
  }

  void _holdPendingSeek(double fraction) {
    _pendingSeekFraction = fraction;
    _pendingSeekTimer?.cancel();
    _pendingSeekTimer = Timer(_pendingSeekHold, _releasePendingSeek);
  }

  void _releasePendingSeek() {
    _pendingSeekTimer?.cancel();
    _pendingSeekTimer = null;
    if (!mounted || _pendingSeekFraction == null) return;
    _pendingSeekFraction = null;
    _applyFraction();
    _updateElapsedText();
  }

  RulerGeometry _geometryFor({
    required List<TranscriptLine> lines,
    required EchoState echo,
    required Map<int, int> practicedCounts,
    required double durationSec,
  }) {
    final cached = _geometry;
    if (cached != null &&
        cached.durationSec == durationSec &&
        identical(lines, _geometryLines) &&
        echo == _geometryEcho &&
        identical(practicedCounts, _geometryPracticed)) {
      return cached;
    }
    final geometry = RulerGeometry.from(
      lines: lines,
      echo: echo,
      practicedCounts: practicedCounts,
      durationSec: durationSec,
    );
    _geometry = geometry;
    _geometryLines = lines;
    _geometryEcho = echo;
    _geometryPracticed = practicedCounts;
    return geometry;
  }

  @override
  Widget build(BuildContext context) {
    final t = EnjoyThemeTokens.of(context);
    _durationSec = widget.chrome.durationSeconds > 0
        ? widget.chrome.durationSeconds
        : 1.0;

    final lines =
        ref
            .watch(transcriptLinesForMediaProvider(widget.chrome.mediaId))
            .value ??
        const <TranscriptLine>[];
    final echo = ref.watch(echoModeProvider);
    final lens = ref.watch(playerLensProvider);
    final practicedCounts =
        ref.watch(
          transcriptLineRecordingCountsProvider(widget.chrome.mediaId),
        ) ??
        const <int, int>{};
    final geometry = _geometryFor(
      lines: lines,
      echo: echo,
      practicedCounts: practicedCounts,
      durationSec: _durationSec,
    );

    final bufferedEnd =
        ref.watch(playerBufferEndProvider).valueOrNull ?? Duration.zero;
    final bufferedFraction = (bufferedEnd.inMilliseconds / 1000 / _durationSec)
        .clamp(0.0, 1.0);
    if (_bufferedFraction.value != bufferedFraction) {
      _bufferedFraction.value = bufferedFraction;
    }

    final timeStyle = enjoyMonoStyle(
      context,
      size: 12.5,
      color: widget.bright ? Colors.white.withValues(alpha: 0.9) : t.ink3,
    );
    final capsuleFill = widget.bright
        ? Colors.white.withValues(alpha: 0.10)
        : t.paper;
    final capsuleLine = widget.bright
        ? Colors.white.withValues(alpha: 0.22)
        : t.line;

    return MouseRegion(
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: SizedBox(
        height: t.rulerHitHeight,
        child: Row(
          children: [
            ValueListenableBuilder<String>(
              valueListenable: _elapsedText,
              builder: (context, text, _) => Text(text, style: timeStyle),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth.clamp(
                    1.0,
                    double.infinity,
                  );
                  final trackWidth = (width - _capsuleInset * 2).clamp(
                    1.0,
                    double.infinity,
                  );
                  _trackWidth = trackWidth;
                  double fractionAt(Offset local) =>
                      ((local.dx - _capsuleInset) / trackWidth).clamp(0.0, 1.0);
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (details) =>
                        _seekTo(fractionAt(details.localPosition)),
                    onHorizontalDragStart: (details) =>
                        _startDrag(fractionAt(details.localPosition)),
                    onHorizontalDragUpdate: (details) =>
                        _updateDrag(fractionAt(details.localPosition)),
                    onHorizontalDragEnd: (_) => _endDrag(),
                    child: Center(
                      child: SizedBox(
                        height: _capsuleHeight,
                        width: double.infinity,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: capsuleFill,
                            border: Border.all(color: capsuleLine),
                            borderRadius: BorderRadius.circular(t.radiusFull),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: _capsuleInset,
                            ),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                RepaintBoundary(
                                  child: CustomPaint(
                                    painter: _RulerProgressPainter(
                                      tokens: t,
                                      fraction: _fraction,
                                      buffered: _bufferedFraction,
                                      bright: widget.bright,
                                    ),
                                  ),
                                ),
                                RepaintBoundary(
                                  child: CustomPaint(
                                    painter: _RulerPracticePainter(
                                      tokens: t,
                                      geometry: geometry,
                                      showPracticed: lens != PlayerLens.listen,
                                    ),
                                  ),
                                ),
                                RepaintBoundary(
                                  child: CustomPaint(
                                    painter: _RulerThumbPainter(
                                      tokens: t,
                                      fraction: _fraction,
                                      hovered: _hovered,
                                      bright: widget.bright,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 10),
            Text(formatDurationHmsSeconds(_durationSec), style: timeStyle),
          ],
        ),
      ),
    );
  }

  void _seekTo(double fraction) {
    unawaited(
      ref.read(playerInteractionsProvider).seekToProgressFraction(fraction),
    );
  }

  void _startDrag(double fraction) {
    _scrubSecond = null;
    _pendingSeekTimer?.cancel();
    _pendingSeekTimer = null;
    _pendingSeekFraction = null;
    _dragFraction = fraction;
    _fraction.value = fraction;
    _updateElapsedText();
  }

  void _updateDrag(double fraction) {
    if (_hapticScrub) {
      final sec = (fraction * widget.chrome.durationSeconds).floor();
      if (_scrubSecond != sec) {
        _scrubSecond = sec;
        Haptics.selection(context);
      }
    }
    _dragFraction = fraction;
    _fraction.value = fraction;
    _updateElapsedText();
  }

  void _endDrag() {
    final fraction = _dragFraction;
    if (fraction == null) return;
    _dragFraction = null;
    _holdPendingSeek(fraction);
    _updateElapsedText();
    _seekTo(fraction);
  }

  void _setHovered(bool v) {
    if (_hovered.value == v) return;
    runOutsideMouseTrackerIfMounted(() => mounted, () {
      if (!mounted) return;
      _hovered.value = v;
    });
  }
}

/// The rest track, the buffered-ahead band and the played fill inside the
/// capsule; repaints on every playhead step, so it draws nothing that depends
/// on the transcript.
class _RulerProgressPainter extends CustomPainter {
  _RulerProgressPainter({
    required this.tokens,
    required this.fraction,
    required this.buffered,
    required this.bright,
  }) : _trackPaint = Paint()
         ..color = bright ? Colors.white.withValues(alpha: 0.22) : tokens.sunk,
       _bufferedPaint = Paint()
         ..color = bright ? Colors.white.withValues(alpha: 0.34) : tokens.line,
       _playedPaint = Paint()..color = tokens.original,
       super(repaint: Listenable.merge([fraction, buffered]));

  final EnjoyThemeTokens tokens;
  final ValueListenable<double> fraction;
  final ValueListenable<double> buffered;
  final bool bright;
  final Paint _trackPaint;
  final Paint _bufferedPaint;
  final Paint _playedPaint;

  @override
  void paint(Canvas canvas, Size size) {
    final t = tokens;
    final trackTop = size.height / 2 - t.strokeRulerTrack / 2;
    final radius = Radius.circular(t.strokeRulerTrack / 2);

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, trackTop, size.width, t.strokeRulerTrack),
        radius,
      ),
      _trackPaint,
    );

    final bufferedWidth = size.width * buffered.value.clamp(0.0, 1.0);
    if (bufferedWidth > size.width * fraction.value.clamp(0.0, 1.0)) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, trackTop, bufferedWidth, t.strokeRulerTrack),
          radius,
        ),
        _bufferedPaint,
      );
    }

    final playedWidth = size.width * fraction.value.clamp(0.0, 1.0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, trackTop, playedWidth, t.strokeRulerTrack),
        radius,
      ),
      _playedPaint,
    );
  }

  @override
  bool shouldRepaint(_RulerProgressPainter old) =>
      old.tokens != tokens || old.bright != bright;
}

/// The Echo loop band + bracket and the practised dots. Painted above the
/// progress fill so they stay visible across the played span, and isolated in
/// a [RepaintBoundary] so a playhead step never repaints them.
class _RulerPracticePainter extends CustomPainter {
  _RulerPracticePainter({
    required this.tokens,
    required this.geometry,
    required this.showPracticed,
  });

  final EnjoyThemeTokens tokens;
  final RulerGeometry geometry;
  final bool showPracticed;

  @override
  void paint(Canvas canvas, Size size) {
    final t = tokens;
    final trackTop = size.height / 2 - t.strokeRulerTrack / 2;
    final radius = Radius.circular(t.strokeRulerTrack / 2);

    if (geometry.loopStart != null && geometry.loopEnd != null) {
      final x0 = size.width * geometry.loopStart!.clamp(0.0, 1.0);
      final x1 = size.width * geometry.loopEnd!.clamp(0.0, 1.0);
      if (x1 > x0) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x0, trackTop, x1 - x0, t.strokeRulerTrack),
            radius,
          ),
          Paint()..color = t.you.withValues(alpha: 0.22),
        );
        const bracketHeight = 7;
        final bracketPaint = Paint()
          ..color = t.you
          ..style = PaintingStyle.stroke
          ..strokeWidth = t.strokeLoopBracket
          ..strokeCap = StrokeCap.round;
        final path = Path()
          ..moveTo(x0, trackTop - 2)
          ..lineTo(x0, trackTop - 2 - bracketHeight)
          ..lineTo(x1, trackTop - 2 - bracketHeight)
          ..lineTo(x1, trackTop - 2);
        canvas.drawPath(path, bracketPaint);
      }
    }

    if (!showPracticed) return;
    final dotPaint = Paint()..color = t.you;
    for (final index in geometry.practicedLineIndexes) {
      if (index < 0 || index >= geometry.lineStartFractions.length) continue;
      final x = size.width * geometry.lineStartFractions[index];
      canvas.drawCircle(Offset(x, trackTop - 6), 2.5, dotPaint);
    }
  }

  @override
  bool shouldRepaint(_RulerPracticePainter old) =>
      old.tokens != tokens ||
      old.geometry != geometry ||
      old.showPracticed != showPracticed;
}

/// The circular thumb, drawn above the practice layer so a bracket or dot
/// crossing the playhead never cuts through it.
class _RulerThumbPainter extends CustomPainter {
  _RulerThumbPainter({
    required this.tokens,
    required this.fraction,
    required this.hovered,
    required this.bright,
  }) : _fillPaint = Paint()..color = bright ? Colors.white : tokens.paper,
       _strokePaint = Paint()
         ..color = tokens.original
         ..style = PaintingStyle.stroke
         ..strokeWidth = 2,
       super(repaint: Listenable.merge([fraction, hovered]));

  final EnjoyThemeTokens tokens;
  final ValueListenable<double> fraction;
  final ValueListenable<bool> hovered;
  final bool bright;
  final Paint _fillPaint;
  final Paint _strokePaint;

  @override
  void paint(Canvas canvas, Size size) {
    final playedWidth = size.width * fraction.value.clamp(0.0, 1.0);
    final thumbRadius = hovered.value ? 8.0 : 6.0;
    final thumbCenter = Offset(playedWidth, size.height / 2);
    canvas.drawCircle(thumbCenter, thumbRadius, _fillPaint);
    canvas.drawCircle(thumbCenter, thumbRadius, _strokePaint);
  }

  @override
  bool shouldRepaint(_RulerThumbPainter old) =>
      old.tokens != tokens || old.bright != bright;
}
