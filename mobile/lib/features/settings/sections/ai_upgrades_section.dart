import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router.dart';
import '../../../l10n/app_localizations.dart';
import '../../../library_providers.dart';

import '../../../domain/pose/pose_semantics_backfill.dart';
import '../../../domain/scan/glint_backfill.dart';
import '../../../domain/sensitive/embedding_backfill.dart';
import '../../../providers.dart';
import '../../../ui/actions/action_section.dart';
import '../../review/magic_organize_flow.dart';
import '../../review/review_screen.dart' show manualSortRunningProvider;

class AiUpgradesSection extends ConsumerWidget {
  const AiUpgradesSection({super.key, this.collapsible = true});
  final bool collapsible;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scanning = ref.watch(scanProgressProvider).value?.isActive == true;
    final cards = [
      _GlintUpgradeCard(scanning: scanning),
      _BodyFingerprintUpgradeCard(scanning: scanning),
      _PoseSemanticsUpgradeCard(scanning: scanning),
    ];
    if (!collapsible) return Column(children: cards);
    return ActionSection(
      key: const Key('settings-ai-upgrades'),
      title: AppLocalizations.of(context).settingsAiAccuracy,
      icon: Icons.verified_user_outlined,
      children: cards,
    );
  }
}

class _GlintUpgradeCard extends ConsumerWidget {
  const _GlintUpgradeCard({required this.scanning});

  final bool scanning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final summary = ref.watch(glintBackfillSummaryProvider).value;
    final progress =
        ref.watch(glintBackfillProgressProvider).value ??
        const GlintBackfillProgress();
    final serverStatus = ref.watch(serverStatusProvider).value;
    final caps = switch (serverStatus) {
      ServerReady(:final capabilities) => capabilities,
      ServerBusy(:final capabilities) => capabilities,
      _ => null,
    };
    final hasGlint = caps?.engines.faceGlintV2 ?? false;
    final serverReady = serverStatus is ServerReady;
    final total = summary?.total ?? progress.total;
    final upgraded = summary?.upgraded ?? progress.upgraded;
    final skipped = summary?.skipped ?? progress.skipped;
    final pending =
        summary?.pending ?? (total - upgraded - skipped).clamp(0, total);
    final canStart =
        !progress.running &&
        !scanning &&
        serverReady &&
        hasGlint &&
        pending > 0;

    final statusLine = total == 0
        ? l10n.glintUpgradeNoFaces
        : pending == 0 && skipped == 0
        ? l10n.glintUpgradeAllDone(total)
        : l10n.glintUpgradeProgress(upgraded, total);

    final String? availabilityHint = serverStatus is! ServerReady
        ? l10n.glintUpgradeNeedsPc
        : !hasGlint
        ? l10n.settingsFaceAccuracyUnavailable
        : null;

    return Card(
      key: const Key('settings-glint-upgrade'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.verified_user_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.settingsFaceAccuracy,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (hasGlint)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(l10n.controlPcReady),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(statusLine, style: Theme.of(context).textTheme.bodyMedium),
            if (availabilityHint != null) ...[
              const SizedBox(height: 4),
              Text(
                availabilityHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (skipped > 0 && !progress.running) ...[
              const SizedBox(height: 4),
              Text(
                l10n.upgradeSkippedHint(skipped),
                key: const Key('settings-glint-skipped'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (progress.lastError != null) ...[
              const SizedBox(height: 4),
              Text(
                progress.lastError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
            if (progress.running && total > 0) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: ((upgraded + skipped) / total).clamp(0.0, 1.0),
              ),
            ],
            if (pending > 0 || progress.running) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (progress.running)
                    OutlinedButton(
                      key: const Key('settings-glint-pause'),
                      onPressed: () => ref.read(glintBackfillProvider).pause(),
                      child: Text(l10n.pause),
                    )
                  else
                    FilledButton.tonal(
                      key: const Key('settings-glint-start'),
                      onPressed: canStart
                          ? () => ref.read(glintBackfillProvider).run()
                          : null,
                      child: Text(
                        progress.paused || progress.processed > 0
                            ? l10n.resume
                            : l10n.glintUpgradeStart,
                      ),
                    ),
                ],
              ),
            ] else if (total > 0 && pending == 0) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (skipped > 0)
                      TextButton(
                        key: const Key('settings-glint-retry-skipped'),
                        onPressed: scanning || !serverReady || !hasGlint
                            ? null
                            : () async {
                                final worker = ref.read(glintBackfillProvider);
                                await worker.resetSkipped();
                                await worker.run();
                              },
                        child: Text(l10n.upgradeRetrySkipped),
                      ),
                    FilledButton.tonalIcon(
                      key: const Key('settings-glint-magic-organize'),
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: Text(l10n.magicOrganizeAfterGlintCta),
                      onPressed:
                          ref.watch(manualSortRunningProvider) ||
                              scanning ||
                              !serverReady
                          ? null
                          : () => runMagicOrganize(context, ref),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _BodyFingerprintUpgradeCard extends ConsumerWidget {
  const _BodyFingerprintUpgradeCard({required this.scanning});

  final bool scanning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final summary = ref.watch(bodyBackfillSummaryProvider).value;
    final progress =
        ref.watch(bodyBackfillProgressProvider).value ??
        const BodyBackfillProgress();
    final serverStatus = ref.watch(serverStatusProvider).value;
    final caps = switch (serverStatus) {
      ServerReady(:final capabilities) => capabilities,
      ServerBusy(:final capabilities) => capabilities,
      _ => null,
    };
    final hasBodyModels =
        (caps?.engines.sensitiveDetection ?? false) &&
        (caps?.engines.bodyEmbeddings ?? false);
    final serverReady = serverStatus is ServerReady;
    final total = summary?.total ?? progress.total;
    final upgraded = summary?.upgraded ?? progress.upgraded;
    final skipped = summary?.skipped ?? progress.skipped;
    final pending =
        summary?.pending ?? (total - upgraded - skipped).clamp(0, total);
    final canStart =
        !progress.running &&
        !scanning &&
        serverReady &&
        hasBodyModels &&
        pending > 0;

    final statusLine = total == 0
        ? l10n.bodyUpgradeNoPhotos
        : pending == 0 && skipped == 0
        ? l10n.bodyUpgradeAllDone(total)
        : l10n.bodyUpgradeProgress(upgraded, total);

    final String? availabilityHint = serverStatus is! ServerReady
        ? l10n.bodyUpgradeNeedsPc
        : !hasBodyModels
        ? l10n.settingsBodyAccuracyUnavailable
        : null;

    return Card(
      key: const Key('settings-body-upgrade'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.accessibility_new_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.settingsBodyAccuracy,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (hasBodyModels)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(l10n.controlPcReady),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(statusLine, style: Theme.of(context).textTheme.bodyMedium),
            if (availabilityHint != null) ...[
              const SizedBox(height: 4),
              Text(
                availabilityHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (skipped > 0 && !progress.running) ...[
              const SizedBox(height: 4),
              Text(
                l10n.upgradeSkippedHint(skipped),
                key: const Key('settings-body-skipped'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (progress.lastError != null) ...[
              const SizedBox(height: 4),
              Text(
                progress.lastError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
            if (progress.running && total > 0) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: ((upgraded + skipped) / total).clamp(0.0, 1.0),
              ),
            ],
            if (pending > 0 || progress.running) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (progress.running)
                    OutlinedButton(
                      key: const Key('settings-body-pause'),
                      onPressed: () =>
                          ref.read(embeddingBackfillProvider).pause(),
                      child: Text(l10n.pause),
                    )
                  else
                    FilledButton.tonal(
                      key: const Key('settings-body-start'),
                      onPressed: canStart
                          ? () => ref
                                .read(embeddingBackfillProvider)
                                .runFullUpgrade()
                          : null,
                      child: Text(
                        progress.paused || progress.processed > 0
                            ? l10n.resume
                            : l10n.bodyUpgradeStart,
                      ),
                    ),
                ],
              ),
            ] else if (total > 0 && pending == 0) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (skipped > 0)
                      TextButton(
                        key: const Key('settings-body-retry-skipped'),
                        onPressed: scanning || !serverReady || !hasBodyModels
                            ? null
                            : () async {
                                final worker = ref.read(
                                  embeddingBackfillProvider,
                                );
                                await worker.resetSkipped();
                                await worker.runFullUpgrade();
                              },
                        child: Text(l10n.upgradeRetrySkipped),
                      ),
                    FilledButton.tonalIcon(
                      key: const Key('settings-body-magic-organize'),
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: Text(l10n.magicOrganizeAfterGlintCta),
                      onPressed:
                          ref.watch(manualSortRunningProvider) ||
                              scanning ||
                              !serverReady
                          ? null
                          : () => runMagicOrganize(context, ref),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PoseSemanticsUpgradeCard extends ConsumerWidget {
  const _PoseSemanticsUpgradeCard({required this.scanning});

  final bool scanning;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final summary = ref.watch(poseSemanticsSummaryProvider).value;
    final progress =
        ref.watch(poseSemanticsProgressProvider).value ??
        const PoseSemanticsProgress();
    final serverStatus = ref.watch(serverStatusProvider).value;
    final caps = switch (serverStatus) {
      ServerReady(:final capabilities) => capabilities,
      ServerBusy(:final capabilities) => capabilities,
      _ => null,
    };
    final hasModel = caps?.engines.poseSemantics ?? false;
    final serverReady = serverStatus is ServerReady;
    final total = summary?.total ?? progress.total;
    final upgraded = summary?.upgraded ?? progress.upgraded;
    final skipped = summary?.skipped ?? progress.skipped;
    final pending =
        summary?.pending ?? (total - upgraded - skipped).clamp(0, total);
    final canStart =
        !progress.running &&
        !scanning &&
        serverReady &&
        hasModel &&
        pending > 0;

    final statusLine = total == 0
        ? l10n.poseSemanticsUpgradeNoBodies
        : pending == 0 && skipped == 0
        ? l10n.poseSemanticsUpgradeAllDone(total)
        : l10n.poseSemanticsUpgradeProgress(upgraded, total);

    final String? availabilityHint = serverStatus is! ServerReady
        ? l10n.poseSemanticsUpgradeNeedsPc
        : !hasModel
        ? l10n.poseSemanticsUpgradeModelMissing
        : null;

    return Card(
      key: const Key('settings-pose-semantics-upgrade'),
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.accessibility_new, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.poseSemanticsUpgradeTitle,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (hasModel)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(l10n.poseSemanticsUpgradeBadgeReady),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(statusLine, style: Theme.of(context).textTheme.bodyMedium),
            if (availabilityHint != null) ...[
              const SizedBox(height: 4),
              Text(
                availabilityHint,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (skipped > 0 && !progress.running) ...[
              const SizedBox(height: 4),
              Text(
                l10n.upgradeSkippedHint(skipped),
                key: const Key('settings-pose-semantics-skipped'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (progress.lastError != null) ...[
              const SizedBox(height: 4),
              Text(
                progress.lastError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
            if (progress.running && total > 0) ...[
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: ((upgraded + skipped) / total).clamp(0.0, 1.0),
              ),
            ],
            if (pending > 0 || progress.running) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (progress.running)
                    OutlinedButton(
                      key: const Key('settings-pose-semantics-pause'),
                      onPressed: () =>
                          ref.read(poseSemanticsBackfillProvider).pause(),
                      child: Text(l10n.pause),
                    )
                  else
                    FilledButton.tonal(
                      key: const Key('settings-pose-semantics-start'),
                      onPressed: canStart
                          ? () => ref.read(poseSemanticsBackfillProvider).run()
                          : null,
                      child: Text(
                        progress.paused || progress.processed > 0
                            ? l10n.resume
                            : l10n.poseSemanticsUpgradeStart,
                      ),
                    ),
                ],
              ),
            ] else if (total > 0 && pending == 0) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (skipped > 0)
                      TextButton(
                        key: const Key('settings-pose-semantics-retry-skipped'),
                        onPressed: scanning || !serverReady || !hasModel
                            ? null
                            : () async {
                                final worker = ref.read(
                                  poseSemanticsBackfillProvider,
                                );
                                await worker.resetSkipped();
                                await worker.run();
                              },
                        child: Text(l10n.upgradeRetrySkipped),
                      ),
                    FilledButton.tonalIcon(
                      key: const Key('settings-pose-semantics-browse'),
                      icon: const Icon(Icons.accessibility_new, size: 18),
                      label: Text(l10n.poseSemanticsBrowseCta),
                      onPressed: () => context.push(Routes.bodies),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
