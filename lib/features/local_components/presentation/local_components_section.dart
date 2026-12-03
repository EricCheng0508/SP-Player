import 'package:flutter/material.dart';

import 'package:enjoy_player/features/ai/presentation/settings/widgets/asr_local_components.dart';
import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:enjoy_player/l10n/app_localizations.dart';

class LocalComponentsSectionBody extends StatelessWidget {
  const LocalComponentsSectionBody({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.localComponentsEngineSettings,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          const AsrLocalComponents(
            kinds: [
              ComponentKind.asrRuntime,
              ComponentKind.asrModel,
              ComponentKind.qwenAsrRuntime,
              ComponentKind.qwenAsrModel,
              ComponentKind.qwenAlignerModel,
              ComponentKind.mtRuntime,
              ComponentKind.mtModel,
            ],
            allowArchiveImport: true,
          ),
        ],
      ),
    );
  }
}
