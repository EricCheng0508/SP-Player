import 'package:drift/native.dart';
import 'package:enjoy_player/core/theme/enjoy_tokens.dart';
import 'package:enjoy_player/data/api/api_client_provider.dart';
import 'package:enjoy_player/data/api/byok_secret_store.dart';
import 'package:enjoy_player/data/db/app_database.dart';
import 'package:enjoy_player/data/db/app_database_provider.dart';
import 'package:enjoy_player/features/ai/application/cloud_llm_config_state.dart';
import 'package:enjoy_player/features/ai/data/cloud_profiles_repository.dart';
import 'package:enjoy_player/features/ai/domain/cloud_profile.dart';
import 'package:enjoy_player/features/ai/domain/modality_kind.dart';
import 'package:enjoy_player/features/ai/presentation/settings/widgets/cloud_profile_dialog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';

class _Secrets implements ByokSecretStoreBase {
  String? key;
  int writes = 0;

  @override
  Future<void> deleteApiKey(ModalityKind modality) async => key = null;

  @override
  Future<bool> hasApiKey(ModalityKind modality) async => key != null;

  @override
  Future<String?> readApiKey(ModalityKind modality) async => key;

  @override
  Future<void> writeApiKey(ModalityKind modality, String apiKey) async {
    key = apiKey;
    writes++;
  }
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

void main() {
  for (final presetId in ['anthropic', 'google']) {
    testWidgets(
      '$presetId saves, edits and selects the same protocol and key',
      (tester) async {
        tester.view.physicalSize = const Size(1100, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final db = AppDatabase(executor: NativeDatabase.memory());
        final legacyDb = AppDatabase(executor: NativeDatabase.memory());
        final secrets = _Secrets();
        final client = MockClient(
          (_) async => fail('saving must not query the network'),
        );
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(legacyDb),
            deviceGlobalAppDatabaseProvider.overrideWithValue(db),
            byokSecretStoreProvider.overrideWithValue(secrets),
            httpClientProvider.overrideWithValue(client),
          ],
        );
        final subscription = container.listen(
          cloudLlmConfigStateProvider,
          (_, _) {},
        );
        addTearDown(() async {
          subscription.close();
          container.dispose();
          client.close();
          await db.close();
          await legacyDb.close();
        });
        await tester.runAsync(
          () => container.read(cloudLlmConfigStateProvider.future),
        );
        CloudProfileSelection? selection;
        final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh', 'CN'),
              theme: ThemeData(
                colorScheme: scheme,
                extensions: [EnjoyThemeTokens.build(scheme)],
              ),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () async {
                      selection = await showCloudProfileDialog(
                        context: context,
                        ref: ref,
                        speech: false,
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        final preset = llmPresets.singleWhere(
          (preset) => preset.id == presetId,
        );

        Future<void> openDialog() async {
          selection = null;
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
        }

        Future<void> saveAndWait(String model) async {
          final button = tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, '保存并使用'),
          );
          button.onPressed!();
          for (var attempt = 0; attempt < 200; attempt++) {
            await tester.pump(const Duration(milliseconds: 20));
            if (find.byType(AlertDialog).evaluate().isEmpty) {
              break;
            }
          }
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsNothing);
          final profiles = await tester.runAsync(
            () => container.read(cloudProfilesProvider.future),
          );
          expect(
            profiles!.llm.any((profile) => profile.model == model),
            isTrue,
            reason: 'saved profile for $model',
          );
        }

        await openDialog();
        await tester.tap(find.text('新建配置'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, preset.label));
        await tester.pumpAndSettle();
        await tester.enterText(_field('API 密钥'), 'dialog-fixture-key');
        await saveAndWait(preset.model);
        expect(selection?.llm?.apiSpec, preset.apiSpec);
        expect(selection?.llm?.presetId, preset.id);
        final savedId = selection!.llm!.id;
        final saved = (await tester.runAsync(
          () => container.read(cloudProfilesProvider.future),
        ))!.llm.single;
        expect(saved.apiSpec, preset.apiSpec);
        expect(saved.presetId, preset.id);
        expect(
          (await tester.runAsync(
            () => container.read(cloudLlmConfigStateProvider.future),
          ))!.isCurrent(saved),
          isTrue,
        );

        await openDialog();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(_field('API 密钥')).controller?.text,
          isEmpty,
        );
        expect(
          tester.widget<TextField>(_field('翻译模型')).controller?.text,
          preset.model,
        );
        await tester.enterText(_field('翻译模型'), 'edited-custom-model');
        await saveAndWait('edited-custom-model');
        expect(selection?.llm?.id, savedId);
        expect(selection?.llm?.apiSpec, preset.apiSpec);
        expect(selection?.llm?.presetId, preset.id);
        expect(secrets.writes, 1);
        expect(secrets.key, 'dialog-fixture-key');

        await openDialog();
        await tester.tap(
          find.text(preset.baseUrl.replaceFirst(RegExp(r'^https?://'), '')),
        );
        await tester.runAsync(() async {
          for (var attempt = 0; attempt < 100; attempt++) {
            if (selection?.llm?.model == 'edited-custom-model') return;
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          fail('dialog did not select the saved profile');
        });
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(selection?.llm?.apiSpec, preset.apiSpec);
        expect(secrets.writes, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
