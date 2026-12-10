import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router.dart';
import '../../../l10n/app_localizations.dart';
import '../../../library_providers.dart';

import '../../../domain/pose/pose_semantics_backfill.dart';
import '../../../domain/queue/pc_task_queue.dart';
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
    final queueState =
        ref.watch(pcTaskQueueStateProvider).value ??
        ref.read(pcTaskQueueProvider).state;
    final hasGlint = caps?.engines.faceGlintV2 ?? false;
    final serverReachable =
        serverStatus is ServerReady || serverStatus is ServerBusy;
    final otherBusy =
        scanning || queueState.isRunning || serverStatus is ServerBusy;
    final total = summary?.total ?? progress.total;
    final upgraded = summary?.upgraded ?? progress.upgraded;
    final skipped = summary?.skipped ?? progress.skipped;
    final pending =
        summary?.pending ?? (total - upgraded - skipped).clamp(0, total);
    final queuePos = queueState.positionOf(PcTaskKind.faceUpgrade);
    final queuedTask = queueState.taskForKind(PcTaskKind.faceUpgrade);
    final canStart =
        !progress.running && serverReachable && hasGlint && pending > 0;

    final statusLine = total == 0
        ? l10n.glintUpgradeNoFaces
        : pending == 0 && skipped == 0
        ? l10n.glintUpgradeAllDone(total)
        : l10n.glintUpgradeProgress(upgraded, total);

    final String? availabilityHint = !serverReachable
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
              _UpgradeQueueActionRow(
                running: progress.running,
                pausedOrResumable: progress.paused || progress.processed > 0,
                canStart: canStart,
                otherBusy: otherBusy,
                queuePos: queuePos,
                queuedTask: queuedTask,
                pauseKey: const Key('settings-glint-pause'),
                startKey: const Key('settings-glint-start'),
                startLabel: l10n.glintUpgradeStart,
                onPause: () {
                  if (queueState.current?.kind == PcTaskKind.faceUpgrade) {
                    ref.read(pcTaskQueueProvider).pauseCurrent();
                  } else {
                    ref.read(glintBackfillProvider).pause();
                  }
                },
                onEnqueue: () => _enqueueUpgrade(
                  context,
                  ref,
                  PcTaskKind.faceUpgrade,
                  otherBusy: otherBusy,
                ),
                onRemove: (id) =>
                    ref.read(pcTaskQueueProvider).removeQueued(id),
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
                        onPressed: !serverReachable || !hasGlint
                            ? null
                            : () => _enqueueUpgrade(
                                context,
                                ref,
                                PcTaskKind.faceUpgrade,
                                otherBusy: otherBusy,
                                retrySkipped: true,
                              ),
                        child: Text(l10n.upgradeRetrySkipped),
                      ),
                    FilledButton.tonalIcon(
                      key: const Key('settings-glint-magic-organize'),
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: Text(l10n.magicOrganizeAfterGlintCta),
                      onPressed:
                          ref.watch(manualSortRunningProvider) ||
                              !serverReachable
                          ? null
                          : () => enqueueOrRunMagicOrganize(context, ref),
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
    final queueState =
        ref.watch(pcTaskQueueStateProvider).value ??
        ref.read(pcTaskQueueProvider).state;
    final hasBodyModels =
        (caps?.engines.sensitiveDetection ?? false) &&
        (caps?.engines.bodyEmbeddings ?? false);
    final serverReachable =
        serverStatus is ServerReady || serverStatus is ServerBusy;
    final otherBusy =
        scanning || queueState.isRunning || serverStatus is ServerBusy;
    final total = summary?.total ?? progress.total;
    final upgraded = summary?.upgraded ?? progress.upgraded;
    final skipped = summary?.skipped ?? progress.skipped;
    final pending =
        summary?.pending ?? (total - upgraded - skipped).clamp(0, total);
    final queuePos = queueState.positionOf(PcTaskKind.bodyUpgrade);
    final queuedTask = queueState.taskForKind(PcTaskKind.bodyUpgrade);
    final canStart =
        !progress.running && serverReachable && hasBodyModels && pending > 0;

    final statusLine = total == 0
        ? l10n.bodyUpgradeNoPhotos
        : pending == 0 && skipped == 0
        ? l10n.bodyUpgradeAllDone(total)
        : l10n.bodyUpgradeProgress(upgraded, total);

    final String? availabilityHint = !serverReachable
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
              _UpgradeQueueActionRow(
                running: progress.running,
                pausedOrResumable: progress.paused || progress.processed > 0,
                canStart: canStart,
                otherBusy: otherBusy,
                queuePos: queuePos,
                queuedTask: queuedTask,
                pauseKey: const Key('settings-body-pause'),
                startKey: const Key('settings-body-start'),
                startLabel: l10n.bodyUpgradeStart,
                onPause: () {
                  if (queueState.current?.kind == PcTaskKind.bodyUpgrade) {
                    ref.read(pcTaskQueueProvider).pauseCurrent();
                  } else {
                    ref.read(embeddingBackfillProvider).pause();
                  }
                },
                onEnqueue: () => _enqueueUpgrade(
                  context,
                  ref,
                  PcTaskKind.bodyUpgrade,
                  otherBusy: otherBusy,
                ),
                onRemove: (id) =>
                    ref.read(pcTaskQueueProvider).removeQueued(id),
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
                        onPressed: !serverReachable || !hasBodyModels
                            ? null
                            : () => _enqueueUpgrade(
                                context,
                                ref,
                                PcTaskKind.bodyUpgrade,
                                otherBusy: otherBusy,
                                retrySkipped: true,
                              ),
                        child: Text(l10n.upgradeRetrySkipped),
                      ),
                    FilledButton.tonalIcon(
                      key: const Key('settings-body-magic-organize'),
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: Text(l10n.magicOrganizeAfterGlintCta),
                      onPressed:
                          ref.watch(manualSortRunningProvider) ||
                              !serverReachable
                          ? null
                          : () => enqueueOrRunMagicOrganize(context, ref),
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
    final queueState =
        ref.watch(pcTaskQueueStateProvider).value ??
        ref.read(pcTaskQueueProvider).state;
    final hasModel = caps?.engines.poseSemantics ?? false;
    final serverReachable =
        serverStatus is ServerReady || serverStatus is ServerBusy;
    final otherBusy =
        scanning || queueState.isRunning || serverStatus is ServerBusy;
    final total = summary?.total ?? progress.total;
    final upgraded = summary?.upgraded ?? progress.upgraded;
    final skipped = summary?.skipped ?? progress.skipped;
    final pending =
        summary?.pending ?? (total - upgraded - skipped).clamp(0, total);
    final queuePos = queueState.positionOf(PcTaskKind.poseSemantics);
    final queuedTask = queueState.taskForKind(PcTaskKind.poseSemantics);
    final canStart =
        !progress.running && serverReachable && hasModel && pending > 0;

    final statusLine = total == 0
        ? l10n.poseSemanticsUpgradeNoBodies
        : pending == 0 && skipped == 0
        ? l10n.poseSemanticsUpgradeAllDone(total)
        : l10n.poseSemanticsUpgradeProgress(upgraded, total);

    final String? availabilityHint = !serverReachable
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
              _UpgradeQueueActionRow(
                running: progress.running,
                pausedOrResumable: progress.paused || progress.processed > 0,
                canStart: canStart,
                otherBusy: otherBusy,
                queuePos: queuePos,
                queuedTask: queuedTask,
                pauseKey: const Key('settings-pose-semantics-pause'),
                startKey: const Key('settings-pose-semantics-start'),
                startLabel: l10n.poseSemanticsUpgradeStart,
                onPause: () {
                  if (queueState.current?.kind == PcTaskKind.poseSemantics) {
                    ref.read(pcTaskQueueProvider).pauseCurrent();
                  } else {
                    ref.read(poseSemanticsBackfillProvider).pause();
                  }
                },
                onEnqueue: () => _enqueueUpgrade(
                  context,
                  ref,
                  PcTaskKind.poseSemantics,
                  otherBusy: otherBusy,
                ),
                onRemove: (id) =>
                    ref.read(pcTaskQueueProvider).removeQueued(id),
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
                        onPressed: !serverReachable || !hasModel
                            ? null
                            : () => _enqueueUpgrade(
                                context,
                                ref,
                                PcTaskKind.poseSemantics,
                                otherBusy: otherBusy,
                                retrySkipped: true,
                              ),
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

Future<void> _enqueueUpgrade(
  BuildContext context,
  WidgetRef ref,
  PcTaskKind kind, {
  required bool otherBusy,
  bool retrySkipped = false,
}) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final queue = ref.read(pcTaskQueueProvider);
  final existingPos = queue.state.positionOf(kind);
  await queue.enqueue(kind, retrySkipped: retrySkipped);
  final pos = queue.state.positionOf(kind) ?? 1;
  if (otherBusy && messenger != null && messenger.mounted && pos > 0) {
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            existingPos != null
                ? l10n.queueAlreadyQueuedSnack(pos)
                : l10n.queueAddedSnack(pos),
          ),
        ),
      );
  }
}

class _UpgradeQueueActionRow extends StatelessWidget {
  const _UpgradeQueueActionRow({
    required this.running,
    required this.pausedOrResumable,
    required this.canStart,
    required this.otherBusy,
    required this.queuePos,
    required this.queuedTask,
    required this.pauseKey,
    required this.startKey,
    required this.startLabel,
    required this.onPause,
    required this.onEnqueue,
    required this.onRemove,
  });

  final bool running;
  final bool pausedOrResumable;
  final bool canStart;
  final bool otherBusy;
  final int? queuePos;
  final PcQueuedTask? queuedTask;
  final Key pauseKey;
  final Key startKey;
  final String startLabel;
  final VoidCallback onPause;
  final VoidCallback onEnqueue;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (running) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          OutlinedButton(
            key: pauseKey,
            onPressed: onPause,
            child: Text(l10n.pause),
          ),
        ],
      );
    }
    if (queuedTask?.status == PcTaskStatus.waitingForPc) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text(l10n.queueWaitingForPc),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: pauseKey,
            onPressed: onPause,
            child: Text(l10n.pause),
          ),
        ],
      );
    }
    if (queuePos != null && queuePos! > 0 && queuedTask != null) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Chip(
            visualDensity: VisualDensity.compact,
            label: Text(l10n.queuePositionChip(queuePos!)),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () => onRemove(queuedTask!.id),
            child: Text(l10n.queueRemove),
          ),
        ],
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        FilledButton.tonal(
          key: startKey,
          onPressed: canStart ? onEnqueue : null,
          child: Text(
            otherBusy
                ? l10n.queueAdd
                : pausedOrResumable
                ? l10n.resume
                : startLabel,
          ),
        ),
      ],
    );
  }
}
