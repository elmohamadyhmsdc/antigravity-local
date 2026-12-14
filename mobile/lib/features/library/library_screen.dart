import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';

import '../../data/repositories/media_queries.dart';
import '../../data/repositories/people_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../ui/collection/segmented_bar.dart';
import '../../ui/scaffolds/tab_root_scaffold.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/person_picker.dart';
import 'media_grid.dart';
import 'native_gallery.dart';
import 'scan_invite_strip.dart';

/// L1 Gallery screen: Photo and Album browsing using TabRootScaffold,
/// SegmentedBar, FilterSheet/FilterBar, and ScanInviteStrip.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  var _filter = const MediaFilter();
  var _tab = 0;

  Future<void> _openFilters() async {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: scheme.surfaceContainerLow,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, updateSheet) {
          void update(MediaFilter value) {
            setState(() => _filter = value);
            updateSheet(() {});
          }

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(Icons.tune, color: scheme.primary, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        'Filter Media',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Media Kind
                  Text(
                    'Media Type',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final (kind, label) in [
                        ('all', l.filterAll),
                        ('photo', l.statPhotos),
                        ('video', l.statVideos),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: (_filter.kind ?? 'all') == kind,
                          onSelected: (_) => update(
                            kind == 'all'
                                ? _filter.copyWith(clearKind: true)
                                : _filter.copyWith(kind: kind),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Scan Status
                  Text(
                    'Scan Status',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (scan, label) in [
                        (ScanFilter.all, l.filterAll),
                        (ScanFilter.scanned, l.filterScanned),
                        (ScanFilter.unscanned, l.filterNotScanned),
                        (ScanFilter.failed, l.filterFailed),
                      ])
                        ChoiceChip(
                          key: Key('filter-${scan.name}'),
                          label: Text(label),
                          selected: _filter.scan == scan,
                          onSelected: (_) =>
                              update(_filter.copyWith(scan: scan)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Content & People
                  Text(
                    'Content & People',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterChip(
                        key: const Key('filter-has-faces'),
                        avatar: const Icon(Icons.face_outlined, size: 16),
                        label: Text(l.filterHasFaces),
                        selected: _filter.hasFaces == true,
                        onSelected: (on) => update(
                          on
                              ? _filter.copyWith(hasFaces: true)
                              : _filter.copyWith(clearHasFaces: true),
                        ),
                      ),
                      if (_filter.personId == null)
                        ActionChip(
                          key: const Key('filter-pick-person'),
                          avatar: const Icon(Icons.person_search, size: 16),
                          label: Text(l.filterPerson),
                          onPressed: () async {
                            final choice = await pickPerson(
                              sheetContext,
                              allowNew: false,
                              title: l.filterPerson,
                            );
                            if (choice?.personId != null && mounted) {
                              update(
                                _filter.copyWith(personId: choice!.personId),
                              );
                            }
                          },
                        )
                      else
                        InputChip(
                          key: const Key('filter-person'),
                          avatar: const Icon(Icons.person, size: 16),
                          label: Text(
                            personNameOf(l, _filter.personId!, {
                              for (final p
                                  in ref.read(peopleProvider).value ??
                                      const <PersonSummary>[])
                                p.id: p,
                            }),
                          ),
                          onDeleted: () =>
                              update(_filter.copyWith(clearPerson: true)),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Actions
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => update(const MediaFilter()),
                          child: Text(l.clearFilters),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(sheetContext),
                          child: const Text('Show media'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final density = ref.watch(galleryDensityProvider);

    final activeFilters = <(String, MediaFilter)>[
      if (_filter.kind != null)
        (
          _filter.kind == 'photo' ? l10n.statPhotos : l10n.statVideos,
          _filter.copyWith(clearKind: true),
        ),
      if (_filter.scan != ScanFilter.all)
        (
          switch (_filter.scan) {
            ScanFilter.scanned => l10n.filterScanned,
            ScanFilter.unscanned => l10n.filterNotScanned,
            ScanFilter.failed => l10n.filterFailed,
            ScanFilter.all => l10n.filterAll,
          },
          _filter.copyWith(scan: ScanFilter.all),
        ),
      if (_filter.hasFaces == true)
        (l10n.filterHasFaces, _filter.copyWith(clearHasFaces: true)),
      if (_filter.personId case final id?)
        (
          personNameOf(l10n, id, {
            for (final person
                in ref.watch(peopleProvider).value ?? const <PersonSummary>[])
              person.id: person,
          }),
          _filter.copyWith(clearPerson: true),
        ),
    ];

    return TabRootScaffold(
      title: Text(l10n.tabPhotos),
      primaryAction: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const Key('library-cleanup-action'),
            tooltip: 'Clean up media',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () => context.push(Routes.mediaCleanup),
          ),
          IconButton(
            key: const Key('library-filters-toggle'),
            tooltip: l10n.peopleFilters,
            icon: Badge(
              isLabelVisible: activeFilters.isNotEmpty,
              label: Text('${activeFilters.length}'),
              child: const Icon(Icons.tune),
            ),
            onPressed: () {
              if (_tab != 0) setState(() => _tab = 0);
              _openFilters();
            },
          ),
        ],
      ),
      body: Column(
        children: [
          SegmentedBar<int>(
            key: const Key('library-tabs'),
            segments: [
              SegmentItem(
                value: 0,
                label: l10n.tabPhotos,
                icon: Icons.photo_outlined,
              ),
              SegmentItem(
                value: 1,
                label: l10n.libraryAlbums,
                icon: Icons.folder_outlined,
              ),
            ],
            selected: _tab,
            onSelected: (i) => setState(() => _tab = i),
          ),
          Visibility(
            visible: _tab == 0,
            maintainState: true,
            child: const ScanInviteStrip(),
          ),
          if (_tab == 0 && activeFilters.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  for (final (label, without) in activeFilters)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: InputChip(
                        label: Text(label),
                        onDeleted: () => setState(() => _filter = without),
                      ),
                    ),
                  TextButton(
                    key: const Key('library-clear-filters'),
                    onPressed: () =>
                        setState(() => _filter = const MediaFilter()),
                    child: Text(l10n.clearFilters),
                  ),
                ],
              ),
            ),
          Expanded(
            child: IndexedStack(
              index: _tab,
              sizing: StackFit.expand,
              children: [
                IndexedStack(
                  index: _filter.isDefault ? 0 : 1,
                  sizing: StackFit.expand,
                  children: [
                    const NativeGallery(),
                    if (!_filter.isDefault)
                      MediaGrid(
                        columns: density,
                        filter: _filter,
                        empty: EmptyState(
                          icon: Icons.filter_alt_off_outlined,
                          title: l10n.noPhotosMatch,
                          actionLabel: l10n.clearFilters,
                          onAction: () =>
                              setState(() => _filter = const MediaFilter()),
                        ),
                      ),
                  ],
                ),
                const GalleryFolders(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
