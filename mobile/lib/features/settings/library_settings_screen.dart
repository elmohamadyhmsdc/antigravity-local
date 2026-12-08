import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import '../scan/video_scan_mode_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/repositories/app_settings.dart';
import '../../data/repositories/insights_repository.dart';
import '../../domain/cleanup/background_faces.dart';
import '../../domain/scan/glint_backfill.dart';
import '../../domain/scan/scan_state.dart';
import '../../domain/sensitive/embedding_backfill.dart';
import '../../l10n/app_localizations.dart';
import 'move_without_asking_tile.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../review/magic_organize_flow.dart';
import '../review/review_screen.dart';
import '../scan/scan_media_selector.dart';
import '../scan/scan_progress_card.dart';
import '../shared/empty_state.dart';
import '../shared/screen_layout.dart';
import '../../ui/actions/action_section.dart';
import '../../ui/scaffolds/sheet_scaffold.dart';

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

enum _GroupingRepairAction { rebuild, rescan }

/// S3 — Library & Scanning settings screen.
/// Unifies album sources, scan defaults, grouping, insights, and analysis.
class LibrarySettingsScreen extends ConsumerStatefulWidget {
  const LibrarySettingsScreen({super.key});

  @override
  ConsumerState<LibrarySettingsScreen> createState() =>
      _LibrarySettingsScreenState();
}

class _LibrarySettingsScreenState extends ConsumerState<LibrarySettingsScreen> {
  double? _gateDraft;
  bool _retryingOutlines = false;
  bool _stopOutlineRetry = false;
  bool _cleaningFolders = false;
  bool _requestingLibraryScan = false;

  Future<void> _pruneEmptyFolders() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _cleaningFolders = true);
    var message = l10n.folderCleanupFailed;
    try {
      final removed = await ref
          .read(personMediaOrganizerProvider)
          .pruneEmptyFolders();
      message = removed == null
          ? l10n.folderCleanupNeedsAccess
          : l10n.folderCleanupResult(removed);
    } catch (_) {
      // Surface the failure and let the user retry from this section.
    } finally {
      if (mounted) {
        setState(() => _cleaningFolders = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  String _sharedPolicyTitle(AppLocalizations l10n, SharedFolderPolicy policy) =>
      switch (policy) {
        SharedFolderPolicy.smartShared => l10n.sharedFolderPolicySmartShared,
        SharedFolderPolicy.singleShared => l10n.sharedFolderPolicySingleShared,
        SharedFolderPolicy.primaryOwner => l10n.sharedFolderPolicyPrimaryOwner,
        SharedFolderPolicy.askManually => l10n.sharedFolderPolicyAskManually,
      };

  String _sharedPolicyDescription(
    AppLocalizations l10n,
    SharedFolderPolicy policy,
    int minMedia,
  ) => switch (policy) {
    SharedFolderPolicy.smartShared => l10n.sharedFolderPolicySmartSharedDesc(
      minMedia,
    ),
    SharedFolderPolicy.singleShared => l10n.sharedFolderPolicySingleSharedDesc,
    SharedFolderPolicy.primaryOwner => l10n.sharedFolderPolicyPrimaryOwnerDesc,
    SharedFolderPolicy.askManually => l10n.sharedFolderPolicyAskManuallyDesc,
  };

  Future<void> _chooseSharedFolderPolicy(SettingsSnapshot settings) async {
    final l10n = AppLocalizations.of(context);
    final picked = await SheetScaffold.show<SharedFolderPolicy>(
      context: context,
      builder: (context) => SheetScaffold(
        title: l10n.sharedFolderPolicyTitle,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final policy in SharedFolderPolicy.values)
              ListTile(
                key: Key('settings-shared-policy-${policy.name}'),
                leading: Icon(
                  settings.sharedFolderPolicy == policy
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(_sharedPolicyTitle(l10n, policy)),
                subtitle: Text(
                  _sharedPolicyDescription(
                    l10n,
                    policy,
                    settings.sharedPairMinMedia,
                  ),
                ),
                onTap: () => Navigator.pop(context, policy),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      await ref.read(appSettingsProvider).setSharedFolderPolicy(picked);
    }
  }

  Future<void> _chooseGroupingRepair() async {
    final l10n = AppLocalizations.of(context);
    final action = await SheetScaffold.show<_GroupingRepairAction>(
      context: context,
      builder: (context) => Consumer(
        builder: (context, ref, _) {
          final sorting = ref.watch(manualSortRunningProvider);
          final scanning = ref.watch(scanProgressProvider).value?.isActive == true;
          final repairRequested =
              ref.watch(_libraryRepairRequestedProvider).value ?? false;
          final repairWaiting = repairRequested && scanning;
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
      case _GroupingRepairAction.rescan:
        final repairRequested =
            ref.read(_libraryRepairRequestedProvider).value ?? false;
        await _requestLibraryScan(resume: repairRequested);
      case null:
        return;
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
    final albums = ref.watch(albumsProvider);
    final settings =
        ref.watch(settingsProvider).value ?? const SettingsSnapshot();
    final progress =
        ref.watch(scanProgressProvider).value ?? const ScanProgress();
    final counts = ref.watch(scanCountsProvider).value;
    final settingsStore = ref.read(appSettingsProvider);
    final chosen = settings.albumIds.toSet();
    final illustrated = settings.characterAlbumIds.toSet();
    final gate = _gateDraft ?? settings.qualityGate;
    final insightsAsync = ref.watch(insightsProvider);
    final sorting = ref.watch(manualSortRunningProvider);
    final repairRequested =
        ref.watch(_libraryRepairRequestedProvider).value ?? false;
    final faceRefreshRequested =
        ref.watch(_faceRefreshRequestedProvider).value ?? false;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settingsLibrarySection)),
      bottomNavigationBar: StickyActionBar(
        child: FilledButton.icon(
          key: const Key('scan-start'),
          icon: const Icon(Icons.play_arrow),
          label: Text(chosen.isEmpty ? l10n.chooseAlbumsFirst : l10n.scanNow),
          onPressed: progress.isActive || chosen.isEmpty
              ? null
              : () => ref.read(scanEngineProvider).start(),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const ScanProgressCard(),
          if (counts != null && counts.remaining > 0)
            TextButton.icon(
              key: const Key('scan-continue-queue'),
              icon: const Icon(Icons.play_arrow),
              label: Text(l10n.scanContinueQueue),
              onPressed: progress.isActive
                  ? null
                  : () => startScan(ref, enumerate: false),
            ),
          if (counts != null && counts.total > 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                l10n.scanCountsLine(
                  counts.done,
                  counts.remaining,
                  counts.failed,
                ),
                key: const Key('scan-counts'),
                style: text.bodySmall,
              ),
            ),
          const SizedBox(height: 8),

          ActionSection(
            key: const Key('library-sources-section'),
            title: l10n.albumsTitle,
            icon: Icons.folder_outlined,
            initiallyExpanded: chosen.isEmpty,
            subtitle: '${chosen.length} sources selected',
            children: [
              Text(l10n.albumsHint, style: text.bodySmall),
              const SizedBox(height: 8),
              albums.when(
                loading: () => const LoadingBox(),
                error: (_, _) =>
                    RetryState(onRetry: () => ref.invalidate(albumsProvider)),
                data: (list) {
                  if (list.isEmpty) {
                    return EmptyState(
                      icon: Icons.photo_library_outlined,
                      title: l10n.noPhotoAccessTitle,
                      body: l10n.noPhotoAccessBody,
                      actionLabel: l10n.allowPhotoAccess,
                      onAction: () => ref.invalidate(albumsProvider),
                    );
                  }
                  final allAlbum = list.firstWhereOrNull((a) => a.isAll);
                  final individualAlbums = list.where((a) => !a.isAll).toList();
                  final targetAlbums = individualAlbums.isNotEmpty
                      ? individualAlbums
                      : list;
                  final targetIds = targetAlbums.map((a) => a.id).toSet();
                  final isAllSelected =
                      targetIds.isNotEmpty &&
                      targetIds.every(chosen.contains) &&
                      (individualAlbums.isEmpty ||
                          (allAlbum != null
                              ? !chosen.contains(allAlbum.id)
                              : true));

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          TextButton.icon(
                            key: const Key('albums-select-all'),
                            icon: const Icon(Icons.select_all, size: 18),
                            label: Text(l10n.selectAll),
                            onPressed: progress.isActive || isAllSelected
                                ? null
                                : () => settingsStore.setAlbumIds(targetIds),
                          ),
                          TextButton.icon(
                            key: const Key('albums-deselect-all'),
                            icon: const Icon(Icons.deselect, size: 18),
                            label: Text(l10n.deselectAll),
                            onPressed: progress.isActive || chosen.isEmpty
                                ? null
                                : () => settingsStore.setAlbumIds(const {}),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Card(
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (final a in list) ...[
                              CheckboxListTile(
                                key: Key('album-${a.id}'),
                                value: chosen.contains(a.id),
                                title: Text(a.isAll ? l10n.allMedia : a.name),
                                subtitle: Text(l10n.mediaCount(a.count)),
                                onChanged: progress.isActive
                                    ? null
                                    : (on) {
                                        final next = {...chosen};
                                        if (a.isAll) {
                                          if (on == true) {
                                            next
                                              ..clear()
                                              ..add(a.id);
                                          } else {
                                            next.clear();
                                          }
                                        } else {
                                          if (allAlbum != null) {
                                            next.remove(allAlbum.id);
                                          }
                                          next.remove('all');
                                          on == true
                                              ? next.add(a.id)
                                              : next.remove(a.id);
                                        }
                                        settingsStore.setAlbumIds(next);
                                      },
                              ),
                              if (chosen.contains(a.id) && !a.isAll)
                                SwitchListTile(
                                  key: Key('album-anime-${a.id}'),
                                  contentPadding:
                                      const EdgeInsetsDirectional.only(
                                        start: 32,
                                        end: 16,
                                      ),
                                  title: Text(l10n.charactersAlbumToggle),
                                  value: illustrated.contains(a.id),
                                  onChanged: progress.isActive
                                      ? null
                                      : (on) {
                                          final next = {...illustrated};
                                          on
                                              ? next.add(a.id)
                                              : next.remove(a.id);
                                          settingsStore.setCharacterAlbumIds(
                                            next,
                                          );
                                        },
                                ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 16),
            ],
          ),
          Card(
            child: ScanMediaSelector(
              settings: settings,
              enabled: !progress.isActive,
            ),
          ),
          ActionSection(
            key: const Key('library-scan-section'),
            title: 'Scan preferences',
            icon: Icons.document_scanner_outlined,
            subtitle: settings.scanBodies ? 'Faces & bodies' : 'Faces',
            children: [
              // --- Section 3: Scan Options & Video Sampling ---
              Card(
                child: Column(
                  children: [
                    if (settings.scanVideos)
                      VideoScanModeSelector(
                        mode: settings.videoScanMode,
                        enabled: !progress.isActive,
                        onChanged: settingsStore.setVideoScanMode,
                      ),
                    if (settings.scanVideos &&
                        settings.videoScanMode == VideoScanMode.detailed)
                      SwitchListTile(
                        key: const Key('adaptive-video-sampling'),
                        value: settings.adaptiveVideoSampling,
                        title: Text(l10n.videoAdaptiveSampling),
                        subtitle: Text(l10n.videoAdaptiveSamplingHint),
                        onChanged: progress.isActive
                            ? null
                            : settingsStore.setAdaptiveVideoSampling,
                      ),
                    if (settings.scanVideos &&
                        settings.videoScanMode == VideoScanMode.detailed &&
                        !settings.adaptiveVideoSampling)
                      ListTile(
                        title: Text(l10n.videoFrameInterval),
                        trailing: DropdownButton<double>(
                          key: const Key('video-frame-interval'),
                          value:
                              [
                                0.5,
                                1.0,
                                2.0,
                                5.0,
                              ].contains(settings.frameInterval)
                              ? settings.frameInterval
                              : 1.0,
                          items: [
                            for (final seconds in [0.5, 1.0, 2.0, 5.0])
                              DropdownMenuItem(
                                value: seconds,
                                child: Text(l10n.videoEverySeconds('$seconds')),
                              ),
                          ],
                          onChanged: progress.isActive
                              ? null
                              : (v) {
                                  if (v != null) {
                                    settingsStore.setFrameInterval(v);
                                  }
                                },
                        ),
                      ),
                    SwitchListTile(
                      key: const Key('scan-bodies'),
                      value: settings.scanBodies,
                      title: Text(l10n.optionBodies),
                      subtitle: Text(l10n.optionBodiesHint),
                      onChanged: settingsStore.setScanBodies,
                    ),
                    ListTile(
                      key: const Key('settings-characters'),
                      leading: const Icon(Icons.auto_awesome_outlined),
                      title: Text(l10n.charactersScan),
                      subtitle: Text(
                        l10n.charactersAlbumsCount(
                          settings.characterAlbumIds.length,
                        ),
                      ),
                      onTap: () => context.push(Routes.characters),
                    ),
                    ListTile(
                      title: Text(l10n.optionImageSize),
                      subtitle: Text(l10n.optionImageSizeHint),
                      trailing: DropdownButton<int>(
                        key: const Key('settings-max-side'),
                        value: maxSideChoices.contains(settings.maxSide)
                            ? settings.maxSide
                            : defaultMaxSide,
                        underline: const SizedBox.shrink(),
                        items: [
                          for (final s in maxSideChoices)
                            DropdownMenuItem(value: s, child: Text('$s px')),
                        ],
                        onChanged: (v) {
                          if (v != null) settingsStore.setMaxSide(v);
                        },
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text(l10n.settingsQualityGate, style: text.titleMedium),
              Text(l10n.settingsQualityGateHint, style: text.bodySmall),
              Slider(
                key: const Key('quality-gate'),
                value: gate.clamp(minQualityGate, maxQualityGate),
                min: minQualityGate,
                max: maxQualityGate,
                divisions: 12,
                label: gate.toStringAsFixed(2),
                onChanged: (v) => setState(() => _gateDraft = v),
                onChangeEnd: (v) async {
                  await settingsStore.setQualityGate(v);
                  if (mounted) setState(() => _gateDraft = null);
                },
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  l10n.qualityGateValue(gate.toStringAsFixed(2)),
                  style: text.bodySmall,
                ),
              ),
            ],
          ),
          ActionSection(
            key: const Key('library-matching-section'),
            title: l10n.settingsGrouping,
            icon: Icons.person_search_outlined,
            subtitle: l10n.groupingAutomaticHint,
            children: [
              ListTile(
                key: const Key('settings-magic-organize'),
                contentPadding: EdgeInsets.zero,
                leading: sorting
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high),
                title: Text(l10n.magicOrganizeTitle),
                subtitle: Text(sorting ? l10n.sorting : l10n.magicOrganizeHint),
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
                  !repairRequested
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
              _GlintUpgradeCard(
                scanning: progress.isActive,
              ),
              _BodyFingerprintUpgradeCard(
                scanning: progress.isActive,
              ),
              const SizedBox(height: 16),
            ],
          ),
          ActionSection(
            key: const Key('library-organization-section'),
            title: 'File organization',
            icon: Icons.drive_file_move_outlined,
            subtitle: settings.autoOrganizeEnabled
                ? 'Automatic folder sync on'
                : 'Automatic folder sync off',
            children: [
              SwitchListTile(
                key: const Key('settings-auto-organize'),
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.sync_alt),
                value: settings.autoOrganizeEnabled,
                title: Text(l10n.autoSyncOrganizedFolders),
                subtitle: Text(l10n.autoSyncOrganizedFoldersHint),
                onChanged: settingsStore.setAutoOrganizeEnabled,
              ),
              ListTile(
                key: const Key('settings-shared-folder-policy'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_shared_outlined),
                title: Text(l10n.sharedFolderPolicyTitle),
                subtitle: Text(_sharedPolicyTitle(l10n, settings.sharedFolderPolicy)),
                onTap: () => _chooseSharedFolderPolicy(settings),
              ),
              SwitchListTile(
                key: const Key('settings-keep-original-names'),
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.badge_outlined),
                value: settings.keepOriginalFilenames,
                title: Text(l10n.keepOriginalFilenamesTitle),
                subtitle: Text(l10n.keepOriginalFilenamesHint),
                onChanged: settingsStore.setKeepOriginalFilenames,
              ),
              const MoveWithoutAskingTile(),
              ListTile(
                key: const Key('settings-prune-empty-folders'),
                contentPadding: EdgeInsets.zero,
                leading: _cleaningFolders
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.folder_off_outlined),
                title: Text(l10n.folderCleanupTitle),
                subtitle: Text(l10n.folderCleanupHint),
                onTap: _cleaningFolders ? null : _pruneEmptyFolders,
              ),
              SwitchListTile(
                key: const Key('settings-save-sidecar'),
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.description_outlined),
                value: settings.saveSidecarEnabled,
                title: Text(l10n.saveSidecarMetadata),
                subtitle: Text(l10n.saveSidecarMetadataHint),
                onChanged: settingsStore.setSaveSidecarEnabled,
              ),
            ],
          ),
          ActionSection(
            key: const Key('library-maintenance-section'),
            title: 'Maintenance & diagnostics',
            icon: Icons.build_outlined,
            subtitle: 'Review, repair detections and clean up the library',
            children: [
              // --- Section 5: Scan Actions & Tools ---
              ListTile(
                key: const Key('settings-sort-now'),
                contentPadding: EdgeInsets.zero,
                leading: sorting
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_fix_high),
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
      ),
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
    final pending = summary?.pending ?? (total - upgraded).clamp(0, total);
    final canStart =
        !progress.running && !scanning && serverReady && hasGlint && pending > 0;

    final statusLine = total == 0
        ? l10n.glintUpgradeNoFaces
        : pending == 0
        ? l10n.glintUpgradeAllDone(total)
        : l10n.glintUpgradeProgress(upgraded, total);

    final String? availabilityHint = serverStatus is! ServerReady
        ? l10n.glintUpgradeNeedsPc
        : !hasGlint
        ? l10n.glintUpgradeModelMissing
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
                    l10n.glintUpgradeTitle,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (hasGlint)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(l10n.glintUpgradeBadgeReady),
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
              LinearProgressIndicator(value: upgraded / total),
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
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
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
    final pending = summary?.pending ?? (total - upgraded).clamp(0, total);
    final canStart =
        !progress.running &&
        !scanning &&
        serverReady &&
        hasBodyModels &&
        pending > 0;

    final statusLine = total == 0
        ? l10n.bodyUpgradeNoPhotos
        : pending == 0
        ? l10n.bodyUpgradeAllDone(total)
        : l10n.bodyUpgradeProgress(upgraded, total);

    final String? availabilityHint = serverStatus is! ServerReady
        ? l10n.bodyUpgradeNeedsPc
        : !hasBodyModels
        ? l10n.bodyUpgradeModelMissing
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
                    l10n.bodyUpgradeTitle,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (hasBodyModels)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(l10n.bodyUpgradeBadgeReady),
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
              LinearProgressIndicator(value: upgraded / total),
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
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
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
            ],
          ],
        ),
      ),
    );
  }
}
