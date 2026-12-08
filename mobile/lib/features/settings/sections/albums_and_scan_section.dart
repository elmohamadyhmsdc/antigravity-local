import 'package:collection/collection.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/app_localizations.dart';
import '../../../library_providers.dart';

import '../../../core/router.dart';
import '../../../data/repositories/app_settings.dart';
import '../../../domain/scan/scan_state.dart';
import '../../../ui/actions/action_section.dart';
import '../../../ui/feedback/tonal_skeleton.dart';
import '../../scan/scan_media_selector.dart';
import '../../scan/scan_progress_card.dart';
import '../../scan/video_scan_mode_selector.dart';
import '../../shared/empty_state.dart';

class AlbumsAndScanSection extends ConsumerStatefulWidget {
  const AlbumsAndScanSection({super.key});

  @override
  ConsumerState<AlbumsAndScanSection> createState() =>
      _AlbumsAndScanSectionState();
}

class _AlbumsAndScanSectionState extends ConsumerState<AlbumsAndScanSection> {
  double? _gateDraft;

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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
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
              l10n.scanCountsLine(counts.done, counts.remaining, counts.failed),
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
              loading: () => const TonalSkeleton.list(count: 2),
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
                                        on ? next.add(a.id) : next.remove(a.id);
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
          title: l10n.scanPreferencesTitle,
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
      ],
    );
  }
}
