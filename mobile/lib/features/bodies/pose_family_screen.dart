import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../domain/pose/pose_auto_clusterer.dart';
import '../../domain/pose/pose_rules.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../ui/selection/collection_actions.dart';
import '../../ui/selection/selection_collection.dart';
import '../marks/mark_tattoo.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import 'body_inspection_sheet.dart';
import 'body_naming.dart';
import 'equipment_screens.dart';
import 'group_pose_screens.dart';
import 'pose_cluster_screen.dart';
import 'pose_filter_bar.dart';
import 'pose_visuals.dart';

const _familyPageSize = 60;

/// Drill-down screen for a position family (`standing`, `sitting`, `lying`, `low_bending`, `other`)
/// or the global Unnamed Auto-Poses view (`unnamedOnly: true`).
class PoseFamilyScreen extends ConsumerStatefulWidget {
  const PoseFamilyScreen({
    super.key,
    this.bucket,
    this.unnamedOnly = false,
    this.personId,
    this.initialTags = const {},
    this.initialSearchQuery = '',
  });

  final String? bucket;
  final bool unnamedOnly;
  final int? personId;
  final Set<String> initialTags;
  final String initialSearchQuery;

  @override
  ConsumerState<PoseFamilyScreen> createState() => _PoseFamilyScreenState();
}

class _PoseFamilyScreenState extends ConsumerState<PoseFamilyScreen> {
  final _scroll = ScrollController();
  late Set<String> _tags = {...widget.initialTags};
  late String _searchQuery = widget.initialSearchQuery;
  List<PoseAutoClusterSummary> _clusters = const [];
  Map<int, BodyTile> _clusterSamples = const {};
  Map<String, int> _tagCounts = const {};
  List<int> _ids = const [];
  Map<int, BodyTile> _rows = const {};
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _rebuilding = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadAll();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!widget.unnamedOnly &&
        !_loading &&
        !_loadingMore &&
        _ids.length < _total &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 800) {
      _loadNextPage();
    }
  }

  Future<void> _loadAll() async {
    final gen = ++_generation;
    setState(() => _loading = true);
    final poses = ref.read(poseIndexProvider);
    final clusterer = ref.read(poseAutoClustererProvider);

    final clusters = await clusterer.listClusters(
      bucket: widget.bucket,
      personId: widget.personId,
      limit: 500,
    );
    final sampleIds = <int>{
      for (final c in clusters) ...c.sampleBodyIds.take(4),
    }.toList();
    final sampleTiles = await fetchBodyTiles(ref, sampleIds);

    Map<String, int> counts = const {};
    List<int> ids = const [];
    Map<int, BodyTile> rows = const {};
    var total = 0;

    if (!widget.unnamedOnly) {
      counts = await poses.tagCounts(
        activeTags: _tags,
        family: widget.bucket,
        personId: widget.personId,
      );
      final page = await poses.queryBodies(
        tags: _tags,
        family: widget.bucket,
        textQuery: _searchQuery,
        personId: widget.personId,
        limit: _familyPageSize,
        offset: 0,
      );
      ids = page.ids;
      total = page.total;
      rows = await fetchBodyTiles(ref, ids);
    }

    if (!mounted || gen != _generation) return;
    setState(() {
      _clusters = clusters;
      _clusterSamples = sampleTiles;
      _tagCounts = counts;
      _ids = ids.where(rows.containsKey).toList();
      _rows = rows;
      _total = total;
      _loading = false;
    });
  }

  Future<void> _loadNextPage() async {
    final gen = _generation;
    setState(() => _loadingMore = true);
    final page = await ref.read(poseIndexProvider).queryBodies(
      tags: _tags,
      family: widget.bucket,
      textQuery: _searchQuery,
      personId: widget.personId,
      limit: _familyPageSize,
      offset: _ids.length,
    );
    final tiles = await fetchBodyTiles(ref, page.ids);
    if (!mounted || gen != _generation) return;
    setState(() {
      _rows = {..._rows, ...tiles};
      _ids = [
        ..._ids,
        for (final id in page.ids)
          if (tiles.containsKey(id) && !_ids.contains(id)) id,
      ];
      _total = page.total;
      _loadingMore = false;
    });
  }

  Future<void> _refreshClusters() async {
    setState(() => _rebuilding = true);
    await ref.read(poseAutoClustererProvider).rebuild(bucket: widget.bucket);
    if (!mounted) return;
    setState(() => _rebuilding = false);
    await _loadAll();
  }

  Future<void> _nameCluster(PoseAutoClusterSummary c) async {
    final l = AppLocalizations.of(context);
    final name = await nameAutoPoseCluster(context, ref, c);
    if (name == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l.poseNamedPromoted(name))),
    );
    await _loadAll();
  }

  Future<void> _dismissCluster(PoseAutoClusterSummary c) async {
    final l = AppLocalizations.of(context);
    await ref.read(poseAutoClustererProvider).dismissCluster(c.id);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l.poseGroupHidden)),
    );
    await _loadAll();
  }

  Future<void> _mergeCluster(PoseAutoClusterSummary source) async {
    final l = AppLocalizations.of(context);
    final targets = [
      for (final c in _clusters)
        if (c.id != source.id && c.scaleSource == source.scaleSource) c,
    ];
    if (targets.isEmpty) return;
    final chosen = await showDialog<PoseAutoClusterSummary>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.poseMergeGroup),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: targets.length,
            itemBuilder: (context, i) {
              final t = targets[i];
              final idx = _clusters.indexOf(t) + 1;
              return ListTile(
                title: Text(l.poseClusterUnnamedTitle(idx)),
                subtitle: Text(l.categoryBodyCount(t.bodyCount)),
                onTap: () => Navigator.pop(context, t),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
        ],
      ),
    );
    if (chosen == null || !mounted) return;
    await ref
        .read(poseAutoClustererProvider)
        .mergeClusters(source.id, chosen.id);
    await _loadAll();
  }

  void _toggleTag(String tag) {
    setState(() {
      if (_tags.contains(tag)) {
        _tags = {..._tags}..remove(tag);
      } else {
        _tags = {..._tags, tag};
      }
    });
    _loadAll();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final fam = PoseFamily.byId(widget.bucket);
    final title = widget.unnamedOnly
        ? l.poseUnnamedTitle
        : widget.bucket != null
            ? poseFamilyLabel(l, widget.bucket!)
            : l.bodiesTabPoses;
    final subTags = fam == null ? const <String>[] : PoseTag.subTagsForFamily(fam);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.unnamedOnly
              ? '$title · ${_clusters.length}'
              : _loading
                  ? title
                  : '$title · $_total',
        ),
        actions: [
          IconButton(
            key: const Key('refresh-auto-groups'),
            tooltip: l.poseRefreshGroups,
            icon: _rebuilding
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.auto_awesome),
            onPressed: _rebuilding ? null : _refreshClusters,
          ),
        ],
      ),
      body: SelectionCollection<int>(
        name: 'family-bodies',
        partial: true,
        items: _ids,
        idOf: (id) => id,
        onCompleted: _loadAll,
        actions: (_) => bodyCollectionActions(ref, personId: widget.personId),
        builder: (context, selection) => RefreshIndicator(
          onRefresh: _loadAll,
          child: CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (_loading)
                const SliverToBoxAdapter(child: LinearProgressIndicator()),
              if (subTags.isNotEmpty && !widget.unnamedOnly)
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                        child: Text(
                          l.poseSubPositionsTitle,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            for (var i = 0; i < subTags.length; i++) ...[
                              if (i > 0) const SizedBox(width: 8),
                              Builder(
                                builder: (context) {
                                  final tag = subTags[i];
                                  final count = _tagCounts[tag] ?? 0;
                                  final selected = _tags.contains(tag);
                                  return SizedBox(
                                    width: 112,
                                    child: Material(
                                      color: selected
                                          ? theme.colorScheme.primaryContainer
                                          : theme.colorScheme.surfaceContainerLow,
                                      borderRadius: BorderRadius.circular(14),
                                      child: InkWell(
                                        key: Key('family-subtag-$tag'),
                                        borderRadius: BorderRadius.circular(14),
                                        onTap: count == 0 && !selected
                                            ? null
                                            : () => _toggleTag(tag),
                                        child: Padding(
                                          padding: const EdgeInsets.all(8),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              SizedBox(
                                                height: 44,
                                                width: 64,
                                                child: PoseDiagram(tag: tag),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                poseLabel(l, tag),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.labelSmall,
                                              ),
                                              Text(
                                                '$count',
                                                style: theme.textTheme.bodySmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              if (_clusters.isNotEmpty)
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                        child: Text(
                          l.poseAutoGroupsTitle,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      if (widget.unnamedOnly)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Column(
                            children: [
                              for (var i = 0; i < _clusters.length; i++)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _clusterCard(
                                    context,
                                    l,
                                    theme,
                                    _clusters[i],
                                    i + 1,
                                    wide: true,
                                  ),
                                ),
                            ],
                          ),
                        )
                      else
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (var i = 0; i < _clusters.length; i++)
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(end: 10),
                                    child: _clusterCard(
                                      context,
                                      l,
                                      theme,
                                      _clusters[i],
                                      i + 1,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              else if (widget.unnamedOnly && !_loading)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: Icons.auto_awesome_outlined,
                    title: l.poseNoClusters,
                    actionLabel: l.poseRefreshGroups,
                    onAction: _refreshClusters,
                  ),
                ),
              if (!widget.unnamedOnly) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: PoseFilterBar(
                      selectedTags: _tags,
                      tagCounts: _tagCounts,
                      searchQuery: _searchQuery,
                      onSearchChanged: (q) {
                        _searchQuery = q;
                        _loadAll();
                      },
                      onToggleTag: _toggleTag,
                      onClear: () {
                        setState(() {
                          _tags = const {};
                          _searchQuery = '';
                        });
                        _loadAll();
                      },
                      hidePostureRow: subTags.isNotEmpty,
                    ),
                  ),
                ),
                if (!_loading)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Text(
                        l.poseShowingOf(_ids.length, _total),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ),
                if (_ids.isEmpty && !_loading)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyState(
                      icon: Icons.accessibility_new,
                      title: l.bodiesNothingMatches,
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.all(12),
                    sliver: SliverGrid.builder(
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 180,
                        mainAxisSpacing: 10,
                        crossAxisSpacing: 10,
                        childAspectRatio: 0.68,
                      ),
                      itemCount: _ids.length,
                      itemBuilder: (context, i) {
                        final id = _ids[i];
                        return selection.tile(
                          id,
                          onOpen: () => _openBody(id),
                          child: Material(
                            color: theme.colorScheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(14),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: Key('family-body-$id'),
                              onTap: () => _openBody(id),
                              child: CropImage(
                                path: _rows[id]?.cropPath,
                                fit: BoxFit.contain,
                                expandable: false,
                                placeholderIcon: Icons.accessibility_new,
                                cacheWidth: 384,
                              ),
                            ),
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _clusterCard(
    BuildContext context,
    AppLocalizations l,
    ThemeData theme,
    PoseAutoClusterSummary c,
    int index, {
    bool wide = false,
  }) {
    final samples = [
      for (final id in c.sampleBodyIds.take(4)) _clusterSamples[id]?.cropPath,
    ];
    final tagsLine = [
      for (final t in c.tags.take(3)) poseLabel(l, t),
    ].join(' · ');

    return SizedBox(
      width: wide ? double.infinity : 210,
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('cluster-card-${c.id}'),
          onTap: () async {
            final changed = await Navigator.of(context).push<bool>(
              MaterialPageRoute<bool>(
                builder: (_) => PoseClusterScreen(
                  cluster: c,
                  clusterNumber: index,
                  personId: widget.personId,
                ),
              ),
            );
            if (changed == true && mounted) await _loadAll();
          },
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: 68,
                      height: 68,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: samples.isEmpty
                            ? PoseDiagram(feature: c.centroidFeature)
                            : GridView.count(
                                crossAxisCount: 2,
                                physics: const NeverScrollableScrollPhysics(),
                                mainAxisSpacing: 2,
                                crossAxisSpacing: 2,
                                children: [
                                  for (var k = 0; k < 4; k++)
                                    k < samples.length && samples[k] != null
                                        ? CropImage(
                                            path: samples[k],
                                            fit: BoxFit.cover,
                                            expandable: false,
                                            placeholderIcon:
                                                Icons.accessibility_new,
                                          )
                                        : Container(
                                            color: theme.colorScheme
                                                .surfaceContainerHighest,
                                          ),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${l.poseClusterUnnamedTitle(index)} · ${c.bodyCount}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge,
                          ),
                          if (tagsLine.isNotEmpty)
                            Text(
                              tagsLine,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          if (c.aiHint != null && c.aiHint!.isNotEmpty)
                            Text(
                              c.aiHint!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.primary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.tonal(
                        key: Key('cluster-name-${c.id}'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => _nameCluster(c),
                        child: Text(l.poseNameThisPose),
                      ),
                    ),
                    PopupMenuButton<String>(
                      key: Key('cluster-menu-${c.id}'),
                      onSelected: (v) {
                        if (v == 'hide') _dismissCluster(c);
                        if (v == 'merge') _mergeCluster(c);
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'hide',
                          child: Text(l.poseHideGroup),
                        ),
                        if (_clusters.any(
                          (other) =>
                              other.id != c.id &&
                              other.scaleSource == c.scaleSource,
                        ))
                          PopupMenuItem(
                            value: 'merge',
                            child: Text(l.poseMergeGroup),
                          ),
                      ],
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

  Future<void> _openBody(int bodyId) async {
    final db = ref.read(databaseProvider);
    final mediaId = _rows[bodyId]?.mediaId;
    final bodyRow = await (db.select(
      db.bodies,
    )..where((b) => b.id.equals(bodyId))).getSingleOrNull();
    final tagRows = await db
        .customSelect(
          'SELECT DISTINCT tag FROM body_pose_tags WHERE body_id = ? ORDER BY tag',
          variables: [Variable.withInt(bodyId)],
        )
        .get();
    final tags = [for (final r in tagRows) r.read<String>('tag')];
    if (tags.isEmpty) {
      final poseRow = await (db.select(
        db.bodyPoseFeatures,
      )..where((x) => x.bodyId.equals(bodyId))).getSingleOrNull();
      if (poseRow != null) {
        tags.addAll(poseRow.tags.split(',').where((t) => t.isNotEmpty));
      }
    }
    final mediaRow = await (db.select(
      db.media,
    )..where((m) => m.id.equals(mediaId ?? -1))).getSingleOrNull();
    final exposedKinds = await ref.read(exposedMatcherProvider).kindsOf(bodyId);
    if (!mounted) return;
    final bbox = bodyRow == null
        ? null
        : (
            x: bodyRow.bboxX,
            y: bodyRow.bboxY,
            w: bodyRow.bboxW,
            h: bodyRow.bboxH,
          );
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => BodyInspectionSheet(
        bodyId: bodyId,
        mediaId: mediaId,
        cropPath: _rows[bodyId]?.cropPath,
        kpts: bodyRow?.kpts,
        bbox: bbox,
        imageSize: mediaRow?.width == null || mediaRow?.height == null
            ? null
            : Size(mediaRow!.width!.toDouble(), mediaRow.height!.toDouble()),
        tags: tags,
        exposedAreas: [for (final k in exposedKinds) k.name],
        hasBodyDescriptor: bodyRow?.osnetV1?.length == 512,
      ),
    );
    if (!mounted || choice == null) return;
    final personParam = widget.personId != null
        ? '&personId=${widget.personId}'
        : '';
    if (choice.startsWith('exposed-')) {
      context.push('${Routes.bodies}?similar=$bodyId$personParam');
      return;
    }
    switch (choice) {
      case 'whole-body':
      case 'similar':
        context.push('${Routes.bodies}?similar=$bodyId$personParam');
      case 'colours':
        context.push('${Routes.bodies}?colours=$bodyId$personParam');
      case 'group-pose':
        if (mediaId != null) await nameGroupPose(context, ref, mediaId);
      case 'equipment':
        if (mediaId != null) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => EquipmentPhotoScreen(mediaId: mediaId),
            ),
          );
        }
      case 'mark':
        await showMarkTattoo(context, ref, bodyId);
      case 'pose':
        if (await nameBodyPose(context, ref, bodyId) && mounted) {
          await _loadAll();
        }
      case 'outfit':
        await nameBodyOutfit(context, ref, bodyId, personId: widget.personId);
      case 'photo':
        if (mediaId != null) context.push('${Routes.media}/$mediaId');
    }
  }
}
