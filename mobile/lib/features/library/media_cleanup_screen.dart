import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/media/media_library.dart';
import '../../data/platform/media_delete_channel.dart';
import '../../library_providers.dart';
import '../../ui/feedback/tonal_skeleton.dart';
import '../../ui/selection/delete_media_dialog.dart';
import '../media/video_media_view.dart' show videoTime;
import '../shared/empty_state.dart';

enum CleanupMediaFilter { all, photos, videos }

enum CleanupMediaSort { newest, oldest, largest }

/// Dedicated device storage cleanup screen: browse photos & videos with
/// exact MediaStore file sizes, sort largest-first, and Trash or permanently delete.
class MediaCleanupScreen extends ConsumerStatefulWidget {
  const MediaCleanupScreen({super.key});

  @override
  ConsumerState<MediaCleanupScreen> createState() => _MediaCleanupScreenState();
}

class _MediaCleanupScreenState extends ConsumerState<MediaCleanupScreen> {
  static const _pageSize = 120;

  final _scrollController = ScrollController();
  StreamIterator<List<AssetInfo>>? _pages;
  Future<void>? _pendingBatch;

  List<AlbumInfo> _albums = const [];
  AlbumInfo? _selectedAlbum;
  CleanupMediaFilter _filter = CleanupMediaFilter.all;
  CleanupMediaSort _sort = CleanupMediaSort.newest;

  final List<AssetInfo> _assets = [];
  final Set<String> _seenIds = {};
  final Map<String, int> _sizes = {};
  final Set<String> _selectedIds = {};

  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _hasAccess = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_open());
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    unawaited(_pages?.cancel());
    super.dispose();
  }

  void _onScroll() {
    if (!_loading &&
        !_loadingMore &&
        _hasMore &&
        _error == null &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter < 1200) {
      unawaited(_loadNextBatch());
    }
  }

  Future<void> _open({AlbumInfo? album}) async {
    await _pages?.cancel();
    _pages = null;
    _pendingBatch = null;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _hasMore = true;
      _hasAccess = true;
      _error = null;
      _selectedAlbum = album;
      _assets.clear();
      _seenIds.clear();
      _sizes.clear();
      _selectedIds.clear();
    });

    try {
      final library = ref.read(mediaLibraryProvider);
      final access = await library.requestAccess();
      if (!mounted) return;
      if (!access) {
        setState(() {
          _hasAccess = false;
          _loading = false;
          _hasMore = false;
        });
        return;
      }

      final albums = await library.albums();
      if (!mounted) return;
      final target =
          album ??
          albums.where((a) => a.isAll).firstOrNull ??
          albums.firstOrNull;
      setState(() {
        _albums = albums;
        _selectedAlbum = target;
      });
      if (target == null) {
        setState(() {
          _loading = false;
          _hasMore = false;
        });
        return;
      }
      _pages = StreamIterator(library.photos({target.id}, pageSize: _pageSize));
      await _loadNextBatch();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadNextBatch() {
    if (_pendingBatch != null) return _pendingBatch!;
    if (!_hasMore || _pages == null) return Future.value();
    final future = _readNextBatch();
    _pendingBatch = future;
    return future.whenComplete(() {
      if (identical(_pendingBatch, future)) _pendingBatch = null;
    });
  }

  Future<void> _readNextBatch() async {
    if (mounted && _assets.isNotEmpty) {
      setState(() => _loadingMore = true);
    }
    try {
      final pages = _pages;
      if (pages == null) return;
      final hasNext = await pages.moveNext();
      final batch = hasNext ? pages.current : const <AssetInfo>[];
      final fresh = <AssetInfo>[
        for (final asset in batch)
          if (_seenIds.add(asset.id)) asset,
      ];
      final queriedSizes = fresh.isEmpty
          ? const <String, int>{}
          : await ref.read(mediaDeleteServiceProvider).querySizes([
              for (final asset in fresh)
                MediaDeleteTarget(assetId: asset.id, kind: asset.kind),
            ]);
      if (!mounted) return;
      setState(() {
        _assets.addAll(fresh);
        _sizes.addAll(queriedSizes);
        _hasMore = hasNext;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error;
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  List<AssetInfo> _visibleAssets() {
    final filtered = [
      for (final asset in _assets)
        if (_filter == CleanupMediaFilter.all ||
            (_filter == CleanupMediaFilter.photos && asset.kind == 'photo') ||
            (_filter == CleanupMediaFilter.videos && asset.kind == 'video'))
          asset,
    ];
    int dateOf(AssetInfo a) => a.takenAt > 0 ? a.takenAt : a.modifiedAt;
    filtered.sort((a, b) {
      switch (_sort) {
        case CleanupMediaSort.newest:
          final byDate = dateOf(b).compareTo(dateOf(a));
          return byDate != 0 ? byDate : a.id.compareTo(b.id);
        case CleanupMediaSort.oldest:
          final byDate = dateOf(a).compareTo(dateOf(b));
          return byDate != 0 ? byDate : a.id.compareTo(b.id);
        case CleanupMediaSort.largest:
          final bySize = (_sizes[b.id] ?? -1).compareTo(_sizes[a.id] ?? -1);
          if (bySize != 0) return bySize;
          final byDate = dateOf(b).compareTo(dateOf(a));
          return byDate != 0 ? byDate : a.id.compareTo(b.id);
      }
    });
    return filtered;
  }

  void _toggleSelection(String assetId) {
    setState(() {
      if (!_selectedIds.remove(assetId)) {
        _selectedIds.add(assetId);
      }
    });
  }

  void _selectAllVisible(List<AssetInfo> visible) {
    setState(() {
      for (final asset in visible) {
        _selectedIds.add(asset.id);
      }
    });
  }

  void _clearSelection() {
    setState(_selectedIds.clear);
  }

  int _selectedTotalBytes(List<AssetInfo> selected) =>
      selected.fold<int>(0, (sum, asset) => sum + (_sizes[asset.id] ?? 0));

  Future<void> _deleteSelected(
    List<AssetInfo> visible, {
    required bool initialPermanent,
  }) async {
    final chosen = [
      for (final asset in _assets)
        if (_selectedIds.contains(asset.id)) asset,
    ];
    if (chosen.isEmpty) return;

    final targets = [
      for (final asset in chosen)
        MediaDeleteTarget(assetId: asset.id, kind: asset.kind),
    ];
    final result = await confirmAndDeleteMedia(
      context,
      ref,
      targets,
      totalBytes: _selectedTotalBytes(chosen),
      initialPermanent: initialPermanent,
    );
    if (!mounted || result.cancelled || !result.hasDeleted) return;

    final removed = result.deletedAssetIds.toSet();
    setState(() {
      _assets.removeWhere((asset) => removed.contains(asset.id));
      _seenIds.removeAll(removed);
      _selectedIds.removeAll(removed);
      for (final id in removed) {
        _sizes.remove(id);
      }
    });
  }

  Future<void> _pickAlbum() async {
    if (_albums.isEmpty) return;
    final picked = await showModalBottomSheet<AlbumInfo>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: _albums.length,
          itemBuilder: (context, index) {
            final album = _albums[index];
            final selected = album.id == _selectedAlbum?.id;
            return ListTile(
              key: Key('cleanup-album-${album.id}'),
              leading: Icon(
                album.isAll ? Icons.photo_library_outlined : Icons.folder_outlined,
              ),
              title: Text(album.isAll ? 'All albums' : album.name),
              subtitle: Text('${album.count} items'),
              trailing: selected ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(sheetContext, album),
            );
          },
        ),
      ),
    );
    if (picked != null && picked.id != _selectedAlbum?.id && mounted) {
      await _open(album: picked);
    }
  }

  Future<void> _showQuickPreview(AssetInfo asset) async {
    final size = _sizes[asset.id];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppBar(
              automaticallyImplyLeading: false,
              title: Text(
                size != null
                    ? '${asset.kind == 'video' ? 'Video' : 'Photo'} · ${formatMediaBytes(size)}'
                    : (asset.kind == 'video' ? 'Video preview' : 'Photo preview'),
              ),
              actions: [
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(dialogContext),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.65,
              ),
              child: FutureBuilder<Uint8List?>(
                future: _loadPreviewBytes(asset),
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const SizedBox(
                      height: 240,
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final bytes = snapshot.data;
                  if (bytes == null) {
                    return const SizedBox(
                      height: 220,
                      child: Center(
                        child: Icon(Icons.broken_image_outlined, size: 48),
                      ),
                    );
                  }
                  return InteractiveViewer(
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<Uint8List?> _loadPreviewBytes(AssetInfo asset) async {
    final library = ref.read(mediaLibraryProvider);
    final preview = asset.kind == 'photo'
        ? await library.viewerImage(asset.id, maxSide: 1400)
        : null;
    if (preview != null && preview.isNotEmpty) return preview;
    return library.thumbnail(
      asset.id,
      width: asset.width,
      height: asset.height,
      size: 512,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final visible = _visibleAssets();
    final selectedAssets = [
      for (final asset in _assets)
        if (_selectedIds.contains(asset.id)) asset,
    ];
    final selectedBytes = _selectedTotalBytes(selectedAssets);
    final visibleBytes = visible.fold<int>(
      0,
      (sum, asset) => sum + (_sizes[asset.id] ?? 0),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Clean up media'),
        actions: [
          if (visible.isNotEmpty)
            TextButton(
              key: const Key('cleanup-select-all'),
              onPressed: () => _selectAllVisible(visible),
              child: const Text('Select all'),
            ),
          if (_selectedIds.isNotEmpty)
            TextButton(
              key: const Key('cleanup-clear-selection'),
              onPressed: _clearSelection,
              child: const Text('Clear'),
            ),
        ],
      ),
      body: Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                for (final (value, label, keyName) in const [
                  (CleanupMediaFilter.all, 'All', 'cleanup-filter-all'),
                  (CleanupMediaFilter.photos, 'Photos', 'cleanup-filter-photos'),
                  (CleanupMediaFilter.videos, 'Videos', 'cleanup-filter-videos'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      key: Key(keyName),
                      label: Text(label),
                      selected: _filter == value,
                      onSelected: (_) => setState(() => _filter = value),
                    ),
                  ),
                ActionChip(
                  key: const Key('cleanup-filter-album'),
                  avatar: const Icon(Icons.folder_outlined, size: 18),
                  label: Text(
                    _selectedAlbum == null || _selectedAlbum!.isAll
                        ? 'All albums'
                        : _selectedAlbum!.name,
                  ),
                  onPressed: _albums.isEmpty ? null : _pickAlbum,
                ),
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
            child: Row(
              children: [
                for (final (value, label, keyName) in const [
                  (CleanupMediaSort.newest, 'Newest first', 'cleanup-sort-newest'),
                  (CleanupMediaSort.oldest, 'Oldest first', 'cleanup-sort-oldest'),
                  (CleanupMediaSort.largest, 'Largest first', 'cleanup-sort-largest'),
                ])
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      key: Key(keyName),
                      label: Text(label),
                      selected: _sort == value,
                      onSelected: (_) => setState(() => _sort = value),
                    ),
                  ),
              ],
            ),
          ),
          if (visible.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      visibleBytes > 0
                          ? '${visible.length} items · ${formatMediaBytes(visibleBytes)}'
                          : '${visible.length} items',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (_hasMore)
                    TextButton(
                      key: const Key('cleanup-load-more'),
                      onPressed: _loadingMore ? null : _loadNextBatch,
                      child: Text(_loadingMore ? 'Loading…' : 'Load more'),
                    ),
                ],
              ),
            ),
          Expanded(child: _buildBody(visible)),
        ],
      ),
      bottomNavigationBar: _selectedIds.isEmpty
          ? null
          : Material(
              elevation: 6,
              color: scheme.surfaceContainer,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${selectedAssets.length} selected · Free ${formatMediaBytes(selectedBytes)}',
                        key: const Key('cleanup-selection-summary'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          OutlinedButton(
                            key: const Key('cleanup-permanent-button'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: scheme.error,
                              side: BorderSide(color: scheme.error),
                            ),
                            onPressed: () => _deleteSelected(
                              visible,
                              initialPermanent: true,
                            ),
                            child: const Text('Permanent'),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('cleanup-trash-button'),
                              onPressed: () => _deleteSelected(
                                visible,
                                initialPermanent: false,
                              ),
                              icon: const Icon(Icons.delete_outline),
                              label: const Text('Move to Trash'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildBody(List<AssetInfo> visible) {
    if (!_hasAccess) {
      return EmptyState(
        icon: Icons.photo_library_outlined,
        title: 'Photo access needed',
        body: 'Allow access to inspect and clean up photos and videos.',
        actionLabel: 'Allow photos',
        onAction: () => _open(album: _selectedAlbum),
      );
    }
    if (_error != null && _assets.isEmpty) {
      return RetryState(onRetry: () => _open(album: _selectedAlbum));
    }
    if (_loading && _assets.isEmpty) {
      return const TonalSkeleton.grid(columns: 3);
    }
    if (visible.isEmpty) {
      return EmptyState(
        icon: Icons.cleaning_services_outlined,
        title: _assets.isEmpty
            ? 'No photos or videos available'
            : 'No media matches this filter',
        actionLabel: _filter != CleanupMediaFilter.all ? 'Show all' : null,
        onAction: _filter != CleanupMediaFilter.all
            ? () => setState(() => _filter = CleanupMediaFilter.all)
            : null,
      );
    }

    return GridView.builder(
      key: const Key('cleanup-grid'),
      controller: _scrollController,
      padding: const EdgeInsets.all(3),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 3,
        crossAxisSpacing: 3,
      ),
      itemCount: visible.length,
      itemBuilder: (context, index) {
        final asset = visible[index];
        final selected = _selectedIds.contains(asset.id);
        final sizeBytes = _sizes[asset.id];
        return _CleanupTile(
          key: Key('cleanup-item-${asset.id}'),
          asset: asset,
          sizeBytes: sizeBytes,
          selected: selected,
          onTap: () => _toggleSelection(asset.id),
          onPreview: () => _showQuickPreview(asset),
        );
      },
    );
  }
}

class _CleanupTile extends ConsumerWidget {
  const _CleanupTile({
    super.key,
    required this.asset,
    required this.sizeBytes,
    required this.selected,
    required this.onTap,
    required this.onPreview,
  });

  final AssetInfo asset;
  final int? sizeBytes;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final thumbs = ref.watch(thumbnailServiceProvider);
    final cached = thumbs.getSync(asset.id, size: 256);

    return GestureDetector(
      onTap: onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cached != null)
            Image.memory(
              cached,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              cacheWidth: 256,
              cacheHeight: 256,
            )
          else
            FutureBuilder<Uint8List?>(
              future: thumbs.get(
                asset.id,
                width: asset.width,
                height: asset.height,
                size: 256,
              ),
              builder: (context, snapshot) {
                final data = snapshot.data;
                if (data == null) {
                  return ColoredBox(
                    color: scheme.surfaceContainerHighest,
                    child: Icon(
                      asset.kind == 'video'
                          ? Icons.videocam_outlined
                          : Icons.photo_outlined,
                      color: scheme.onSurfaceVariant,
                    ),
                  );
                }
                return Image.memory(
                  data,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  cacheWidth: 256,
                  cacheHeight: 256,
                );
              },
            ),
          if (selected)
            DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.24),
                border: Border.all(color: scheme.primary, width: 3),
              ),
            ),
          Positioned(
            left: 4,
            top: 4,
            child: Material(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                key: Key('cleanup-preview-${asset.id}'),
                borderRadius: BorderRadius.circular(14),
                onTap: onPreview,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(
                    Icons.open_in_full,
                    size: 14,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 4,
            top: 4,
            child: Icon(
              selected ? Icons.check_circle : Icons.radio_button_unchecked,
              size: 22,
              color: selected ? scheme.primary : Colors.white70,
            ),
          ),
          if (asset.kind == 'video')
            Positioned(
              left: 4,
              bottom: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.play_arrow,
                        color: Colors.white,
                        size: 12,
                      ),
                      Text(
                        videoTime(asset.durationMs ?? 0),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (sizeBytes != null)
            Positioned(
              right: 4,
              bottom: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  child: Text(
                    formatMediaBytes(math.max(0, sizeBytes!)),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
