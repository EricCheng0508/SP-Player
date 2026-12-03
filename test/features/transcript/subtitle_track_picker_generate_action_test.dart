import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:enjoy_player/core/theme/enjoy_icons.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/features/transcript/presentation/subtitle_track_picker_actions.dart';
import 'package:enjoy_player/features/transcript/presentation/transcript_actions.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

Widget _wrap(Widget child) {
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF003366));
  return MaterialApp(
    theme: ThemeData(
      colorScheme: scheme,
      extensions: [EnjoyThemeTokens.build(scheme)],
    ),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

TranscriptAction _action(
  TranscriptActionKind kind,
  String label, {
  Future<void> Function()? run,
}) => TranscriptAction(
  kind: kind,
  icon: EnjoyIcons.waveform,
  label: label,
  run: (_) => run == null ? Future<void>.value() : run(),
);

TranscriptAction _transcribe(Future<void> Function() run) =>
    _action(TranscriptActionKind.aiTranscript, 'Transcribe again…', run: run);

const _moreToggle = ValueKey('transcript-actions-more-toggle');

void main() {
  testWidgets('lists each action under the Transcript heading', (tester) async {
    await tester.pumpWidget(
      _wrap(TranscriptActionsList(actions: [_transcribe(() async {})])),
    );

    expect(find.text('TRANSCRIPT'), findsOneWidget);
    expect(find.text('Transcribe again…'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('transcript-action-aiTranscript')),
      findsOneWidget,
    );
    expect(
      find.byKey(_moreToggle),
      findsNothing,
      reason: 'a list of only discoverable actions needs no More group',
    );
  });

  testWidgets('generation, import and word timings stay out of the group', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        TranscriptActionsList(
          actions: [
            _action(TranscriptActionKind.edit, 'Edit transcript'),
            _action(TranscriptActionKind.importFile, 'Add a subtitle file…'),
            _action(TranscriptActionKind.aiTranscript, 'Create AI transcript'),
            _action(TranscriptActionKind.wordTimings, 'Add word timings & IPA'),
            _action(TranscriptActionKind.refreshCloud, 'Refresh from cloud'),
            _action(TranscriptActionKind.downloadTranscript, 'Download'),
          ],
        ),
      ),
    );

    expect(find.text('Edit transcript'), findsOneWidget);
    expect(find.text('Add a subtitle file…'), findsOneWidget);
    expect(find.text('Create AI transcript'), findsOneWidget);
    // Word timings stay visible: the Display switches are hidden until the
    // track has them, so this row is the only pointer to that job.
    expect(find.text('Add word timings & IPA'), findsOneWidget);
    // Only the infrequent maintenance actions fold away by default.
    expect(find.text('Refresh from cloud'), findsNothing);
    expect(find.text('Download'), findsNothing);
    expect(find.byKey(_moreToggle), findsOneWidget);
  });

  testWidgets('the collapsed group reveals the maintenance actions', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        TranscriptActionsList(
          actions: [
            _action(TranscriptActionKind.aiTranscript, 'Create AI transcript'),
            _action(TranscriptActionKind.refreshCloud, 'Refresh from cloud'),
            _action(TranscriptActionKind.downloadTranscript, 'Download'),
          ],
        ),
      ),
    );

    expect(find.text('Refresh from cloud'), findsNothing);
    await tester.tap(find.byKey(_moreToggle));
    await tester.pumpAndSettle();

    expect(find.text('Refresh from cloud'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);

    await tester.tap(find.byKey(_moreToggle));
    await tester.pumpAndSettle();
    expect(find.text('Refresh from cloud'), findsNothing);
  });

  testWidgets('stays busy while the action runs', (tester) async {
    final completer = Completer<void>();
    await tester.pumpWidget(
      _wrap(
        TranscriptActionsList(actions: [_transcribe(() => completer.future)]),
      ),
    );

    await tester.tap(find.text('Transcribe again…'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    completer.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('ignores a second tap while the action is in flight', (
    tester,
  ) async {
    final completer = Completer<void>();
    var invocations = 0;
    await tester.pumpWidget(
      _wrap(
        TranscriptActionsList(
          actions: [
            _transcribe(() {
              invocations++;
              return completer.future;
            }),
          ],
        ),
      ),
    );

    final tile = find.byType(ListTile).first;
    await tester.tap(tile);
    await tester.pump();
    await tester.tap(tile);
    await tester.pump();
    expect(invocations, 1);

    completer.complete();
    await tester.pumpAndSettle();
  });
}
