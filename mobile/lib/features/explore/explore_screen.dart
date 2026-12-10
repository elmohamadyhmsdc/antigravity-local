import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/repositories/people_repository.dart';
import '../../data/repositories/video_actions_repository.dart';
import '../../domain/pose/group_poses.dart';
import '../../domain/pose/outfit_palette.dart';
import '../../domain/pose/pose_rules.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../ui/feedback/tonal_skeleton.dart';
import '../../ui/scaffolds/tab_root_scaffold.dart';
import '../bodies/bodies_screen.dart';
import '../bodies/equipment_screens.dart';
import '../bodies/pose_family_screen.dart';
import '../bodies/pose_visuals.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../video_actions/video_actions_screen.dart';

typedef _Preview = ({
  String key,
  String name,
  String? crop,
  int count,
  int? id,
});

const _featuredFamilies = [
  PoseFamily.standing,
  PoseFamily.sitting,
  PoseFamily.lying,
  PoseFamily.lowBending,
  PoseFamily.other,
];

final _semanticSearchCountProvider = FutureProvider.autoDispose
    .family<int, String>((ref, query) async {
      if (query.trim().isEmpty) return 0;
      final res = await ref
          .watch(poseIndexProvider)
          .queryBodies(textQuery: query, limit: 1);
      return res.total;
    });

final _previewsProvider = StreamProvider<List<_Preview>>((ref) {
  final db = ref.watch(databaseProvider);
  return db
      .customSelect(
        '''
    WITH body_families AS (
      SELECT b.id, b.crop_path,
        CASE
          WHEN EXISTS (SELECT 1 FROM body_pose_tags t WHERE t.body_id = b.id AND t.tag IN ('all_fours','ai_all_fours')) THEN 'low_bending'
          WHEN EXISTS (SELECT 1 FROM body_pose_tags t WHERE t.body_id = b.id AND t.tag IN ('lying','lying_propped','ai_lying_back','ai_lying_stomach','ai_lying_side')) THEN 'lying'
          WHEN EXISTS (SELECT 1 FROM body_pose_tags t WHERE t.body_id = b.id AND t.tag IN ('squatting','kneeling','bent','bent_forward','bent_deep','ai_kneeling','ai_squatting','ai_bending_over')) THEN 'low_bending'
          WHEN EXISTS (SELECT 1 FROM body_pose_tags t WHERE t.body_id = b.id AND t.tag IN ('sitting','sitting_reclined','ai_sitting_floor')) THEN 'sitting'
          WHEN EXISTS (SELECT 1 FROM body_pose_tags t WHERE t.body_id = b.id AND t.tag IN ('standing','standing_stride','standing_one_leg')) THEN 'standing'
          WHEN EXISTS (SELECT 1 FROM body_pose_features f WHERE f.body_id = b.id AND f.visible_mask > 0) THEN 'other'
          ELSE NULL
        END AS family
      FROM bodies b
      WHERE b.hidden = 0 AND b.kind = 'person'
    ),
    groups AS (
      SELECT MAX(b.crop_path) AS crop
      FROM bodies b JOIN media m ON m.id = b.media_id
      WHERE b.hidden = 0 AND b.kind = 'person' AND m.kind = 'photo'
      GROUP BY b.media_id HAVING COUNT(*) >= 3
    )
    SELECT 'pose' AS kind, family AS name, MAX(crop_path) AS crop,
           COUNT(*) AS count, NULL AS id
    FROM body_families
    WHERE family IS NOT NULL
    GROUP BY family
    UNION ALL SELECT 'unnamedPoses', '', NULL,
      (SELECT COUNT(*) FROM pose_auto_clusters WHERE status = 'unnamed'), NULL
    UNION ALL SELECT 'savedPose', c.name, b.crop_path,
      (SELECT COUNT(*) FROM body_pose_matches WHERE category_id = c.id AND state != 'rejected'),
      c.id FROM pose_categories c LEFT JOIN bodies b ON b.id = c.exemplar_body_id AND b.hidden = 0
    UNION ALL SELECT 'savedOutfit', c.name, b.crop_path,
      (SELECT COUNT(*) FROM body_outfit_matches WHERE category_id = c.id AND state != 'rejected'),
      c.id FROM outfit_categories c LEFT JOIN bodies b ON b.id = c.exemplar_body_id AND b.hidden = 0
    UNION ALL SELECT 'object', label, NULL, COUNT(*), MAX(media_id)
      FROM equipment_objects WHERE state != 'rejected' GROUP BY label COLLATE NOCASE
    UNION ALL SELECT 'groups', '', MAX(crop), COUNT(*), NULL FROM groups
    UNION ALL SELECT 'areas', '', MAX(b.crop_path), COUNT(*), NULL
      FROM sensitive_regions r LEFT JOIN bodies b ON b.id = r.body_id AND b.hidden = 0
      WHERE COALESCE(r.user_state, '') != 'dismissed'
    UNION ALL SELECT 'marks', '', NULL, COUNT(*), NULL FROM body_marks
    UNION ALL SELECT 'bodies', '', MAX(crop_path), COUNT(*), NULL FROM bodies
      WHERE kind = 'person' AND hidden = 0
    ''',
        readsFrom: {
          db.bodies,
          db.media,
          db.bodyPoseFeatures,
          db.poseCategories,
          db.bodyPoseMatches,
          db.outfitCategories,
          db.bodyOutfitMatches,
          db.equipmentObjects,
          db.sensitiveRegions,
          db.bodyMarks,
        },
      )
      .watch()
      .map(
        (rows) => [
          for (final row in rows)
            (
              key: row.read<String>('kind'),
              name: row.read<String>('name'),
              crop: row.readNullable<String>('crop'),
              count: row.read<int>('count'),
              id: row.readNullable<int>('id'),
            ),
        ],
      );
});

final _lineupProvider = FutureProvider<_Preview>((ref) async {
  ref.watch(
    _previewsProvider.select(
      (value) =>
          value.value?.where((row) => row.key == 'bodies').firstOrNull?.count,
    ),
  );
  final db = ref.watch(databaseProvider);
  final ids = await GroupPhotos(db).photosWith(GroupTag.lineup);
  final sample = ids.isEmpty
      ? null
      : await db
            .customSelect(
              'SELECT crop_path FROM bodies WHERE media_id = ? AND hidden = 0 '
              "AND kind = 'person' AND crop_path IS NOT NULL ORDER BY id LIMIT 1",
              variables: [Variable.withInt(ids.first)],
              readsFrom: {db.bodies},
            )
            .getSingleOrNull();
  return (
    key: GroupTag.lineup,
    name: '',
    count: ids.length,
    crop: sample?.readNullable<String>('crop_path'),
    id: ids.firstOrNull,
  );
});

final _namedActionsProvider = StreamProvider<List<VideoAction>>(
  (ref) => ref.watch(videoActionsRepositoryProvider).watchActions(),
);

class ExploreScreen extends ConsumerStatefulWidget {
  const ExploreScreen({super.key});

  @override
  ConsumerState<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends ConsumerState<ExploreScreen> {
  final _input = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final previews = ref.watch(_previewsProvider);
    final all = previews.value ?? const <_Preview>[];
    final actions =
        ref.watch(_namedActionsProvider).value ?? const <VideoAction>[];
    final done = ref.watch(scanCountsProvider).value?.done ?? 0;
    final count = {
      for (final row in all.where((row) => row.name.isEmpty))
        row.key: row.count,
    };
    final hasCollections =
        done > 0 ||
        actions.isNotEmpty ||
        all.any((row) => row.count > 0 || row.id != null);

    void open(String kind, {Map<String, String>? query}) => context.push(
      Uri(path: '${Routes.explore}/$kind', queryParameters: query).toString(),
    );

    void openSaved(_Preview item) => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BodyCategoryScreen(
          pose: item.key == 'savedPose',
          id: item.id!,
          name: item.name,
        ),
      ),
    );

    final results = <(String, String, IconData, VoidCallback)>[];
    if (_query.isNotEmpty) {
      final identities =
          ref.watch(allIdentitiesProvider).value ?? const <PersonSummary>[];
      final term = _query.toLowerCase();
      for (final identity in identities.where((p) => !p.hidden)) {
        final title = personName(l10n, identity);
        if (title.toLowerCase().contains(term)) {
          results.add((
            title,
            identity.kind == 'character'
                ? l10n.peopleCharacters
                : l10n.navPeople,
            Icons.person_outline,
            () => context.push(
              '${Routes.people}/${identity.id}',
              extra: identity,
            ),
          ));
        }
      }
      for (final item in all.where(
        (row) => row.id != null && row.name.toLowerCase().contains(term),
      )) {
        if (item.key == 'object') {
          results.add((
            item.name,
            l10n.searchEquipment,
            Icons.sports_tennis_outlined,
            () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => EquipmentPhotoScreen(mediaId: item.id!),
              ),
            ),
          ));
        } else {
          results.add((
            item.name,
            item.key == 'savedPose' ? l10n.searchPoses : l10n.searchOutfits,
            Icons.collections_outlined,
            () => openSaved(item),
          ));
        }
      }
      for (final action in actions.where(
        (a) => a.name.toLowerCase().contains(term),
      )) {
        results.add((
          action.name,
          l10n.searchActions,
          Icons.motion_photos_on_outlined,
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => VideoActionDetailScreen(actionId: action.id),
            ),
          ),
        ));
      }
      for (final tag in PoseTag.allWithAi) {
        final label = poseLabel(l10n, tag);
        if (label.toLowerCase().contains(term) ||
            tag.toLowerCase().contains(term)) {
          results.add((
            label,
            l10n.searchPoses,
            Icons.accessibility_new,
            () => context.push('${Routes.bodies}?poses=$tag'),
          ));
        }
      }
      final semanticCount =
          ref.watch(_semanticSearchCountProvider(_query)).value ?? 0;
      if (semanticCount > 0) {
        results.add((
          '${l10n.poseDimensionAiContext}: “$_query” ($semanticCount)',
          l10n.searchPoses,
          Icons.auto_awesome,
          () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => PoseFamilyScreen(
                initialSearchQuery: _query,
              ),
            ),
          ),
        ));
      }
    }

    return TabRootScaffold(
      title: Text(l10n.navSearch),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          TextField(
            key: const Key('search-bar'),
            controller: _input,
            textInputAction: TextInputAction.search,
            onChanged: (value) => setState(() => _query = value.trim()),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: l10n.searchLibraryHint,
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: l10n.clearSearch,
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _input.clear();
                        setState(() => _query = '');
                      },
                    ),
            ),
          ),
          const SizedBox(height: 18),
          if (_query.isNotEmpty)
            if (results.isEmpty)
              EmptyState(icon: Icons.search_off, title: l10n.searchNoResults)
            else
              for (final (title, subtitle, icon, onTap) in results)
                ListTile(
                  leading: Icon(icon),
                  title: Text(title),
                  subtitle: Text(subtitle),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: onTap,
                )
          else if (!previews.hasValue && previews.isLoading)
            const TonalSkeleton.grid(columns: 2, count: 4)
          else if (previews.hasError && !previews.hasValue)
            RetryState(onRetry: () => ref.invalidate(_previewsProvider))
          else if (!hasCollections)
            EmptyState(
              key: const Key('search-empty'),
              icon: Icons.image_search_outlined,
              title: l10n.searchEmpty,
              actionLabel: l10n.scanLibrary,
              onAction: () => context.push(Routes.sources),
            )
          else ...[
            Text(l10n.searchMovement, style: theme.textTheme.titleLarge),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                onPressed: () => context.push(Routes.bodies),
                child: Text(l10n.searchAllBodies(count['bodies'] ?? 0)),
              ),
            ),
            _Carousel(
              children: [
                for (final fam in _featuredFamilies)
                  _VisualTile(
                    title: poseFamilyLabel(l10n, fam.id),
                    preview: all
                        .where(
                          (row) => row.key == 'pose' && row.name == fam.id,
                        )
                        .firstOrNull,
                    fallback: PoseDiagram(
                      tag: switch (fam) {
                        PoseFamily.standing => PoseTag.standing,
                        PoseFamily.sitting => PoseTag.sitting,
                        PoseFamily.lying => PoseTag.lying,
                        PoseFamily.lowBending => PoseTag.bent,
                        PoseFamily.other => null,
                      },
                    ),
                    onTap: () => open('poses', query: {'family': fam.id}),
                  ),
                _VisualTile(
                  title: l10n.poseUnnamedTitle,
                  preview: all
                      .where((row) => row.key == 'unnamedPoses')
                      .firstOrNull,
                  fallback: const Icon(Icons.auto_awesome_outlined, size: 30),
                  onTap: () => open('poses', query: {'family': 'unnamed'}),
                ),
                _VisualTile(
                  title: l10n.searchGroupPoses,
                  preview: all.where((row) => row.key == 'groups').firstOrNull,
                  fallback: const Icon(Icons.groups_outlined, size: 30),
                  onTap: () => open('groupPoses'),
                ),
                _VisualTile(
                  title: l10n.groupTagLineup,
                  preview: ref.watch(_lineupProvider).value,
                  fallback: const Row(
                    children: [
                      Expanded(child: PoseDiagram(tag: PoseTag.standing)),
                      Expanded(child: PoseDiagram(tag: PoseTag.standing)),
                    ],
                  ),
                  onTap: () =>
                      open('groupPoses', query: {'group': GroupTag.lineup}),
                ),
                for (final row
                    in all.where((row) => row.key == 'savedPose').take(16))
                  _VisualTile(
                    title: row.name,
                    preview: row,
                    fallback: const PoseDiagram(tag: PoseTag.standing),
                    onTap: () => openSaved(row),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Text(l10n.searchOutfits, style: theme.textTheme.titleLarge),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final color in OutfitColor.values)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: ActionChip(
                        avatar: CircleAvatar(backgroundColor: _swatch(color)),
                        label: Text(outfitColorLabel(l10n, color)),
                        onPressed: () =>
                            open('outfits', query: {'color': color.name}),
                      ),
                    ),
                  TextButton(
                    onPressed: () => open('outfits'),
                    child: Text(l10n.filterAll),
                  ),
                ],
              ),
            ),
            if (all.any((row) => row.key == 'savedOutfit'))
              _Carousel(
                children: [
                  for (final row
                      in all.where((row) => row.key == 'savedOutfit').take(16))
                    _VisualTile(
                      title: row.name,
                      preview: row,
                      fallback: const Icon(Icons.checkroom_outlined, size: 30),
                      onTap: () => openSaved(row),
                    ),
                ],
              ),
            const SizedBox(height: 18),
            Text(l10n.searchRegions, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
              mainAxisExtent: 120,
              children: [
                _VisualTile(
                  title: l10n.searchAreas,
                  preview: all.where((row) => row.key == 'areas').firstOrNull,
                  fallback: const Icon(Icons.highlight_alt, size: 26),
                  onTap: () => open('areas'),
                ),
                _VisualTile(
                  title: l10n.searchMarks,
                  count: count['marks'],
                  fallback: const Icon(Icons.draw_outlined, size: 26),
                  onTap: () => open('marks'),
                ),
                _VisualTile(
                  title: l10n.searchEquipment,
                  count: all
                      .where((row) => row.key == 'object')
                      .fold<int>(0, (total, object) => total + object.count),
                  fallback: const Icon(Icons.sports_tennis_outlined, size: 26),
                  onTap: () => open('equipment'),
                ),
                _VisualTile(
                  title: l10n.searchActions,
                  count: actions.length,
                  fallback: const Icon(
                    Icons.motion_photos_on_outlined,
                    size: 26,
                  ),
                  onTap: () => open('actions'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

Color _swatch(OutfitColor color) => switch (color) {
  OutfitColor.white => Colors.white,
  OutfitColor.lightGrey => Colors.grey.shade400,
  OutfitColor.darkGrey => Colors.grey.shade700,
  OutfitColor.black => Colors.black,
  OutfitColor.red => Colors.red,
  OutfitColor.orange => Colors.orange,
  OutfitColor.yellow => Colors.amber,
  OutfitColor.green => Colors.green,
  OutfitColor.cyan => Colors.cyan,
  OutfitColor.blue => Colors.blue,
  OutfitColor.purple => Colors.purple,
  OutfitColor.pink => Colors.pink,
};

class _Carousel extends StatelessWidget {
  const _Carousel({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 156,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: children.length,
      itemBuilder: (context, index) =>
          SizedBox(width: 124, child: children[index]),
      separatorBuilder: (context, index) => const SizedBox(width: 8),
    ),
  );
}

class _VisualTile extends StatelessWidget {
  const _VisualTile({
    required this.title,
    required this.fallback,
    required this.onTap,
    this.preview,
    this.count,
  });

  final String title;
  final Widget fallback;
  final VoidCallback onTap;
  final _Preview? preview;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final crop = preview?.crop;
    final captionColor = crop == null
        ? theme.colorScheme.onSurface
        : Colors.white;
    final amount = count ?? preview?.count;
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (crop != null) ...[
              CropImage(path: crop, expandable: false),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xF0090A0E)],
                  ),
                ),
              ),
            ] else
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
                child: Center(child: fallback),
              ),
            PositionedDirectional(
              start: 10,
              end: 10,
              bottom: 8,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: captionColor,
                      ),
                    ),
                  ),
                  if (amount != null && amount > 0)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 4),
                      child: Text(
                        '$amount',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: captionColor,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
