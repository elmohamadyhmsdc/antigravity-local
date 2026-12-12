import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/grouping/person_collector_service.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/image_preview.dart';
import 'person_detail_screen.dart';

/// Intra-person Purity Split screen: isolates coherent intruder groups and
/// outliers from a person's core identity with 1-tap Split / Reject / Keep.
class PuritySplitScreen extends ConsumerStatefulWidget {
  const PuritySplitScreen({super.key, required this.personId});

  final int personId;

  @override
  ConsumerState<PuritySplitScreen> createState() => _PuritySplitScreenState();
}

class _PuritySplitScreenState extends ConsumerState<PuritySplitScreen> {
  PurityReport? _report;
  Object? _error;
  bool _loading = true;
  bool _busy = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final version = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final report = await ref
          .read(personCollectorServiceProvider)
          .analyzePurity(widget.personId);
      if (!mounted || version != _generation) return;
      setState(() {
        _report = report;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || version != _generation) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _applyAction(
    List<int> faceIds,
    PurityAction action,
    String personKind,
  ) async {
    if (faceIds.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(personCollectorServiceProvider)
          .applyPurityAction(
            personId: widget.personId,
            faceIds: faceIds,
            action: action,
            peopleRepo: peopleRepositoryFor(ref, personKind),
          );
      if (!mounted) return;
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<List<_PurityFaceItem>> _loadFacesForPicker(List<int> faceIds) async {
    if (faceIds.isEmpty) return const [];
    final db = ref.read(databaseProvider);
    final byId = <int, _PurityFaceItem>{};
    for (var i = 0; i < faceIds.length; i += 400) {
      final chunk = faceIds.sublist(
        i,
        i + 400 > faceIds.length ? faceIds.length : i + 400,
      );
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await db
          .customSelect(
            '''
            SELECT f.id, f.media_id, f.crop_path, f.timestamp_ms,
                   m.kind AS media_kind
            FROM faces f
            LEFT JOIN media m ON m.id = f.media_id
            WHERE f.id IN ($marks)
            ''',
            variables: [for (final id in chunk) Variable.withInt(id)],
            readsFrom: {db.faces, db.media},
          )
          .get();
      for (final r in rows) {
        final id = r.read<int>('id');
        byId[id] = _PurityFaceItem(
          faceId: id,
          mediaId: r.readNullable<int>('media_id'),
          cropPath: r.readNullable<String>('crop_path'),
          isVideo: r.readNullable<String>('media_kind') == 'video',
          timestampMs: r.readNullable<int>('timestamp_ms'),
        );
      }
    }
    return [
      for (final id in faceIds)
        if (byId[id] != null) byId[id]!,
    ];
  }

  Future<void> _inspectFace(_PurityFaceItem face) async {
    ImagePreviewSource? source;
    if (face.mediaId != null) {
      final db = ref.read(databaseProvider);
      final rows = await db
          .customSelect(
            'SELECT asset_id FROM media WHERE id = ?',
            variables: [Variable.withInt(face.mediaId!)],
          )
          .get();
      if (rows.isNotEmpty) {
        source = ImagePreviewSource.asset(
          rows.first.read<String>('asset_id'),
          video: face.isVideo,
          timestampMs: face.timestampMs ?? 0,
        );
      }
    }
    source ??= face.cropPath != null
        ? ImagePreviewSource.crop(face.cropPath)
        : null;
    if (source == null || !mounted) return;
    await openImagePreview(context, source);
  }

  Future<void> _openFacePicker({
    required String title,
    required List<int> faceIds,
    required String personKind,
    required bool allowSplit,
  }) async {
    if (faceIds.isEmpty || _busy) return;
    final choice =
        await showModalBottomSheet<({List<int> faceIds, PurityAction action})>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: true,
          builder: (_) => _PurityPickFacesSheet(
            title: title,
            allowSplit: allowSplit,
            loadFaces: () => _loadFacesForPicker(faceIds),
            onInspectFace: _inspectFace,
          ),
        );
    if (!mounted || choice == null || choice.faceIds.isEmpty) return;
    await _applyAction(choice.faceIds, choice.action, personKind);
  }

  Future<void> _cleanAllMixups(PurityReport report, String personKind) async {
    if (report.intruders.isEmpty || _busy) return;
    setState(() => _busy = true);
    final collector = ref.read(personCollectorServiceProvider);
    final repo = peopleRepositoryFor(ref, personKind);
    try {
      for (final group in report.intruders) {
        await collector.applyPurityAction(
          personId: widget.personId,
          faceIds: group.faceIds,
          action: PurityAction.splitToNewPerson,
          peopleRepo: repo,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) {
        await _load();
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final person = ref.watch(personProvider(widget.personId)).value;
    final report = _report;
    final personKind = report?.personKind ?? person?.kind ?? 'person';

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.puritySplitTitle),
        actions: [
          IconButton(
            key: const Key('purity-refresh'),
            tooltip: l10n.retry,
            onPressed: _busy || _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const LoadingBox()
          : _error != null || report == null
          ? RetryState(onRetry: _load)
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  key: const Key('purity-core-card'),
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.verified_user_outlined,
                              color: scheme.primary,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                person == null
                                    ? l10n.purityCoreTitle
                                    : '${l10n.purityCoreTitle} · ${personName(l10n, person)}',
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.purityCoreStats(
                            report.core.faceIds.length,
                            report.core.confirmedCount,
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (report.core.sampleCropPaths.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _FaceStrip(paths: report.core.sampleCropPaths),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (report.isClean)
                  EmptyState(
                    key: const Key('purity-clean-state'),
                    icon: Icons.check_circle_outline,
                    title: l10n.purityCleanTitle,
                    body: l10n.purityCleanBody,
                  )
                else ...[
                  if (report.intruders.length > 1) ...[
                    FilledButton.icon(
                      key: const Key('purity-clean-all-btn'),
                      onPressed: _busy
                          ? null
                          : () => _cleanAllMixups(report, personKind),
                      icon: const Icon(Icons.cleaning_services_outlined),
                      label: Text(l10n.purityCleanAll),
                    ),
                    const SizedBox(height: 12),
                  ],
                  for (var i = 0; i < report.intruders.length; i++)
                    _IntruderGroupCard(
                      index: i,
                      cluster: report.intruders[i],
                      busy: _busy,
                      onPickPhotos: () => _openFacePicker(
                        title: l10n.purityMixupGroup,
                        faceIds: report.intruders[i].faceIds,
                        personKind: personKind,
                        allowSplit: true,
                      ),
                      onSplit: () => _applyAction(
                        report.intruders[i].faceIds,
                        PurityAction.splitToNewPerson,
                        personKind,
                      ),
                      onReject: () => _applyAction(
                        report.intruders[i].faceIds,
                        PurityAction.rejectAndUnassign,
                        personKind,
                      ),
                      onKeep: () => _applyAction(
                        report.intruders[i].faceIds,
                        PurityAction.confirmAsCore,
                        personKind,
                      ),
                    ),
                  if (report.outlierFaceIds.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Card(
                      key: const Key('purity-outliers-section'),
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.purityOutliersTitle(
                                report.outlierFaceIds.length,
                              ),
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.purityOutliersHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 10),
                            _FaceStrip(
                              paths: [
                                for (final id in report.outlierFaceIds)
                                  if (report.outlierCropPaths[id] != null)
                                    report.outlierCropPaths[id]!,
                              ],
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  key: const Key('purity-outliers-pick'),
                                  onPressed: _busy
                                      ? null
                                      : () => _openFacePicker(
                                          title: l10n.purityOutliersTitle(
                                            report.outlierFaceIds.length,
                                          ),
                                          faceIds: report.outlierFaceIds,
                                          personKind: personKind,
                                          allowSplit: true,
                                        ),
                                  icon: const Icon(
                                    Icons.photo_library_outlined,
                                    size: 16,
                                  ),
                                  label: Text(l10n.mergeRadarPickPhotos),
                                ),
                                OutlinedButton(
                                  key: const Key('purity-outliers-reject'),
                                  onPressed: _busy
                                      ? null
                                      : () => _applyAction(
                                          report.outlierFaceIds,
                                          PurityAction.rejectAndUnassign,
                                          personKind,
                                        ),
                                  child: Text(l10n.purityNotThisPerson),
                                ),
                                TextButton(
                                  key: const Key('purity-outliers-keep'),
                                  onPressed: _busy
                                      ? null
                                      : () => _applyAction(
                                          report.outlierFaceIds,
                                          PurityAction.confirmAsCore,
                                          personKind,
                                        ),
                                  child: Text(l10n.purityKeep),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ],
            ),
    );
  }
}

class _IntruderGroupCard extends StatelessWidget {
  const _IntruderGroupCard({
    required this.index,
    required this.cluster,
    required this.busy,
    required this.onPickPhotos,
    required this.onSplit,
    required this.onReject,
    required this.onKeep,
  });

  final int index;
  final PurityCluster cluster;
  final bool busy;
  final VoidCallback onPickPhotos;
  final VoidCallback onSplit;
  final VoidCallback onReject;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final percent = (cluster.meanSimToCore.clamp(0.0, 1.0) * 100).round();

    return Card(
      key: Key('purity-intruder-$index'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.purityMixupGroup,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 2),
            Text(
              l10n.purityGroupStats(cluster.faceIds.length, percent),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (cluster.sampleCropPaths.isNotEmpty) ...[
              const SizedBox(height: 10),
              _FaceStrip(paths: cluster.sampleCropPaths),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: Key('purity-pick-$index'),
                  onPressed: busy ? null : onPickPhotos,
                  icon: const Icon(Icons.photo_library_outlined, size: 16),
                  label: Text(l10n.mergeRadarPickPhotos),
                ),
                FilledButton.tonalIcon(
                  key: Key('purity-split-$index'),
                  onPressed: busy ? null : onSplit,
                  icon: const Icon(Icons.call_split, size: 18),
                  label: Text(l10n.puritySplitToNew),
                ),
                OutlinedButton(
                  key: Key('purity-reject-$index'),
                  onPressed: busy ? null : onReject,
                  child: Text(l10n.purityNotThisPerson),
                ),
                TextButton(
                  key: Key('purity-keep-$index'),
                  onPressed: busy ? null : onKeep,
                  child: Text(l10n.purityKeep),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PurityFaceItem {
  const _PurityFaceItem({
    required this.faceId,
    required this.mediaId,
    required this.cropPath,
    this.isVideo = false,
    this.timestampMs,
  });

  final int faceId;
  final int? mediaId;
  final String? cropPath;
  final bool isVideo;
  final int? timestampMs;
}

class _PurityPickFacesSheet extends StatefulWidget {
  const _PurityPickFacesSheet({
    required this.title,
    required this.allowSplit,
    required this.loadFaces,
    required this.onInspectFace,
  });

  final String title;
  final bool allowSplit;
  final Future<List<_PurityFaceItem>> Function() loadFaces;
  final Future<void> Function(_PurityFaceItem face) onInspectFace;

  @override
  State<_PurityPickFacesSheet> createState() => _PurityPickFacesSheetState();
}

class _PurityPickFacesSheetState extends State<_PurityPickFacesSheet> {
  List<_PurityFaceItem>? _faces;
  Object? _error;
  final Set<int> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final faces = await widget.loadFaces();
      if (!mounted) return;
      setState(() {
        _faces = faces;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  void _finish(PurityAction action) {
    if (_selected.isEmpty) return;
    Navigator.of(context).pop((faceIds: _selected.toList(), action: action));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final faces = _faces;

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      expand: false,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${l10n.mergeRadarPickPhotos} · ${widget.title}',
                  style: theme.textTheme.titleMedium,
                ),
                if (faces != null && faces.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        key: const Key('purity-pick-select-all'),
                        label: Text(l10n.selectAll),
                        onPressed: () => setState(() {
                          _selected
                            ..clear()
                            ..addAll(faces.map((f) => f.faceId));
                        }),
                      ),
                      if (_selected.isNotEmpty)
                        ActionChip(
                          key: const Key('purity-pick-clear'),
                          label: Text(l10n.collectClearSelection),
                          onPressed: () => setState(_selected.clear),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('$_error'),
                          const SizedBox(height: 8),
                          FilledButton.tonal(
                            onPressed: _load,
                            child: Text(l10n.retry),
                          ),
                        ],
                      ),
                    ),
                  )
                : faces == null
                ? const Center(child: CircularProgressIndicator())
                : faces.isEmpty
                ? Center(child: Text(l10n.mergeRadarNoFaces))
                : GridView.builder(
                    controller: scrollController,
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                          childAspectRatio: 0.85,
                        ),
                    itemCount: faces.length,
                    itemBuilder: (context, index) {
                      final face = faces[index];
                      final isSelected = _selected.contains(face.faceId);
                      return InkWell(
                        key: Key('purity-face-${face.faceId}'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() {
                          if (!_selected.remove(face.faceId)) {
                            _selected.add(face.faceId);
                          }
                        }),
                        onLongPress: () => widget.onInspectFace(face),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? scheme.primary
                                  : scheme.outlineVariant,
                              width: isSelected ? 2.5 : 1,
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                CropImage(
                                  path: face.cropPath,
                                  expandable: false,
                                ),
                                if (isSelected)
                                  Container(
                                    color: scheme.primary.withValues(
                                      alpha: 0.22,
                                    ),
                                  ),
                                Positioned(
                                  top: 6,
                                  left: 6,
                                  child: Icon(
                                    isSelected
                                        ? Icons.check_circle
                                        : Icons.radio_button_unchecked,
                                    size: 22,
                                    color: isSelected
                                        ? scheme.primary
                                        : Colors.white.withValues(alpha: 0.9),
                                    shadows: const [
                                      Shadow(
                                        blurRadius: 4,
                                        color: Colors.black54,
                                      ),
                                    ],
                                  ),
                                ),
                                Positioned(
                                  top: 2,
                                  right: 2,
                                  child: Material(
                                    color: Colors.black45,
                                    shape: const CircleBorder(),
                                    child: InkWell(
                                      key: Key(
                                        'purity-face-inspect-${face.faceId}',
                                      ),
                                      customBorder: const CircleBorder(),
                                      onTap: () => widget.onInspectFace(face),
                                      child: const Padding(
                                        padding: EdgeInsets.all(5),
                                        child: Icon(
                                          Icons.open_in_full,
                                          size: 14,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.allowSplit)
                    FilledButton.tonalIcon(
                      key: const Key('purity-pick-split'),
                      onPressed: _selected.isEmpty
                          ? null
                          : () => _finish(PurityAction.splitToNewPerson),
                      icon: const Icon(Icons.call_split, size: 18),
                      label: Text(
                        '${l10n.puritySplitToNew} (${_selected.length})',
                      ),
                    ),
                  OutlinedButton(
                    key: const Key('purity-pick-reject'),
                    onPressed: _selected.isEmpty
                        ? null
                        : () => _finish(PurityAction.rejectAndUnassign),
                    child: Text(
                      '${l10n.purityNotThisPerson} (${_selected.length})',
                    ),
                  ),
                  TextButton(
                    key: const Key('purity-pick-keep'),
                    onPressed: _selected.isEmpty
                        ? null
                        : () => _finish(PurityAction.confirmAsCore),
                    child: Text('${l10n.purityKeep} (${_selected.length})'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FaceStrip extends StatelessWidget {
  const _FaceStrip({required this.paths});

  final List<String> paths;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: paths.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) => ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 56,
            height: 56,
            child: CropImage(path: paths[index], expandable: false),
          ),
        ),
      ),
    );
  }
}
