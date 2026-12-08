import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/repositories/media_queries.dart';
import '../../data/repositories/app_settings.dart';
import '../../library_providers.dart';
import '../../l10n/app_localizations.dart';
import '../shared/empty_state.dart';
import '../../ui/feedback/tonal_skeleton.dart';
import '../../ui/selection/selection_collection.dart';
import '../../ui/selection/collection_actions.dart';
import '../media/video_media_view.dart';

/// A paged grid of the user's photos. Rows come from the database a page at a time (a library can
/// hold 100k photos) and thumbnails from MediaStore; it refreshes itself while a scan adds photos.
class MediaGrid extends ConsumerStatefulWidget {
  const MediaGrid({
    super.key,
    required this.filter,
    required this.empty,
    this.columns = 3,
    this.onSelect,
    this.onLongPress,
    this.onContextMenu,
  });

  final MediaFilter filter;
  final Widget empty;
  final int columns;
  final ValueChanged<MediaListItem>? onSelect;
  final ValueChanged<MediaListItem>? onLongPress;
  final Future<void> Function(MediaListItem, VoidCallback)? onContextMenu;

  @override
  ConsumerState<MediaGrid> createState() => _MediaGridState();
}

class _MediaGridState extends ConsumerState<MediaGrid> {
  static const _pageSize = 90;

  int? _count;
  var _hasTotal = false;
  var _failed = false;
  var _selectionActive = false;
  var _refreshPending = false;
  var _loadGeneration = 0;
  final _pages = <int, Future<List<MediaListItem>>>{};
  final _rowsByPage = <int, List<MediaListItem>>{};
  StreamSubscription<void>? _changes;
  Timer? _debounce;

  MediaQueries get _queries => ref.read(mediaQueriesProvider);

  @override
  void initState() {
    super.initState();
    _reload();
    _changes = _queries.changes().listen((_) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 400), _reload);
    });
  }

  @override
  void didUpdateWidget(MediaGrid old) {
    super.didUpdateWidget(old);
    if (old.filter != widget.filter) {
      _selectionActive = false;
      _refreshPending = false;
      _count = null;
      _pages.clear();
      _rowsByPage.clear();
      _reload();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _changes?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    if (_selectionActive) {
      _refreshPending = true;
      return;
    }
    final generation = ++_loadGeneration;
    final filter = widget.filter;
    if (_failed && mounted) {
      setState(() {
        _failed = false;
      });
    }
    late final List<MediaListItem> first;
    try {
      first = await _queries.page(filter, offset: 0, limit: _pageSize);
      if (!mounted || generation != _loadGeneration) return;
      if (_selectionActive) {
        _refreshPending = true;
        return;
      }
      setState(() {
        _failed = false;
        _hasTotal = first.length < _pageSize;
        _count = _hasTotal ? first.length : math.max(_count ?? 0, _pageSize);
        _pages
          ..clear()
          ..[0] = SynchronousFuture(first);
        _rowsByPage[0] = first;
        if (_hasTotal) _rowsByPage.removeWhere((page, _) => page > 0);
      });
    } catch (_) {
      if (mounted && generation == _loadGeneration) {
        if (_count == null) setState(() => _failed = true);
      }
      return;
    }
    if (first.length < _pageSize) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || generation != _loadGeneration) return;
    try {
      final count = await _queries.count(filter);
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _count = count;
          _hasTotal = true;
          _rowsByPage.removeWhere((page, _) => page * _pageSize >= count);
        });
      }
    } catch (_) {
      // The page remains usable. A later database update retries the count.
    }
  }

  Future<List<MediaListItem>> _page(int page) => _pages.putIfAbsent(page, () {
    final generation = _loadGeneration;
    return _queries
        .page(widget.filter, offset: page * _pageSize, limit: _pageSize)
        .then((rows) {
          if (mounted && generation == _loadGeneration) {
            setState(() => _rowsByPage[page] = rows);
          }
          return rows;
        });
  });

  @override
  Widget build(BuildContext context) {
    final count = _count;
    if (_failed) return RetryState(onRetry: _reload);
    if (count == null) return TonalSkeleton.grid(columns: widget.columns);
    if (count == 0) return widget.empty;
    final loaded = {
      for (final rows in _rowsByPage.values)
        for (final row in rows) row.id: row,
    };
    return SelectionCollection<MediaListItem>(
      key: ValueKey(widget.filter),
      name: 'media',
      onSelectionChanged: (active) {
        _selectionActive = active;
        if (!active && _refreshPending) {
          _refreshPending = false;
          _reload();
        }
      },
      items: loaded.values.toList(),
      idOf: (m) => m.id,
      partial: !_hasTotal || loaded.length < count,
      actions: (_) => mediaCollectionActions<MediaListItem>(
        ref,
        (items) => selectedMedia(ref, items.map((m) => m.id)),
        personId: widget.filter.personId,
      ),
      builder: (context, selection) => GridView.builder(
        key: const Key('media-grid'),
        scrollCacheExtent: const ScrollCacheExtent.pixels(350),
        padding: const EdgeInsets.all(2),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: widget.columns,
          mainAxisSpacing: 2,
          crossAxisSpacing: 2,
        ),
        itemCount: count,
        itemBuilder: (context, index) => FutureBuilder<List<MediaListItem>>(
          future: _page(index ~/ _pageSize),
          builder: (context, snapshot) {
            if (snapshot.hasError &&
                !_rowsByPage.containsKey(index ~/ _pageSize)) {
              return IconButton(
                tooltip: AppLocalizations.of(context).retry,
                onPressed: () =>
                    setState(() => _pages.remove(index ~/ _pageSize)),
                icon: const Icon(Icons.refresh),
              );
            }
            final items = _rowsByPage[index ~/ _pageSize];
            final at = index % _pageSize;
            if (items == null || at >= items.length) {
              return ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
              );
            }
            final item = items[at];
            final tile = MediaTile(
              item: item,
              filter: widget.filter,
              onSelect: widget.onSelect,
              onLongPress: (item) {
                if (selection.active) {
                  selection.toggle(item);
                  return;
                }
                if (widget.onContextMenu != null) {
                  widget.onContextMenu!(item, () => selection.start(item));
                } else {
                  selection.menu(
                    item,
                    onMore: widget.onLongPress == null
                        ? null
                        : () => widget.onLongPress!(item),
                  );
                }
              },
            );
            return selection.tile(
              item,
              onLongPress: widget.onContextMenu == null
                  ? null
                  : () => widget.onContextMenu!(
                      item,
                      () => selection.start(item),
                    ),
              child: tile,
            );
          },
        ),
      ),
    );
  }
}

/// One photo in a grid: thumbnail, how many faces were found, whether it is scanned yet.
class MediaTile extends ConsumerWidget {
  const MediaTile({
    super.key,
    required this.item,
    this.filter,
    this.onSelect,
    this.onLongPress,
  });

  final MediaListItem item;
  final MediaFilter? filter;
  final ValueChanged<MediaListItem>? onSelect;
  final ValueChanged<MediaListItem>? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final thumbs = ref.watch(thumbnailServiceProvider);
    final cached = thumbs.getSync(item.assetId);

    Widget imageWidget(Uint8List bytes) => Image.memory(
      bytes,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      cacheWidth: 256,
      cacheHeight: 256,
    );

    return GestureDetector(
      key: Key('media-${item.id}'),
      onTap: () {
        if (onSelect case final select?) {
          select(item);
          return;
        }
        final f = filter;
        final params = <String, String>{};
        if (f != null) {
          if (f.personId != null) params['personId'] = '${f.personId}';
          if (f.groupId != null) params['groupId'] = '${f.groupId}';
          if (f.scan != ScanFilter.all) params['scan'] = f.scan.name;
          if (f.hasFaces != null) params['hasFaces'] = '${f.hasFaces}';
          if (f.kind != null) params['kind'] = f.kind!;
        }
        final uri = Uri(
          path: '${Routes.media}/${item.id}',
          queryParameters: params.isEmpty ? null : params,
        );
        context.push(uri.toString());
      },
      onLongPress: onLongPress == null ? null : () => onLongPress!(item),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (cached != null)
            imageWidget(cached)
          else
            FutureBuilder<Uint8List?>(
              initialData: cached,
              future: thumbs.get(
                item.assetId,
                width: item.width,
                height: item.height,
              ),
              builder: (context, snapshot) {
                final bytes = snapshot.data;
                if (bytes == null) {
                  return ColoredBox(
                    color: scheme.surfaceContainerLow,
                    child: snapshot.connectionState == ConnectionState.done
                        ? Icon(
                            Icons.broken_image_outlined,
                            color: scheme.outline,
                          )
                        : null,
                  );
                }
                return imageWidget(bytes);
              },
            ),
          if (item.kind == 'video')
            Positioned(
              right: 4,
              bottom: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.play_arrow,
                        size: 14,
                        color: Colors.white,
                      ),
                      Text(
                        videoTime(item.durationMs ?? 0),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (item.kind == 'video' && item.videoScanMode == VideoScanMode.quick)
            Positioned(
              left: 4,
              top: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 3,
                  ),
                  child: Text(
                    AppLocalizations.of(context).videoScanQuick,
                    style: const TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
            ),
          if (filter?.scan != null &&
              filter!.scan != ScanFilter.all &&
              item.scanStatus == 'failed')
            const Positioned(
              right: 4,
              top: 4,
              child: Icon(Icons.error, size: 18, color: Colors.redAccent),
            )
          else if (filter?.scan != null &&
              filter!.scan != ScanFilter.all &&
              item.scanStatus != 'done')
            const Positioned(
              right: 4,
              top: 4,
              child: Icon(
                Icons.hourglass_empty,
                size: 16,
                color: Colors.white70,
              ),
            ),
        ],
      ),
    );
  }
}
