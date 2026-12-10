import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../domain/pose/pose_auto_clusterer.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../ui/selection/collection_actions.dart';
import '../../ui/selection/selection_collection.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import 'body_naming.dart';
import 'pose_visuals.dart';

const _clusterPageSize = 60;

/// Full paginated view of an auto-discovered pose sub-cluster with 1-tap Naming & Hide.
class PoseClusterScreen extends ConsumerStatefulWidget {
  const PoseClusterScreen({
    super.key,
    required this.cluster,
    this.clusterNumber = 1,
    this.personId,
  });

  final PoseAutoClusterSummary cluster;
  final int clusterNumber;
  final int? personId;

  @override
  ConsumerState<PoseClusterScreen> createState() => _PoseClusterScreenState();
}

class _PoseClusterScreenState extends ConsumerState<PoseClusterScreen> {
  final _scroll = ScrollController();
  final _removed = <int>{};
  List<int> _ids = const [];
  Map<int, BodyTile> _rows = const {};
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadFirst();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_loading &&
        !_loadingMore &&
        _ids.length < _total &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 800) {
      _loadMore();
    }
  }

  Future<void> _loadFirst() async {
    setState(() => _loading = true);
    final res = await ref.read(poseAutoClustererProvider).clusterBodies(
      widget.cluster.id,
      personId: widget.personId,
      limit: _clusterPageSize,
      offset: 0,
    );
    final tiles = await fetchBodyTiles(ref, res.ids);
    if (!mounted) return;
    setState(() {
      _ids = res.ids.where(tiles.containsKey).toList();
      _rows = tiles;
      _total = res.total;
      _loading = false;
    });
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    final res = await ref.read(poseAutoClustererProvider).clusterBodies(
      widget.cluster.id,
      personId: widget.personId,
      limit: _clusterPageSize,
      offset: _ids.length,
    );
    final tiles = await fetchBodyTiles(ref, res.ids);
    if (!mounted) return;
    setState(() {
      _rows = {..._rows, ...tiles};
      _ids = [
        ..._ids,
        for (final id in res.ids)
          if (tiles.containsKey(id) && !_ids.contains(id)) id,
      ];
      _total = res.total;
      _loadingMore = false;
    });
  }

  Future<void> _nameCluster() async {
    final l = AppLocalizations.of(context);
    final name = await nameAutoPoseCluster(
      context,
      ref,
      widget.cluster,
      removed: _removed,
    );
    if (name == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l.poseNamedPromoted(name))),
    );
    Navigator.of(context).pop(true);
  }

  Future<void> _hideCluster() async {
    final l = AppLocalizations.of(context);
    await ref.read(poseAutoClustererProvider).dismissCluster(widget.cluster.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l.poseGroupHidden)),
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final tagsText = widget.cluster.tags.isEmpty
        ? ''
        : [for (final t in widget.cluster.tags.take(4)) poseLabel(l, t)].join(' · ');

    return Scaffold(
      appBar: AppBar(
        title: Text(l.poseClusterUnnamedTitle(widget.clusterNumber)),
        actions: [
          IconButton(
            key: const Key('cluster-screen-hide'),
            tooltip: l.poseHideGroup,
            icon: const Icon(Icons.visibility_off_outlined),
            onPressed: _hideCluster,
          ),
          FilledButton.icon(
            key: const Key('cluster-screen-name'),
            onPressed: _nameCluster,
            icon: const Icon(Icons.label_outline, size: 18),
            label: Text(l.poseNameThisPose),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SelectionCollection<int>(
        name: 'cluster-bodies',
        partial: true,
        items: _ids,
        idOf: (id) => id,
        onCompleted: _loadFirst,
        actions: (_) => bodyCollectionActions(ref, personId: widget.personId),
        builder: (context, selection) => CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: 56,
                          height: 64,
                          child: PoseDiagram(feature: widget.cluster.centroidFeature),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (tagsText.isNotEmpty)
                                Text(
                                  tagsText,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              if (widget.cluster.aiHint != null &&
                                  widget.cluster.aiHint!.isNotEmpty)
                                Text(
                                  widget.cluster.aiHint!,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              Text(
                                l.poseShowingOf(_ids.length, _total),
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (_loading) const LinearProgressIndicator(),
                  ],
                ),
              ),
            ),
            if (!_loading && _ids.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: Icons.accessibility_new,
                  title: l.bodiesEmpty,
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.all(12),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 150,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 0.65,
                  ),
                  itemCount: _ids.length,
                  itemBuilder: (context, i) {
                    final id = _ids[i];
                    final excluded = _removed.contains(id);
                    return selection.tile(
                      id,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          InkWell(
                            key: Key('cluster-detail-body-$id'),
                            onTap: () {
                              final mediaId = _rows[id]?.mediaId;
                              if (mediaId != null) {
                                context.push('${Routes.media}/$mediaId');
                              }
                            },
                            child: Opacity(
                              opacity: excluded ? 0.35 : 1.0,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: CropImage(
                                  path: _rows[id]?.cropPath,
                                  fit: BoxFit.cover,
                                  expandable: false,
                                  placeholderIcon: Icons.accessibility_new,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 4,
                            right: 4,
                            child: IconButton.filledTonal(
                              key: Key('cluster-exclude-$id'),
                              iconSize: 18,
                              visualDensity: VisualDensity.compact,
                              icon: Icon(
                                excluded
                                    ? Icons.undo
                                    : Icons.remove_circle_outline,
                              ),
                              onPressed: () => setState(() {
                                if (excluded) {
                                  _removed.remove(id);
                                } else {
                                  _removed.add(id);
                                }
                              }),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            if (_loadingMore)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
