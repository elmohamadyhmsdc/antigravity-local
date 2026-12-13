import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/app_localizations.dart';
import '../../../library_providers.dart';

import '../../../core/router.dart';
import '../../../data/repositories/app_settings.dart';
import '../../../data/repositories/insights_repository.dart';
import '../../../domain/cleanup/background_faces.dart';
import '../../../domain/queue/pc_task_queue.dart';
import '../../../domain/scan/scan_state.dart';
import '../../../providers.dart';
import '../../../ui/actions/action_section.dart';
import '../../../ui/activity/activity_presentation.dart';
import '../../../ui/activity/activity_state_provider.dart';
import '../../../ui/scaffolds/sheet_scaffold.dart';
import '../../review/magic_organize_flow.dart';
import '../../review/review_screen.dart';
import '../../scan/scan_progress_card.dart' show startScan;
import '../../shared/screen_layout.dart';
import '../../shared/empty_state.dart' show confirm;
import 'ai_upgrades_section.dart';

final insightsProvider = StreamProvider.autoDispose<LibraryInsights>(
  (ref) => InsightsRepository(ref.watch(databaseProvider)).watch(),
);

final _libraryRepairRequestedProvider = StreamProvider.autoDispose<bool>(
  (ref) => ref
      .watch(libraryRepositoryProvider)
      .identityRescan
      .watchLibraryRequested(),
);

final _faceRefreshRequestedProvider = StreamProvider.autoDispose<bool>(
  (ref) => ref.watch(libraryRepositoryProvider).faceRefresh.watchRequested(),
);

enum _GroupingRepairAction { rebuild, smartBodyRefresh, rescan, cleanRescan }

class MaintenanceSection extends ConsumerStatefulWidget {
  const MaintenanceSection({
    super.key,
    this.focused = false,
    this.includeUpgrades = false,
  });
  final bool focused;
  final bool includeUpgrades;

  @override
  ConsumerState<MaintenanceSection> createState() => _MaintenanceSectionState();
}

class _MaintenanceSectionState extends ConsumerState<MaintenanceSection> {
  bool _retryingOutlines = false;
  bool _stopOutlineRetry = false;
  bool _requestingLibraryScan = false;

  Future<void> _chooseGroupingRepair() async {
    final l10n = AppLocalizations.of(context);
    final action = await SheetScaffold.show<_GroupingRepairAction>(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, _) {
          final sorting = ref.watch(manualSortRunningProvider);
          final scanning =
              ref.watch(scanProgressProvider).value?.isActive == true;
          final repairRequested =
              ref.watch(_libraryRepairRequestedProvider).value ?? false;
          final repairWaiting = repairRequested && scanning;
          final cleanRescanActive =
              ref.watch(cleanRescanActiveProvider).value ?? false;
          return SheetScaffold(
            title: l10n.groupingRepairTitle,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  key: const Key('settings-regroup-library'),
                  leading: const Icon(Icons.restart_alt),
                  title: Text(l10n.regroupTitle),
                  subtitle: Text(sorting ? l10n.sorting : l10n.regroupHint),
                  onTap: sorting
                      ? null
                      : () => Navigator.pop(
                          context,
                          _GroupingRepairAction.rebuild,
                        ),
                ),
                ListTile(
                  key: const Key('settings-smart-body-refresh'),
                  leading: const Icon(Icons.accessibility_new_outlined),
                  title: const Text('Smart body refresh (photos only)'),
                  subtitle: Text(
                    repairWaiting
                        ? l10n.libraryIdentityRepairQueued
                        : 'Re-scans only multi-body, exposed, or unpaired-body real photos with YOLO11l-seg masks, then regroups. Skips all videos and anime.',
                  ),
                  onTap: repairWaiting
                      ? null
                      : () => Navigator.pop(
                          context,
                          _GroupingRepairAction.smartBodyRefresh,
                        ),
                ),
                ListTile(
                  key: const Key('settings-repair-library-identities'),
                  leading: const Icon(Icons.manage_search_outlined),
                  title: Text(
                    repairRequested && !scanning
                        ? l10n.libraryIdentityRepairContinue
                        : l10n.libraryIdentityRepairTitle,
                  ),
                  subtitle: Text(
                    repairWaiting
                        ? l10n.libraryIdentityRepairQueued
                        : l10n.libraryIdentityRepairHint,
                  ),
                  onTap: repairWaiting
                      ? null
                      : () => Navigator.pop(
                          context,
                          _GroupingRepairAction.rescan,
                        ),
                ),
                ListTile(
                  key: const Key('settings-clean-rescan-library'),
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: Text(
                    cleanRescanActive
                        ? l10n.cleanRescanContinueTitle
                        : l10n.cleanRescanTitle,
                  ),
                  subtitle: Text(
                    cleanRescanActive
                        ? l10n.cleanRescanActiveBanner
                        : l10n.cleanRescanHint,
                  ),
                  onTap: () => Navigator.pop(
                    context,
                    _GroupingRepairAction.cleanRescan,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _GroupingRepairAction.rebuild:
        final confirmed = await confirm(
          context,
          title: l10n.regroupTitle,
          body: l10n.regroupConfirmation,
          confirmLabel: l10n.regroupAction,
          cancelLabel: l10n.cancel,
        );
        if (confirmed && mounted) await sortNow(context, ref, rebuild: true);
      case _GroupingRepairAction.smartBodyRefresh:
        await _confirmAndStartSmartBodyRefresh();
      case _GroupingRepairAction.rescan:
        final repairRequested =
            ref.read(_libraryRepairRequestedProvider).value ?? false;
        await _requestLibraryScan(resume: repairRequested);
      case _GroupingRepairAction.cleanRescan:
        await _confirmAndStartCleanRescan();
      case null:
        return;
    }
  }

  Future<void> _confirmAndStartSmartBodyRefresh() async {
    final l10n = AppLocalizations.of(context);
    final rescan = ref.read(libraryRepositoryProvider).identityRescan;
    final count = await rescan.countSmartBodyRefreshPhotos();
    if (!mounted) return;
    if (count == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No real photos need a body refresh right now. You can run Regroup directly.',
          ),
        ),
      );
      return;
    }
    final confirmed = await confirm(
      context,
      title: 'Smart body refresh ($count photos)',
      body:
          'Re-scan $count real photo${count == 1 ? '' : 's'} (multi-body, exposed, or unpaired-body) with YOLO11l-seg instance masks and masked DINOv2, then run a full regroup?\n\n'
          'All videos, anime/illustrated images, named people, and confirmed faces stay untouched.',
      confirmLabel: 'Start refresh',
      cancelLabel: l10n.cancel,
    );
    if (!confirmed || !mounted) return;
    setState(() => _requestingLibraryScan = true);
    try {
      await startScan(ref, enumerate: false, smartBodyRefresh: true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.scanError('$error'))));
      }
    } finally {
      if (mounted) setState(() => _requestingLibraryScan = false);
    }
  }

  Future<void> _confirmAndStartCleanRescan() async {
    final l10n = AppLocalizations.of(context);
    final cleanActive = ref.read(cleanRescanActiveProvider).value ?? false;
    final pcReady = ref.read(serverStatusProvider).value is ServerReady;
    if (cleanActive) {
      if (!pcReady) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.cleanRescanNeedsPc)));
        }
        return;
      }
      setState(() => _requestingLibraryScan = true);
      try {
        await ref
            .read(pcTaskQueueProvider)
            .enqueue(PcTaskKind.scan, enumerateScan: false);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.cleanRescanStarted)));
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.scanError('$error'))));
        }
      } finally {
        if (mounted) setState(() => _requestingLibraryScan = false);
      }
      return;
    }

    final service = ref.read(cleanRescanServiceProvider);
    final queueState = ref.read(pcTaskQueueProvider).state;
    final running =
        ref.read(scanProgressProvider).value?.isActive == true ||
        queueState.current != null ||
        queueState.queued.isNotEmpty;
    final preview = await service.preview(hasRunningWork: running);
    if (!mounted) return;

    final canStart = pcReady && preview.totalMedia > 0;
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: Text(l10n.cleanRescanConfirmTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.cleanRescanConfirmBody(
                  preview.namedPeople,
                  preview.namedCharacters,
                  preview.confirmedAnchors,
                  preview.totalMedia,
                ),
              ),
              if (!pcReady) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.cleanRescanNeedsPc,
                  style: TextStyle(color: colors.error),
                ),
              ] else if (preview.totalMedia == 0) ...[
                const SizedBox(height: 12),
                Text(
                  l10n.cleanRescanNoMedia,
                  style: TextStyle(color: colors.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(l10n.cancel),
            ),
            TextButton(
              key: const Key('clean-rescan-backup-first'),
              onPressed: () => Navigator.pop(dialogContext, 'backup'),
              child: Text(l10n.cleanRescanBackupFirst),
            ),
            FilledButton(
              key: const Key('clean-rescan-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: canStart
                  ? () => Navigator.pop(dialogContext, 'confirm')
                  : null,
              child: Text(l10n.cleanRescanConfirmAction),
            ),
          ],
        );
      },
    );
    if (!mounted) return;
    if (choice == 'backup') {
      unawaited(context.push(Routes.settingsBackup));
      return;
    }
    if (choice != 'confirm') return;

    setState(() => _requestingLibraryScan = true);
    try {
      final queue = ref.read(pcTaskQueueProvider);
      await queue.pauseCurrent();
      await queue.clearQueued();
      await ref.read(scanEngineProvider).pauseAndWait();
      await service.prepareCleanRescan();
      await queue.enqueue(PcTaskKind.scan, enumerateScan: true);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.cleanRescanStarted)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.scanError('$error'))));
      }
    } finally {
      if (mounted) setState(() => _requestingLibraryScan = false);
    }
  }

  Future<void> _requestLibraryScan({
    required bool resume,
    bool facesOnly = false,
  }) async {
    final l10n = AppLocalizations.of(context);
    if (!resume) {
      final confirmed = await confirm(
        context,
        title: facesOnly
            ? l10n.faceRefreshTitle
            : l10n.libraryIdentityRepairTitle,
        body: facesOnly
            ? l10n.faceRefreshConfirmation
            : l10n.libraryIdentityRepairConfirmation,
        confirmLabel: facesOnly
            ? l10n.faceRefreshStart
            : l10n.libraryIdentityRepairStart,
        cancelLabel: l10n.cancel,
      );
      if (!confirmed || !mounted) return;
    }
    setState(() => _requestingLibraryScan = true);
    try {
      await startScan(
        ref,
        enumerate: false,
        repairLibraryIdentities: !facesOnly,
        refreshFaces: facesOnly,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l10n.scanError('$error'))));
      }
    } finally {
      if (mounted) setState(() => _requestingLibraryScan = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final settings =
        ref.watch(settingsProvider).value ?? const SettingsSnapshot();
    final progress =
        ref.watch(scanProgressProvider).value ?? const ScanProgress();
    final settingsStore = ref.read(appSettingsProvider);
    final insightsAsync = ref.watch(insightsProvider);
    final sorting = ref.watch(manualSortRunningProvider);
    final organizeProgress = ref.watch(magicOrganizeProgressProvider);
    final repairRequested =
        ref.watch(_libraryRepairRequestedProvider).value ?? false;
    final faceRefreshRequested =
        ref.watch(_faceRefreshRequestedProvider).value ?? false;
    final cleanRescanActive =
        ref.watch(cleanRescanActiveProvider).value ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ActionSection(
          key: const Key('library-matching-section'),
          title: l10n.settingsGrouping,
          initiallyExpanded: widget.focused,
          icon: Icons.person_search_outlined,
          subtitle: l10n.groupingAutomaticHint,
          children: [
            ListTile(
              key: const Key('settings-magic-organize'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.auto_fix_high),
              title: Text(l10n.magicOrganizeTitle),
              subtitle: Text(
                organizeProgress != null
                    ? magicOrganizeStageLabel(l10n, organizeProgress)
                    : sorting
                    ? l10n.sorting
                    : l10n.magicOrganizeHint,
              ),
              onTap: sorting || progress.isActive
                  ? null
                  : () => runMagicOrganize(context, ref),
            ),
            ListTile(
              key: const Key('settings-grouping-repair'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.auto_fix_high_outlined),
              title: Text(l10n.groupingRepairTitle),
              subtitle: Text(
                cleanRescanActive
                    ? l10n.cleanRescanActiveBanner
                    : !repairRequested
                    ? (sorting ? l10n.sorting : l10n.groupingRepairHint)
                    : progress.isActive
                    ? l10n.libraryIdentityRepairQueued
                    : l10n.libraryIdentityRepairContinue,
              ),
              onTap: _requestingLibraryScan ? null : _chooseGroupingRepair,
            ),
            ListTile(
              key: const Key('settings-quick-face-scan'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.face_retouching_natural),
              title: Text(
                faceRefreshRequested && !progress.isActive
                    ? l10n.faceRefreshResume
                    : l10n.faceRefreshTitle,
              ),
              subtitle: Text(
                faceRefreshRequested && progress.isActive
                    ? l10n.faceRefreshQueued
                    : l10n.faceRefreshHint,
              ),
              onTap:
                  _requestingLibraryScan ||
                      (faceRefreshRequested && progress.isActive)
                  ? null
                  : () => _requestLibraryScan(
                      resume: faceRefreshRequested,
                      facesOnly: true,
                    ),
            ),
            const SizedBox(height: 12),
            ListTile(
              key: const Key('settings-retry-outlines'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.polyline_outlined),
              title: Text(l10n.outlineRetryTitle),
              subtitle: Text(
                l10n.outlineRetryPending(
                  ref.watch(pendingOutlinesProvider).value ?? 0,
                ),
              ),
              trailing: TextButton(
                onPressed: _retryingOutlines
                    ? () => setState(() => _stopOutlineRetry = true)
                    : (ref.watch(pendingOutlinesProvider).value ?? 0) == 0 ||
                          ref.watch(serverStatusProvider).value
                              is! ServerReady ||
                          ref.watch(scanProgressProvider).value?.isActive ==
                              true
                    ? null
                    : _retryOutlines,
                child: Text(_retryingOutlines ? l10n.pause : l10n.retry),
              ),
            ),
            if (widget.includeUpgrades)
              const AiUpgradesSection(collapsible: false),
            const SizedBox(height: 16),
          ],
        ),
        ActionSection(
          key: const Key('library-maintenance-section'),
          title: l10n.settingsMaintenance,
          initiallyExpanded: widget.focused,
          icon: Icons.build_outlined,
          subtitle: l10n.settingsMaintenanceHint,
          children: [
            // --- Section 5: Scan Actions & Tools ---
            ListTile(
              key: const Key('settings-sort-now'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.auto_fix_high),
              title: Text(l10n.sortNow),
              subtitle: Text(sorting ? l10n.sorting : l10n.sortNowHint),
              onTap: sorting ? null : () => sortNow(context, ref),
            ),
            ListTile(
              key: const Key('settings-clean-background'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.blur_off),
              title: const Text('Clean up background faces'),
              subtitle: const Text(
                'Hide tiny faces and the small faces in crowd photos. They stay in the library and can be restored.',
              ),
              onTap: () => _cleanBackgroundFaces(context, ref),
            ),
            ListTile(
              key: const Key('try-detection'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.center_focus_strong),
              title: Text(l10n.tryDetectionTitle),
              subtitle: Text(l10n.tryDetectionBody),
              onTap: () => context.push(Routes.analyze),
            ),
            SwitchListTile(
              key: const Key('settings-review-advanced'),
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.percent),
              value: settings.reviewAdvanced,
              title: Text(l10n.reviewAdvancedTitle),
              subtitle: Text(l10n.reviewAdvancedBody),
              onChanged: settingsStore.setReviewAdvanced,
            ),
          ],
        ),
        // --- Section 4: Library Overview / Insights ---
        SectionHeading(title: l10n.homeOrganize),
        insightsAsync.when(
          loading: () => const SizedBox.shrink(),
          error: (_, _) => const SizedBox.shrink(),
          data: (data) {
            if (data.stats.isEmpty) return const SizedBox.shrink();
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.insightsCoverage, style: text.titleMedium),
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: data.mediaCount == 0
                          ? 0
                          : data.scanned / data.mediaCount,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      l10n.insightsScanned(data.scanned, data.mediaCount),
                      style: text.bodyMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${l10n.statPhotos}: ${data.stats.photos} · ${l10n.statVideos}: ${data.stats.videos} · ${l10n.insightsFaces}: ${data.stats.faces}',
                      style: text.bodySmall,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  Future<void> _retryOutlines() async {
    setState(() {
      _retryingOutlines = true;
      _stopOutlineRetry = false;
    });
    final backfill = ref.read(outlineBackfillProvider);
    try {
      await backfill.retryPending(
        shouldContinue: () =>
            mounted &&
            !_stopOutlineRetry &&
            !ref.read(scanEngineProvider).isRunning &&
            ref.read(serverStatusProvider).value is ServerReady,
      );
    } finally {
      if (mounted) setState(() => _retryingOutlines = false);
    }
  }
}

/// "Clean up background faces": finds the tiny faces and the small faces of crowd photos already in the
/// library (new scans never store them), asks, hides them, and offers Undo.
Future<void> _cleanBackgroundFaces(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final cleaner = BackgroundFaces(ref.read(databaseProvider));
  final ids = await cleaner.find();
  if (!context.mounted) return;
  if (ids.isEmpty) {
    messenger.showSnackBar(
      const SnackBar(content: Text('No background faces found.')),
    );
    return;
  }
  final yes = await confirm(
    context,
    title: 'Hide ${ids.length} background face${ids.length == 1 ? '' : 's'}?',
    body:
        'Tiny faces and the small faces in crowd photos are hidden from People, Review and grouping. '
        'Nothing is deleted; faces you confirmed by hand are kept. You can undo this right after.',
    confirmLabel: 'Hide',
    cancelLabel: l10n.cancel,
  );
  if (!yes) return;
  await cleaner.hide(ids);
  messenger.showSnackBar(
    SnackBar(
      content: Text('Hid ${ids.length} background faces.'),
      action: SnackBarAction(
        label: l10n.peopleAction('undo'),
        onPressed: () => cleaner.restore(ids),
      ),
    ),
  );
}
