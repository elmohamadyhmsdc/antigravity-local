import '../../ui/selection/selection_collection.dart';
import '../../ui/selection/collection_actions.dart';
import 'package:drift/drift.dart' show Variable, BooleanExpressionOperators;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../domain/pose/body_categories.dart' show CategoryMatch;
import '../../domain/pose/exposed_matching.dart';
import '../../domain/pose/outfit_palette.dart';
import '../../domain/pose/pose_auto_clusterer.dart';
import '../../domain/pose/pose_rules.dart';
import '../../domain/pose/group_poses.dart';
import '../../domain/grouping/body_search.dart';
import '../marks/mark_tattoo.dart';
import '../shared/crop_image.dart';
import 'body_areas.dart';
import 'body_inspection_sheet.dart';
import 'pose_cluster_screen.dart';
import 'pose_family_screen.dart';
import 'pose_filter_bar.dart';
import 'pose_visuals.dart';
import 'discovery_widgets.dart';
import 'body_comparison_sheet.dart';
import 'group_pose_screens.dart';
import 'equipment_screens.dart';
import '../../domain/pose/group_pose_matcher.dart';
import '../../domain/pose/pose_index.dart' show decodeTags, poseRulesVersion;
import 'body_naming.dart';
import '../shared/empty_state.dart';
import '../shared/person_picker.dart';

String outfitColorLabel(AppLocalizations l, OutfitColor c) => switch (c) {
  OutfitColor.white => l.outfitColorWhite,
  OutfitColor.lightGrey => l.outfitColorLightGrey,
  OutfitColor.darkGrey => l.outfitColorDarkGrey,
  OutfitColor.black => l.outfitColorBlack,
  OutfitColor.red => l.outfitColorRed,
  OutfitColor.orange => l.outfitColorOrange,
  OutfitColor.yellow => l.outfitColorYellow,
  OutfitColor.green => l.outfitColorGreen,
  OutfitColor.cyan => l.outfitColorCyan,
  OutfitColor.blue => l.outfitColorBlue,
  OutfitColor.purple => l.outfitColorPurple,
  OutfitColor.pink => l.outfitColorPink,
};

const _bodiesPageSize = 60;

/// Roadmap Phase 4 / section 6.1: the library's bodies, filtered by detailed pose chips and outfit colours,
/// with "find similar pose" and "name this pose / outfit" from an example. [personId] scopes everything
/// to one person (the Poses / Outfits chips of the person page).
class BodiesScreen extends ConsumerStatefulWidget {
  const BodiesScreen({
    super.key,
    this.personId,
    this.initialSimilar,
    this.initialSimilarColours,
    this.isRoot = false,
    this.initialTab = 0,
    this.initialPose,
    this.initialPoses = const {},
    this.initialFamily,
    this.initialColor,
    this.initialGroup,
  });

  final bool isRoot;
  final int initialTab;
  final String? initialPose;
  final Set<String> initialPoses;
  final String? initialFamily;
  final String? initialColor;
  final String? initialGroup;
  final int? personId;

  /// Deep links from the photo viewer: start on "similar pose" / "similar colours" of this body.
  final int? initialSimilar;
  final int? initialSimilarColours;

  @override
  ConsumerState<BodiesScreen> createState() => _BodiesScreenState();
}

class _BodiesScreenState extends ConsumerState<BodiesScreen> {
  final _allScroll = ScrollController();
  Set<String> _tags = const {};
  String? _family;
  String _searchQuery = '';
  OutfitColor? _color;
  int? _similarTo;
  bool _wholeBody = false;
  int? _colourTwinOf; // set: ranked by outfit colours of this body
  String?
  _groupTag; // set: photos with this multi-person tag (shown by one body each)
  Map<String, int> _groupCounts = const {};
  ExposedKind?
  _exposedKind; // set: the similar search is on the exposed-region embeddings, not the pose
  List<int> _ids = const [];
  List<int> _specialAllIds = const [];
  int _totalCount = 0;
  Map<int, BodyTile> _rows = const {};
  Map<String, int> _counts = const {};
  bool _preparing = true;
  bool _clustersOn = false;
  int _areasVersion = 0;
  int _categoryVersion = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _failed = false;
  bool _showMoreFilters = false;
  Map<int, ({double similarity, double? coverage})> _matches = const {};
  int _generation =
      0; // a slower, older reload must never overwrite a newer one

  @override
  void initState() {
    super.initState();
    _allScroll.addListener(_onAllScroll);
    final initial = <String>{
      ...widget.initialPoses.where(PoseTag.allWithAi.contains),
      if (widget.initialPose != null &&
          PoseTag.allWithAi.contains(widget.initialPose))
        widget.initialPose!,
    };
    _tags = initial;
    _family = PoseFamily.byId(widget.initialFamily)?.id;
    _color = OutfitColor.values
        .where((color) => color.name == widget.initialColor)
        .firstOrNull;
    _groupTag = GroupTag.all.contains(widget.initialGroup)
        ? widget.initialGroup
        : null;
    _similarTo = widget.initialSimilar;
    _colourTwinOf = widget.initialSimilarColours;
    _prepare();
  }

  @override
  void dispose() {
    _allScroll.removeListener(_onAllScroll);
    _allScroll.dispose();
    super.dispose();
  }

  void _onAllScroll() {
    if (!_loading &&
        !_loadingMore &&
        _ids.length < _totalCount &&
        _allScroll.hasClients &&
        _allScroll.position.extentAfter < 800) {
      _loadNextPage();
    }
  }

  /// Descriptors are built lazily the first time the screen opens (and after scans).
  Future<void> _prepare() async {
    try {
      final poses = ref.read(poseIndexProvider);
      await poses.rebuild();
      final db = ref.read(databaseProvider);
      if (await db.setting('pose.matches.version') != '$poseRulesVersion') {
        await ref.read(bodyCategoriesProvider).rescoreAllPoses();
        await db.putSetting('pose.matches.version', '$poseRulesVersion');
        if (mounted) setState(() => _categoryVersion++);
      }
      final clusters = ref.read(exposedClustersProvider);
      final clustersOn = await clusters.enabled;
      if (clustersOn && await db.setting('areas.matches.version') != '2') {
        await clusters.rebuild(ExposedKind.chest);
        await clusters.rebuild(ExposedKind.buttocks);
        await db.putSetting('areas.matches.version', '2');
        if (mounted) setState(() => _areasVersion++);
      }
      if (!mounted) return;
      setState(() {
        _preparing = false;
        _clustersOn = clustersOn;
      });
      await _reload();
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _preparing = false;
          _loading = false;
        });
      }
    }
  }

  bool get _isStandardQuery =>
      _groupTag == null &&
      _colourTwinOf == null &&
      _similarTo == null &&
      _color == null;

  Future<void> _reload() async {
    try {
      final generation = ++_generation;
      setState(() => _loading = true);
      final poses = ref.read(poseIndexProvider);
      final counts = await poses.tagCounts(
        activeTags: _tags,
        family: _family,
        personId: widget.personId,
      );
      final matches = <int, ({double similarity, double? coverage})>{};
      var groupCounts = _groupCounts;
      if (widget.personId == null) {
        groupCounts = await GroupPhotos(ref.read(databaseProvider)).counts();
      }
      List<int> pageIds;
      List<int> specialAllIds = const [];
      int totalCount;
      if (_isStandardQuery) {
        final page = await poses.queryBodies(
          tags: _tags,
          family: _family,
          textQuery: _searchQuery,
          personId: widget.personId,
          limit: _bodiesPageSize,
          offset: 0,
        );
        pageIds = page.ids;
        totalCount = page.total;
      } else {
        if (_groupTag != null) {
          specialAllIds = await _photoRepresentatives(_groupTag!);
        } else if (_colourTwinOf != null) {
          final draft = await ref
              .read(bodyCategoriesProvider)
              .draftOutfit(
                _colourTwinOf!,
                threshold: 0.75,
                personId: widget.personId,
              );
          for (final m in draft?.matches ?? const <CategoryMatch>[]) {
            matches[m.bodyId] = (similarity: m.similarity, coverage: null);
          }
          specialAllIds = [
            for (final m in draft?.matches ?? const <CategoryMatch>[])
              if (m.bodyId != _colourTwinOf) m.bodyId,
          ];
        } else if (_similarTo != null && _wholeBody) {
          final ranked = await similarBodies(
            ref.read(databaseProvider),
            _similarTo!,
          );
          for (final r in ranked) {
            matches[r.bodyId] = (similarity: r.similarity, coverage: null);
          }
          specialAllIds = [for (final r in ranked) r.bodyId];
        } else if (_similarTo != null && _exposedKind != null) {
          final ranked = await ref
              .read(exposedMatcherProvider)
              .findSimilar(_similarTo!, _exposedKind!, personId: widget.personId);
          for (final r in ranked) {
            matches[r.bodyId] = (similarity: r.similarity, coverage: null);
          }
          specialAllIds = [for (final r in ranked) r.bodyId];
        } else if (_similarTo != null) {
          final ranked = await poses.findSimilar(
            _similarTo!,
            personId: widget.personId,
          );
          for (final r in ranked) {
            matches[r.bodyId] = (similarity: r.similarity, coverage: r.coverage);
          }
          specialAllIds = [for (final r in ranked) r.bodyId];
        } else {
          specialAllIds = await poses.bodiesWithColor(
            _color!,
            personId: widget.personId,
          );
        }
        totalCount = specialAllIds.length;
        pageIds = specialAllIds.take(_bodiesPageSize).toList();
      }
      final rows = await _fetch(
        {...pageIds, ?_similarTo, ?_colourTwinOf}.toList(),
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _matches = matches;
        _failed = false;
        _counts = counts;
        _groupCounts = groupCounts;
        _specialAllIds = specialAllIds;
        _totalCount = totalCount;
        _ids = pageIds.where(rows.containsKey).toList();
        _rows = rows;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _preparing = false;
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadNextPage() async {
    final generation = _generation;
    setState(() => _loadingMore = true);
    final List<int> nextIds;
    int totalCount = _totalCount;
    if (_isStandardQuery) {
      final page = await ref.read(poseIndexProvider).queryBodies(
        tags: _tags,
        family: _family,
        textQuery: _searchQuery,
        personId: widget.personId,
        limit: _bodiesPageSize,
        offset: _ids.length,
      );
      nextIds = page.ids;
      totalCount = page.total;
    } else {
      nextIds = _specialAllIds.skip(_ids.length).take(_bodiesPageSize).toList();
    }
    final tiles = await _fetch(nextIds);
    if (!mounted || generation != _generation) return;
    setState(() {
      _rows = {..._rows, ...tiles};
      _ids = [
        ..._ids,
        for (final id in nextIds)
          if (tiles.containsKey(id) && !_ids.contains(id)) id,
      ];
      _totalCount = totalCount;
      _loadingMore = false;
    });
  }

  Future<Map<int, BodyTile>> _fetch(List<int> ids) => fetchBodyTiles(ref, ids);

  /// One body per photo that has the multi-person [tag] (the grid shows bodies; "open the photo" is an action).
  Future<List<int>> _photoRepresentatives(String tag) async {
    final photos = await GroupPhotos(
      ref.read(databaseProvider),
    ).photosWith(tag);
    if (photos.isEmpty) return const [];
    final db = ref.read(databaseProvider);
    final out = <int>[];
    for (var start = 0; start < photos.length; start += 400) {
      final slice = photos.skip(start).take(400).toList();
      final rows = await db
          .customSelect(
            "SELECT MIN(id) AS id FROM bodies WHERE kind = 'person' AND hidden = 0 AND frame_number IS NULL AND media_id IN (${slice.join(',')}) GROUP BY media_id ORDER BY media_id DESC",
            readsFrom: {db.bodies},
          )
          .get();
      out.addAll(rows.map((r) => r.read<int>('id')));
    }
    return out;
  }

  void _filter({
    Set<String>? tags,
    String? family,
    String? searchQuery,
    OutfitColor? color,
    int? similar,
    bool wholeBody = false,
    ExposedKind? exposed,
    int? colours,
    String? group,
  }) {
    setState(() {
      _tags = tags ?? const {};
      _family = family;
      if (searchQuery != null) _searchQuery = searchQuery;
      _color = color;
      _similarTo = similar;
      _wholeBody = wholeBody;
      _exposedKind = exposed;
      _colourTwinOf = colours;
      _groupTag = group;
    });
    _reload();
  }

  void _toggleTag(String tag) {
    final next = {..._tags};
    if (!next.add(tag)) next.remove(tag);
    _filter(
      tags: next,
      family: _family,
      color: _color,
      group: _groupTag,
    );
  }

  String _groupLabel(AppLocalizations l, String tag) => groupTagLabel(l, tag);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    // Keep destination tabs stable while their data prepares.
    final areas = widget.personId == null;
    return DefaultTabController(
      length: areas ? 6 : 5,
      initialIndex: widget.initialTab.clamp(0, areas ? 5 : 4),
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.isRoot ? 'Discover' : l.bodiesTitle),
          automaticallyImplyLeading: !widget.isRoot,
          leading: widget.isRoot
              ? null
              : BackButton(onPressed: () => leave(context, Routes.library)),
          actions: [
            if (widget.personId == null)
              PopupMenuButton<String>(
                key: const Key('bodies-menu'),
                onSelected: (value) async {
                  if (value == 'clusters') {
                    await _toggleClusters();
                  } else if (value == 'marks') {
                    final person = await pickPerson(context, allowNew: false);
                    if (person?.personId != null && context.mounted) {
                      context.push(
                        '${Routes.marks}?personId=${person!.personId}',
                      );
                    }
                  }
                },
                itemBuilder: (_) => [
                  if (widget.isRoot)
                    const PopupMenuItem<String>(
                      value: 'marks',
                      child: Text('Marks'),
                    ),
                  CheckedPopupMenuItem<String>(
                    key: const Key('clusters-toggle'),
                    value: 'clusters',
                    checked: _clustersOn,
                    child: Text(l.clustersToggle),
                  ),
                ],
              ),
          ],
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(key: const Key('bodies-tab-all'), text: l.bodiesTabAll),
              Tab(key: const Key('bodies-tab-poses'), text: l.bodiesTabPoses),
              Tab(
                key: const Key('bodies-tab-outfits'),
                text: l.bodiesTabOutfits,
              ),
              Tab(key: const Key('bodies-tab-groups'), text: l.groupPoseTab),
              Tab(
                key: const Key('bodies-tab-equipment'),
                text: l.bodiesTabEquipment,
              ),
              if (areas)
                Tab(key: const Key('bodies-tab-areas'), text: l.bodiesTabAreas),
            ],
          ),
        ),
        body: Builder(
          builder: (tabContext) => TabBarView(
            children: [
              _allTab(l),
              _CategoryList(
                key: ValueKey('poses-$_categoryVersion'),
                pose: true,
                onChooseExample: () {
                  _filter();
                  DefaultTabController.of(tabContext).animateTo(0);
                },
                personId: widget.personId,
                counts: _counts,
                onTag: (tag) {
                  _filter(tags: {tag});
                  DefaultTabController.of(tabContext).animateTo(0);
                },
              ),
              _CategoryList(
                key: ValueKey('outfits-$_categoryVersion'),
                pose: false,
                onChooseExample: () {
                  _filter();
                  DefaultTabController.of(tabContext).animateTo(0);
                },
                personId: widget.personId,
              ),
              GroupPosesTab(personId: widget.personId),
              EquipmentTab(personId: widget.personId),
              if (areas)
                if (!_clustersOn)
                  EmptyState(
                    icon: Icons.highlight_alt,
                    title: l.bodiesTabAreas,
                    body: l.discoveryAreaPrecision,
                    actionLabel: l.clustersToggle,
                    onAction: _preparing || _loading ? null : _toggleClusters,
                  )
                else
                  BodyAreasTab(
                    key: ValueKey('areas-$_areasVersion'),
                    onSimilar: (id, kind) {
                      _filter(similar: id, exposed: kind);
                      DefaultTabController.of(tabContext).animateTo(0);
                    },
                  ),
            ],
          ),
        ),
      ),
    );
  }

  /// Switches the experimental grouping on (and builds the groups) or off. Off keeps the clusters but hides
  /// the tab and stops queueing suggestions.
  Future<void> _toggleClusters() async {
    final service = ref.read(exposedClustersProvider);
    final on = !_clustersOn;
    await service.setEnabled(on);
    if (on) {
      setState(() => _loading = true);
      await service.rebuild(ExposedKind.chest);
      await service.rebuild(ExposedKind.buttocks);
    }
    if (!mounted) return;
    setState(() {
      _clustersOn = on;
      _loading = false;
      _areasVersion++;
    });
  }

  Widget _allTab(AppLocalizations l) {
    if (_failed) {
      return EmptyState(
        icon: Icons.refresh,
        title: l.bodiesLoadFailed,
        actionLabel: l.bodiesRetry,
        onAction: _prepare,
      );
    }
    final reference = _similarTo ?? _colourTwinOf;
    final filtered =
        reference != null ||
        _tags.isNotEmpty ||
        _family != null ||
        _searchQuery.isNotEmpty ||
        _color != null ||
        _groupTag != null;
    return SelectionCollection<int>(
      name: 'bodies',
      partial: true,
      items: _ids,
      idOf: (id) => id,
      actions: (_) => bodyCollectionActions(ref, personId: widget.personId),
      onCompleted: _reload,
      builder: (context, selection) => RefreshIndicator(
        onRefresh: _prepare,
        child: CustomScrollView(
          key: const PageStorageKey('body-results'),
          controller: _allScroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_preparing || _loading) const LinearProgressIndicator(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    child: DiscoveryIntro(
                      title: reference == null
                          ? l.bodiesTabAll
                          : l.discoveryCompare,
                      description: reference == null
                          ? l.discoveryAllIntro
                          : _wholeBody
                          ? l.bodyComparisonHint
                          : _exposedKind != null
                          ? l.discoveryAreaPrecision
                          : _colourTwinOf != null
                          ? l.discoveryOutfitIntro
                          : l.discoveryPosePrecision,
                      icon: reference == null
                          ? Icons.photo_library_outlined
                          : Icons.compare_outlined,
                      count: _loading ? null : _totalCount,
                    ),
                  ),
                  if (!_loading && _totalCount > _ids.length)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        l.poseShowingOf(_ids.length, _totalCount),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  if (reference != null || _groupTag != null || _family != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: InputChip(
                          key: const Key('bodies-similar-chip'),
                          label: Text(
                            _groupTag != null
                                ? _groupLabel(l, _groupTag!)
                                : _family != null
                                ? poseFamilyLabel(l, _family!)
                                : _colourTwinOf != null
                                ? l.bodiesSimilarColoursTitle
                                : _wholeBody
                                ? l.findSimilarBodies
                                : _exposedKind == null
                                ? l.bodiesSimilarTitle
                                : _exposedKind == ExposedKind.chest
                                ? l.equipmentAreaChestSimilar
                                : l.equipmentAreaLowerSimilar,
                          ),
                          onDeleted: () => _filter(),
                          deleteButtonTooltipMessage: l.bodiesClearFilter,
                        ),
                      ),
                    ),
                  if (reference != null)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 64,
                            height: 88,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: CropImage(
                                path: _rows[reference]?.cropPath,
                                fit: BoxFit.contain,
                                placeholderIcon: Icons.accessibility_new,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l.groupPoseReference,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                                Text(
                                  l.discoveryCompareHint,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ExpansionTile(
                    key: const Key('bodies-filters'),
                    initiallyExpanded: reference == null,
                    title: Text(
                      _tags.isEmpty
                          ? l.discoveryBrowse
                          : l.poseFiltersCount(_tags.length),
                    ),
                    leading: const Icon(Icons.tune),
                    children: [
                      if (_showMoreFilters ||
                          _searchQuery.isNotEmpty ||
                          _tags.any((t) => !PoseTag.all.contains(t)))
                        PoseFilterBar(
                          selectedTags: _tags,
                          tagCounts: _counts,
                          searchQuery: _searchQuery,
                          onSearchChanged: (q) => _filter(
                            tags: _tags,
                            family: _family,
                            searchQuery: q,
                          ),
                          onToggleTag: _toggleTag,
                          onClear: () => _filter(searchQuery: ''),
                          extraLeadingChips: [
                            if (widget.personId == null)
                              for (final tag in GroupTag.all)
                                if ((_groupCounts[tag] ?? 0) > 0)
                                  FilterChip(
                                    key: Key('group-chip-$tag'),
                                    label: Text(
                                      '${_groupLabel(l, tag)} · ${_groupCounts[tag]}',
                                    ),
                                    selected: _groupTag == tag,
                                    onSelected: (on) =>
                                        _filter(group: on ? tag : null),
                                  ),
                          ],
                        )
                      else
                        _filterRow([
                          for (final tag in PoseTag.all)
                            if ((_counts[tag] ?? 0) > 0 ||
                                _tags.contains(tag))
                              FilterChip(
                                key: Key('pose-chip-$tag'),
                                label: Text(
                                  '${poseLabel(l, tag)} · ${_counts[tag] ?? 0}',
                                ),
                                selected: _tags.contains(tag),
                                onSelected: (_) => _toggleTag(tag),
                              ),
                          if (widget.personId == null)
                            for (final tag in GroupTag.all)
                              if ((_groupCounts[tag] ?? 0) > 0)
                                FilterChip(
                                  key: Key('group-chip-$tag'),
                                  label: Text(
                                    '${_groupLabel(l, tag)} · ${_groupCounts[tag]}',
                                  ),
                                  selected: _groupTag == tag,
                                  onSelected: (on) =>
                                      _filter(group: on ? tag : null),
                                ),
                          ActionChip(
                            key: const Key('pose-more-filters'),
                            avatar: const Icon(Icons.tune, size: 16),
                            label: Text(l.poseFiltersCount(
                              PoseTag.allDetailed.length,
                            )),
                            onPressed: () =>
                                setState(() => _showMoreFilters = true),
                          ),
                        ]),
                      _filterRow([
                        for (final color in OutfitColor.values)
                          FilterChip(
                            key: Key('color-chip-${color.name}'),
                            label: Text(outfitColorLabel(l, color)),
                            selected: _color == color,
                            onSelected: (on) =>
                                _filter(color: on ? color : null),
                          ),
                      ]),
                    ],
                  ),
                  if (filtered && reference == null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: () => _filter(searchQuery: ''),
                        icon: const Icon(Icons.close),
                        label: Text(l.bodiesClearFilter),
                      ),
                    ),
                ],
              ),
            ),
            if (_ids.isEmpty && !_loading && !_preparing)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: Icons.accessibility_new,
                  title: filtered ? l.bodiesNothingMatches : l.bodiesEmpty,
                ),
              )
            else
              _grid(
                _ids,
                (id) => reference == null ? _openActions(id) : _compare(id),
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

  Widget _filterRow(List<Widget> children) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Row(
      children: [
        for (final child in children)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: child,
          ),
      ],
    ),
  );

  Widget _grid(List<int> ids, void Function(int id) onTap) => SliverPadding(
    padding: const EdgeInsets.all(12),
    sliver: SliverGrid.builder(
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: _matches.isEmpty ? .68 : .58,
      ),
      itemCount: ids.length,
      itemBuilder: (context, i) {
        final id = ids[i];
        final score = _matches[id];
        final selection = SelectionCollection.of<int>(context);
        return selection.tile(
          id,
          onOpen: () => onTap(id),
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: Key('body-$id'),
              onTap: () => onTap(id),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: CropImage(
                      path: _rows[id]?.cropPath,
                      fit: BoxFit.contain,
                      expandable: false,
                      placeholderIcon: Icons.accessibility_new,
                      cacheWidth: 384,
                    ),
                  ),
                  if (score != null)
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text(
                        AppLocalizations.of(
                          context,
                        ).discoverySimilarity((score.similarity * 100).round()),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  Future<void> _compare(int id) async {
    final l = AppLocalizations.of(context);
    final score = _matches[id];
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => BodyComparisonSheet(
        referenceId: (_similarTo ?? _colourTwinOf)!,
        candidateId: id,
        showPose: _colourTwinOf == null && !_wholeBody,
        wholeBody: _wholeBody,
        title: _colourTwinOf != null
            ? l.bodiesSimilarColoursTitle
            : _wholeBody
            ? l.findSimilarBodies
            : _exposedKind != null
            ? l.bodiesTabAreas
            : l.bodiesSimilarTitle,
        similarity: score?.similarity,
        coverage: score?.coverage,
        area: _exposedKind?.name,
      ),
    );
    if (action == 'inspect' && mounted) await _openActions(id);
    if (action == 'linked' && mounted) await _reload();
  }

  Future<void> _openActions(int bodyId) async {
    final mediaId = _rows[bodyId]?.mediaId;
    final exposedKinds = await ref.read(exposedMatcherProvider).kindsOf(bodyId);
    final db = ref.read(databaseProvider);
    final bodyRow = await (db.select(
      db.bodies,
    )..where((b) => b.id.equals(bodyId))).getSingleOrNull();
    final poseRow = await (db.select(
      db.bodyPoseFeatures,
    )..where((x) => x.bodyId.equals(bodyId))).getSingleOrNull();
    final mediaRow = await (db.select(
      db.media,
    )..where((m) => m.id.equals(mediaId ?? -1))).getSingleOrNull();
    final tagRows = await db
        .customSelect(
          'SELECT DISTINCT tag FROM body_pose_tags WHERE body_id = ? ORDER BY tag',
          variables: [Variable.withInt(bodyId)],
        )
        .get();
    final tags = tagRows.isNotEmpty
        ? [for (final r in tagRows) r.read<String>('tag')]
        : (poseRow == null ? const <String>[] : decodeTags(poseRow.tags));
    final bbox = bodyRow == null
        ? null
        : (
            x: bodyRow.bboxX,
            y: bodyRow.bboxY,
            w: bodyRow.bboxW,
            h: bodyRow.bboxH,
          );

    if (!mounted) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => BodyInspectionSheet(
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
    if (choice.startsWith('exposed-')) {
      _filter(
        similar: bodyId,
        exposed: ExposedKind.values.byName(choice.substring(8)),
      );
      return;
    }
    switch (choice) {
      case 'whole-body':
        _filter(similar: bodyId, wholeBody: true);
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
      case 'similar':
        _filter(similar: bodyId);
      case 'mark':
        await showMarkTattoo(context, ref, bodyId);
      case 'colours':
        _filter(colours: bodyId);
      case 'pose':
        if (await nameBodyPose(context, ref, bodyId)) {
          setState(() => _categoryVersion++);
        }
      case 'outfit':
        if (await nameBodyOutfit(
          context,
          ref,
          bodyId,
          personId: widget.personId,
        )) {
          setState(() => _categoryVersion++);
        }
      case 'photo':
        context.push('${Routes.media}/$mediaId');
    }
  }
}

/// The saved pose or outfit groups; tap one to see its bodies, long-press a body to take it out.
class _CategoryList extends ConsumerStatefulWidget {
  const _CategoryList({
    super.key,
    required this.pose,
    this.personId,
    this.counts = const {},
    this.onTag,
    this.onChooseExample,
  });
  final Map<String, int> counts;
  final void Function(String)? onTag;
  final VoidCallback? onChooseExample;

  final bool pose;
  final int? personId;

  @override
  ConsumerState<_CategoryList> createState() => _CategoryListState();
}

class _CategoryListState extends ConsumerState<_CategoryList>
    with AutomaticKeepAliveClientMixin {
  String _search = '';
  @override
  bool get wantKeepAlive => true;
  List<({int id, String name, int count, String? cropPath})> _items = const [];
  List<PoseAutoClusterSummary> _unnamedClusters = const [];
  int _unnamedTotal = 0;
  Map<int, BodyTile> _clusterSamples = const {};
  Map<String, ({int count, List<String> cropPaths})> _familySamples = const {};
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final db = ref.read(databaseProvider);
    final categories = ref.read(bodyCategoriesProvider);
    final items = <({int id, String name, int count, String? cropPath})>[];
    List<PoseAutoClusterSummary> unnamed = const [];
    var unnamedTotal = 0;
    Map<int, BodyTile> clusterSamples = const {};
    Map<String, ({int count, List<String> cropPaths})> familySamples = const {};
    if (widget.pose) {
      // Ensure the pose index is built before auto-clustering (avoids race when
      // opening the Poses tab directly before _BodiesScreenState._prepare completes).
      await ref.read(poseIndexProvider).rebuild();
      final clusterer = ref.read(poseAutoClustererProvider);
      if (await db.setting('pose.clusters.version') != '$poseRulesVersion') {
        await clusterer.rebuild();
      }
      for (final c in await (db.select(
        db.poseCategories,
      )..where((c) => c.kind.equals(groupPoseKind).not())).get()) {
        items.add((
          id: c.id,
          name: c.name,
          count: (await categories.bodiesInPose(c.id)).length,
          cropPath: c.exemplarBodyId == null
              ? null
              : (await fetchBodyTiles(ref, [
                  c.exemplarBodyId!,
                ]))[c.exemplarBodyId]?.cropPath,
        ));
      }
      unnamedTotal = await clusterer.countClusters(personId: widget.personId);
      unnamed = await clusterer.listClusters(
        personId: widget.personId,
        limit: 20,
      );
      final sampleIds = <int>{
        for (final c in unnamed) ...c.sampleBodyIds.take(4),
      }.toList();
      if (sampleIds.isNotEmpty) {
        clusterSamples = await fetchBodyTiles(ref, sampleIds);
      }
      familySamples = await ref
          .read(poseIndexProvider)
          .familySampleCrops(personId: widget.personId);
    } else {
      for (final c in await db.select(db.outfitCategories).get()) {
        if (widget.personId != null &&
            c.personId != null &&
            c.personId != widget.personId) {
          continue;
        }
        items.add((
          id: c.id,
          name: c.name,
          count: (await categories.bodiesInOutfit(c.id)).length,
          cropPath: c.exemplarBodyId == null
              ? null
              : (await fetchBodyTiles(ref, [
                  c.exemplarBodyId!,
                ]))[c.exemplarBodyId]?.cropPath,
        ));
      }
    }
    if (mounted) {
      setState(() {
        _items = items;
        _unnamedClusters = unnamed;
        _unnamedTotal = unnamedTotal;
        _clusterSamples = clusterSamples;
        _familySamples = familySamples;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l = AppLocalizations.of(context);
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final selectable = _items
        .where((item) => item.name.toLowerCase().contains(_search))
        .map((item) => item.id)
        .toList();
    return SelectionCollection<int>(
      name: widget.pose ? 'saved-poses' : 'saved-outfits',
      items: selectable,
      idOf: (id) => id,
      onCompleted: _load,
      actions: (_) => [
        CollectionAction<int>(
          id: 'refresh',
          label: 'Refresh selected matches',
          icon: Icons.refresh,
          run: (context, ids) async {
            final categories = ref.read(bodyCategoriesProvider);
            for (final id in ids) {
              if (widget.pose) {
                await categories.rescorePose(id);
              } else {
                await categories.rescoreOutfit(id);
              }
            }
            return true;
          },
        ),
        CollectionAction<int>(
          id: 'delete',
          label: l.categoryDelete,
          icon: Icons.delete_outline,
          destructive: true,
          confirmation:
              'Remove the selected saved categories. Body detections and original media are kept.',
          run: (context, ids) async {
            await ref.read(databaseProvider).transaction(() async {
              for (final id in ids) {
                if (widget.pose) {
                  await ref.read(bodyCategoriesProvider).deletePose(id);
                } else {
                  await ref.read(bodyCategoriesProvider).deleteOutfit(id);
                }
              }
            });
            return true;
          },
        ),
      ],
      builder: (context, selection) => ListView(
        key: PageStorageKey(widget.pose ? 'saved-poses' : 'saved-outfits'),
        padding: const EdgeInsets.all(16),
        children: [
          DiscoveryIntro(
            title: widget.pose ? l.bodiesTabPoses : l.bodiesTabOutfits,
            description: widget.pose
                ? l.discoveryPoseIntro
                : l.discoveryOutfitIntro,
            icon: widget.pose
                ? Icons.accessibility_new
                : Icons.checkroom_outlined,
            count: _items.isEmpty ? null : _items.length,
          ),
          if (_items.isNotEmpty)
            DiscoverySearch(
              key: ValueKey('saved-search-${widget.pose}'),
              hint: l.discoverySearchSaved,
              onChanged: (value) => setState(() => _search = value),
            ),
          if (_search.isNotEmpty &&
              !_items.any((item) => item.name.toLowerCase().contains(_search)))
            Text(l.discoveryNoSearch),

          if (_items.isNotEmpty && widget.pose)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                l.poseSavedTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          for (final item in _items.where(
            (item) => item.name.toLowerCase().contains(_search),
          ))
            selection.tile(
              item.id,
              child: ListTile(
                key: Key(
                  'category-${widget.pose ? 'pose' : 'outfit'}-${item.id}',
                ),
                leading: SizedBox(
                  width: 56,
                  height: 72,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: CropImage(
                      path: item.cropPath,
                      fit: BoxFit.contain,
                      placeholderIcon: widget.pose
                          ? Icons.accessibility_new
                          : Icons.checkroom_outlined,
                    ),
                  ),
                ),
                title: Text(item.name),
                subtitle: Text(l.categoryBodyCount(item.count)),
                trailing: IconButton(
                  key: Key(
                    'rename-${widget.pose ? 'pose' : 'outfit'}-${item.id}',
                  ),
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: 'Rename',
                  onPressed: () async {
                    final newName = await promptRenameDialog(
                      context,
                      title: widget.pose ? 'Rename Pose' : 'Rename Outfit',
                      initialName: item.name,
                    );
                    if (newName == null || !context.mounted) return;
                    final db = ref.read(databaseProvider);
                    if (widget.pose) {
                      await renamePoseCategory(db, item.id, newName);
                    } else {
                      await renameOutfitCategory(db, item.id, newName);
                    }
                    await _load();
                  },
                ),
                onTap: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => BodyCategoryScreen(
                        pose: widget.pose,
                        id: item.id,
                        name: item.name,
                      ),
                    ),
                  );
                  if (mounted) _load();
                },
              ),
            ),

          if (widget.pose) ...[
            if (_unnamedClusters.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.poseAutoGroupsTitle,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    TextButton(
                      key: const Key('see-all-unnamed-poses'),
                      onPressed: () async {
                        await Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PoseFamilyScreen(
                              unnamedOnly: true,
                              personId: widget.personId,
                            ),
                          ),
                        );
                        if (mounted) _load();
                      },
                      child: Text(l.poseSeeAllUnnamed(_unnamedTotal)),
                    ),
                  ],
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < _unnamedClusters.take(8).length; i++)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: _unnamedPreviewCard(
                          context,
                          l,
                          _unnamedClusters[i],
                          i + 1,
                        ),
                      ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 8),
              child: Text(
                l.posePostureTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final fam in PoseFamily.values)
                  _familyCard(context, l, fam),
              ],
            ),
            for (final section in [
              (l.posePostureTitle, PoseTag.posture),
              (l.poseArmsTitle, PoseTag.arms),
              (l.poseDirectionTitle, PoseTag.orientation),
              (l.poseDimensionLegs, PoseTag.legsDetailed),
              (l.poseDimensionFraming, PoseTag.framingDetailed),
            ]) ...[
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  section.$1,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final tag in section.$2)
                    SizedBox(
                      width: 140,
                      child: Material(
                        color: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          key: Key('pose-visual-$tag'),
                          borderRadius: BorderRadius.circular(12),
                          onTap: (widget.counts[tag] ?? 0) == 0
                              ? null
                              : () => widget.onTag?.call(tag),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 72,
                                  width: 104,
                                  child: PoseDiagram(tag: tag),
                                ),
                                Text(
                                  poseLabel(l, tag),
                                  textAlign: TextAlign.center,
                                ),
                                Text(
                                  l.categoryBodyCount(widget.counts[tag] ?? 0),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
          if (widget.onChooseExample != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: FilledButton.tonalIcon(
                key: Key('choose-${widget.pose ? 'pose' : 'outfit'}-example'),
                onPressed: widget.onChooseExample,
                icon: const Icon(Icons.add_photo_alternate_outlined),
                label: Text(l.groupPoseChooseExample),
              ),
            ),
          if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(l.categoryNone),
            ),
        ],
      ),
    );
  }

  Widget _familyCard(BuildContext context, AppLocalizations l, PoseFamily fam) {
    final sample = _familySamples[fam.id];
    final count = sample?.count ?? 0;
    final crop = sample?.cropPaths.firstOrNull;
    final theme = Theme.of(context);
    return SizedBox(
      width: 156,
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('pose-family-${fam.id}'),
          onTap: () async {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => PoseFamilyScreen(
                  bucket: fam.id,
                  personId: widget.personId,
                ),
              ),
            );
            if (mounted) _load();
          },
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 68,
                  width: double.infinity,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: crop != null
                        ? CropImage(
                            path: crop,
                            fit: BoxFit.cover,
                            expandable: false,
                            placeholderIcon: Icons.accessibility_new,
                          )
                        : PoseDiagram(
                            tag: switch (fam) {
                              PoseFamily.standing => PoseTag.standing,
                              PoseFamily.sitting => PoseTag.sitting,
                              PoseFamily.lying => PoseTag.lying,
                              PoseFamily.lowBending => PoseTag.bent,
                              PoseFamily.other => null,
                            },
                          ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  poseFamilyLabel(l, fam.id),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge,
                ),
                Text(
                  l.categoryBodyCount(count),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _unnamedPreviewCard(
    BuildContext context,
    AppLocalizations l,
    PoseAutoClusterSummary c,
    int index,
  ) {
    final theme = Theme.of(context);
    final crop = c.sampleBodyIds
        .map((id) => _clusterSamples[id]?.cropPath)
        .whereType<String>()
        .firstOrNull;
    return SizedBox(
      width: 156,
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('unnamed-preview-${c.id}'),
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
            if (changed == true && mounted) _load();
          },
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 68,
                  width: double.infinity,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: crop != null
                        ? CropImage(
                            path: crop,
                            fit: BoxFit.cover,
                            expandable: false,
                            placeholderIcon: Icons.accessibility_new,
                          )
                        : PoseDiagram(feature: c.centroidFeature),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  l.poseClusterUnnamedTitle(index),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge,
                ),
                Text(
                  l.categoryBodyCount(c.bodyCount),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class BodyCategoryScreen extends ConsumerStatefulWidget {
  const BodyCategoryScreen({
    super.key,
    required this.pose,
    required this.id,
    required this.name,
  });

  final bool pose;
  final int id;
  final String name;

  @override
  ConsumerState<BodyCategoryScreen> createState() => _BodyCategoryScreenState();
}

class _BodyCategoryScreenState extends ConsumerState<BodyCategoryScreen> {
  final _scroll = ScrollController();
  List<int> _allIds = const [];
  List<int> _ids = const [];
  Map<int, BodyTile> _rows = const {};
  int _cursor = 0;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_loadingMore &&
        _cursor < _allIds.length &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 800) {
      _loadNextPage();
    }
  }

  Future<void> _load() async {
    final categories = ref.read(bodyCategoriesProvider);
    final ids = widget.pose
        ? await categories.bodiesInPose(widget.id)
        : await categories.bodiesInOutfit(widget.id);
    final pageIds = ids.take(_bodiesPageSize).toList();
    final rows = await _fetchTiles(pageIds);
    if (mounted) {
      setState(() {
        _allIds = ids;
        _cursor = pageIds.length;
        _ids = pageIds.where(rows.containsKey).toList();
        _rows = rows;
      });
    }
  }

  Future<void> _loadNextPage() async {
    setState(() => _loadingMore = true);
    final nextIds = _allIds.skip(_cursor).take(_bodiesPageSize).toList();
    final rows = await _fetchTiles(nextIds);
    if (!mounted) return;
    setState(() {
      _cursor += nextIds.length;
      _rows = {..._rows, ...rows};
      _ids = [
        ..._ids,
        for (final id in nextIds)
          if (rows.containsKey(id) && !_ids.contains(id)) id,
      ];
      _loadingMore = false;
    });
  }

  Future<Map<int, BodyTile>> _fetchTiles(List<int> ids) async {
    if (ids.isEmpty) return const {};
    final db = ref.read(databaseProvider);
    return {
      for (final r
          in await db
              .customSelect(
                'SELECT id, crop_path, media_id FROM bodies WHERE hidden = 0 AND id IN (${List.filled(ids.length, '?').join(',')})',
                variables: [for (final id in ids) Variable.withInt(id)],
                readsFrom: {db.bodies},
              )
              .get())
        r.read<int>('id'): (
          id: r.read<int>('id'),
          cropPath: r.readNullable<String>('crop_path'),
          mediaId: r.readNullable<int>('media_id'),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final categories = ref.read(bodyCategoriesProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.name),
        actions: [
          IconButton(
            key: const Key('category-delete'),
            tooltip: l.categoryDelete,
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              if (widget.pose) {
                await categories.deletePose(widget.id);
              } else {
                await categories.deleteOutfit(widget.id);
              }
              if (context.mounted) Navigator.of(context).pop();
            },
          ),
        ],
      ),
      body: SelectionCollection<int>(
        name: 'category-bodies',
        partial: true,
        items: _ids,
        idOf: (id) => id,
        onCompleted: _load,
        actions: (_) => [
          CollectionAction<int>(
            id: 'remove-match',
            label: l.discoveryRemoveMatch,
            icon: Icons.remove_circle_outline,
            run: (context, ids) async {
              await ref.read(databaseProvider).transaction(() async {
                for (final id in ids) {
                  if (widget.pose) {
                    await categories.setPoseState(widget.id, id, 'rejected');
                  } else {
                    await categories.setOutfitState(widget.id, id, 'rejected');
                  }
                }
              });
              return true;
            },
          ),
          ...bodyCollectionActions(ref),
        ],
        builder: (context, selection) => GridView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(8),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 120,
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
            childAspectRatio: 0.62,
          ),
          itemCount: _ids.length,
          itemBuilder: (context, i) {
            final id = _ids[i];
            return selection.tile(
              id,
              child: InkWell(
                key: Key('category-body-$id'),
                onTap: () {
                  final media = _rows[id]?.mediaId;
                  if (media != null) context.push('${Routes.media}/$media');
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: CropImage(
                        path: _rows[id]?.cropPath,
                        expandable: false,
                        placeholderIcon: Icons.accessibility_new,
                      ),
                    ),
                    Positioned(
                      top: 4,
                      right: 4,
                      child: IconButton.filledTonal(
                        key: Key('category-remove-$id'),
                        tooltip: l.discoveryRemoveMatch,
                        icon: const Icon(Icons.remove_circle_outline),
                        onPressed: () async {
                          if (widget.pose) {
                            await categories.setPoseState(
                              widget.id,
                              id,
                              'rejected',
                            );
                          } else {
                            await categories.setOutfitState(
                              widget.id,
                              id,
                              'rejected',
                            );
                          }
                          await _load();
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
