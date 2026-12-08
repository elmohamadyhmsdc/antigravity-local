import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_visual_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../review/review_media_viewer.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../../ui/feedback/tonal_skeleton.dart';
import '../shared/person_picker.dart';
import 'action_sheet.dart';
import 'people_actions.dart';

/// A person's faces (or the unsorted ones when `personId` is null) - S09, the face picker.
final facesProvider = StreamProvider.autoDispose.family<List<FaceItem>, int?>(
  (ref, personId) => ref.watch(peopleRepositoryProvider).watchFaces(personId),
);

/// The faces of one kind that belong to nobody yet.
final unsortedFacesProvider = StreamProvider.autoDispose
    .family<List<FaceItem>, String>(
      (ref, kind) => ref
          .watch(
            kind == 'character'
                ? characterPeopleRepositoryProvider
                : peopleRepositoryProvider,
          )
          .watchFaces(null),
    );

/// Tap a face to open its photo; long-press (or tap once something is selected) to select faces and
/// assign, move, reject, delete them or make one the person's cover.
class FaceGrid extends ConsumerStatefulWidget {
  const FaceGrid({
    super.key,
    required this.personId,
    this.kind = 'person',
    this.reviewPhotos = false,
  });

  final int? personId;

  /// 'person' or 'character': which unsorted pool and which people the faces can be assigned to.
  final String kind;
  final bool reviewPhotos;

  @override
  ConsumerState<FaceGrid> createState() => _FaceGridState();
}

class _FaceGridState extends ConsumerState<FaceGrid> {
  final _selected = <int>{};
  var _selectMode = false;
  var _hidden = false;

  Future<void> _menu(List<FaceItem> faces, {BuildContext? surface}) async {
    final context = surface ?? this.context;
    final l = AppLocalizations.of(context);
    final action = await showPeopleActionSheet(
      context,
      title: l.selectedCount(faces.length),
      cropPath: faces.length == 1 ? faces.single.cropPath : null,
      actions: faceMenuActions(faces),
    );
    if (action == null || !mounted || !context.mounted) return;
    if (action == 'select') {
      setState(() {
        _selectMode = true;
        _selected.addAll(faces.map((f) => f.id));
      });
      return;
    }
    await runFaceAction(context, ref, faces, action);
    if (mounted) _clearSelection();
  }

  Future<void> _review(List<FaceItem> faces, {bool batch = false}) async {
    if (faces.isEmpty) return;
    final l = AppLocalizations.of(context);
    final repo = peopleRepositoryFor(ref, widget.kind);
    final database = ref.read(databaseProvider);
    final messenger = ScaffoldMessenger.of(context);
    final selection = {for (final face in faces) ('f', face.id)};
    final saved = await openReviewMedia(
      context,
      [for (final face in faces) ReviewTarget('f', face.id)],
      title: l.unsortedCardTitle,
      compareInitially: batch,
      selectedTargets: selection,
      onSelectionChanged: batch
          ? (keys, include) {
              if (!mounted) return;
              setState(() {
                if (include) {
                  selection.addAll(keys);
                  _selected.addAll(keys.map((key) => key.$2));
                } else {
                  selection.removeAll(keys);
                  _selected.removeAll(keys.map((key) => key.$2));
                }
              });
            }
          : null,
      decisions: ReviewViewerDecisions(
        acceptLabel: l.assignTo,
        rejectLabel: l.peopleAction('more'),
        isEnabled: (_) => selection.isNotEmpty,
        prepare: (viewer, assign) async {
          if (!assign) {
            await _menu([
              for (final face in faces)
                if (selection.contains(('f', face.id))) face,
            ], surface: viewer);
            return null;
          }
          final ids = [for (final key in selection) key.$2];
          final choice = await pickPerson(
            viewer,
            title: l.assignFacesTitle(ids.length),
            kind: widget.kind,
          );
          if (choice == null) return null;
          return () async {
            final moved = await database.transaction(() async {
              final eligible = [
                for (final face in await repo.facesByIds(ids))
                  if (face.personId == null && face.kind == widget.kind)
                    face.id,
              ];
              if (eligible.isEmpty) return 0;
              if (choice.isNew) {
                await repo.createPerson(
                  name: choice.newName,
                  faceIds: eligible,
                );
              } else {
                await repo.assignFaces(eligible, choice.personId!);
              }
              return eligible.length;
            });
            if (messenger.mounted) {
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    moved == 0 ? l.quickSuggestionChanged : l.facesMoved(moved),
                  ),
                ),
              );
            }
            return moved > 0;
          };
        },
      ),
    );
    if (saved == true && mounted) _clearSelection();
  }

  bool get _selecting => _selectMode || _selected.isNotEmpty;

  void _clearSelection() => setState(() {
    _selected.clear();
    _selectMode = false;
  });

  void _toggle(int id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final source = widget.personId == null
        ? unsortedFacesProvider(widget.kind)
        : facesProvider(widget.personId);
    final faces = ref.watch(source);
    return faces.when(
      loading: () => const TonalSkeleton.avatarGrid(),
      error: (_, _) => RetryState(onRetry: () => ref.invalidate(source)),
      data: (all) {
        final items = all.where((f) => f.hidden == _hidden).toList();
        // faces that left (assigned elsewhere, deleted) drop out of the selection
        final ids = {for (final f in items) f.id};
        _selected.removeWhere((id) => !ids.contains(id));
        if (all.isEmpty) {
          return EmptyState(
            icon: Icons.face_retouching_off,
            title: widget.personId == null
                ? l10n.noUnsortedFaces
                : l10n.noFacesYet,
          );
        }
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Wrap(
                spacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilterChip(
                    key: const Key('faces-hidden'),
                    label: Text(l10n.peopleAction('hidden')),
                    selected: _hidden,
                    onSelected: (v) => setState(() {
                      _hidden = v;
                      _selected.clear();
                    }),
                  ),
                  TextButton.icon(
                    key: const Key('face-selection-mode'),
                    onPressed: _selecting
                        ? _clearSelection
                        : () => setState(() => _selectMode = true),
                    icon: Icon(_selecting ? Icons.close : Icons.checklist),
                    label: Text(
                      _selecting ? l10n.clearSelection : l10n.selectFaces,
                    ),
                  ),
                  if (_selectMode && _selected.isEmpty)
                    TextButton(
                      onPressed: () => setState(() => _selected.addAll(ids)),
                      child: Text(l10n.selectAll),
                    ),
                  if (_selecting)
                    TextButton(
                      key: const Key('face-selection-invert'),
                      onPressed: () => setState(() {
                        final next = ids.difference(_selected);
                        _selected
                          ..clear()
                          ..addAll(next);
                      }),
                      child: Text(l10n.peopleAction('invert')),
                    ),
                ],
              ),
            ),
            Expanded(
              child: items.isEmpty
                  ? Center(child: Text(l10n.peopleAction('noResults')))
                  : GridView.builder(
                      key: const Key('face-grid'),
                      padding: const EdgeInsets.all(4),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 110,
                            mainAxisSpacing: 4,
                            crossAxisSpacing: 4,
                          ),
                      itemCount: items.length,
                      itemBuilder: (context, i) => _FaceTile(
                        face: items[i],
                        reviewPhoto: widget.reviewPhotos,
                        selected: _selected.contains(items[i].id),
                        selecting: _selecting,
                        onToggle: () => _toggle(items[i].id),
                        onMenu: () => _menu([items[i]]),
                        onOpen: () => widget.reviewPhotos
                            ? _review([items[i]])
                            : runFaceAction(context, ref, [
                                items[i],
                              ], 'original'),
                      ),
                    ),
            ),
            if (_selected.isNotEmpty)
              _SelectionBar(
                count: _selected.length,
                inPerson: widget.personId != null,
                canSetCover: widget.personId != null && _selected.length == 1,
                onSelectAll: () => setState(() => _selected.addAll(ids)),
                onClear: _clearSelection,
                onAssign: () => _assign(context),
                onReject: () => _reject(context),
                onDelete: () => _delete(context),
                onCover: () => _cover(context),
                onCompare: widget.reviewPhotos && _selected.length > 1
                    ? () => _review(
                        items
                            .where((face) => _selected.contains(face.id))
                            .toList(),
                        batch: true,
                      )
                    : null,
                onMore: () => _menu(
                  items.where((f) => _selected.contains(f.id)).toList(),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _assign(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final repo = peopleRepositoryFor(ref, widget.kind);
    final choice = await pickPerson(
      context,
      excludePersonId: widget.personId,
      title: l10n.assignFacesTitle(_selected.length),
      kind: widget.kind,
    );
    if (choice == null || !mounted) return;
    final ids = _selected.toList();
    final target = await resolveChoice(
      ref,
      choice,
      faceIds: ids,
      kind: widget.kind,
    );
    if (!choice.isNew) await repo.assignFaces(ids, target);
    if (!mounted) return;
    _clearSelection();
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.facesMoved(ids.length))),
    );
  }

  Future<void> _reject(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ids = _selected.toList();
    await ref
        .read(peopleRepositoryProvider)
        .rejectFaces(ids, fromPersonId: widget.personId);
    if (!mounted) return;
    _clearSelection();
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.facesRejected(ids.length))),
    );
  }

  Future<void> _delete(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final ok = await confirm(
      context,
      title: l10n.deleteFacesTitle(_selected.length),
      body: l10n.deleteFacesBody,
      confirmLabel: l10n.delete,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(peopleRepositoryProvider).deleteFaces(_selected.toList());
    if (mounted) _clearSelection();
  }

  Future<void> _cover(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await ref
        .read(peopleRepositoryProvider)
        .setAvatar(widget.personId!, _selected.single);
    if (!mounted) return;
    _clearSelection();
    messenger.showSnackBar(SnackBar(content: Text(l10n.coverChanged)));
  }
}

class _FaceTile extends StatelessWidget {
  const _FaceTile({
    required this.face,
    required this.reviewPhoto,
    required this.selected,
    required this.selecting,
    required this.onToggle,
    required this.onOpen,
    required this.onMenu,
  });

  final FaceItem face;
  final bool reviewPhoto;
  final bool selected;
  final bool selecting;
  final VoidCallback onToggle;
  final VoidCallback onOpen;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      key: Key('face-${face.id}'),
      onTap: selecting ? onToggle : onOpen,
      onLongPress: selecting ? onToggle : onMenu,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CropImage(path: face.cropPath, expandable: !reviewPhoto),
            if (selected)
              ColoredBox(color: scheme.primary.withValues(alpha: 0.35)),
            if (selecting)
              Positioned(
                top: 4,
                right: 4,
                child: Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: selected ? scheme.onPrimary : Colors.white70,
                  size: 22,
                ),
              ),
            if (!selecting && !reviewPhoto)
              Positioned(
                bottom: 0,
                right: 0,
                child: Tooltip(
                  message: AppLocalizations.of(context).peopleAction('more'),
                  triggerMode: TooltipTriggerMode.manual,
                  child: GestureDetector(
                    onLongPress: onMenu,
                    child: IconButton(
                      key: Key('face-menu-${face.id}'),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black54,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.more_horiz, size: 18),
                      onPressed: onMenu,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.inPerson,
    required this.canSetCover,
    required this.onSelectAll,
    required this.onClear,
    required this.onAssign,
    required this.onReject,
    required this.onDelete,
    required this.onCover,
    required this.onMore,
    this.onCompare,
  });

  final int count;
  final bool inPerson;
  final bool canSetCover;
  final VoidCallback onSelectAll;
  final VoidCallback onClear;
  final VoidCallback onAssign;
  final VoidCallback onReject;
  final VoidCallback onDelete;
  final VoidCallback onCover;
  final VoidCallback onMore;
  final VoidCallback? onCompare;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                key: const Key('selection-clear'),
                tooltip: l10n.clearSelection,
                icon: const Icon(Icons.close),
                onPressed: onClear,
              ),
              Text(
                l10n.selectedCount(count),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              TextButton(onPressed: onSelectAll, child: Text(l10n.selectAll)),
              IconButton(
                key: const Key('selection-assign'),
                tooltip: l10n.assignTo,
                icon: const Icon(Icons.drive_file_move_outline),
                onPressed: onAssign,
              ),
              if (onCompare != null)
                IconButton(
                  key: const Key('selection-compare'),
                  tooltip: l10n.compare,
                  icon: const Icon(Icons.compare_outlined),
                  onPressed: onCompare,
                ),
              if (inPerson)
                IconButton(
                  key: const Key('selection-reject'),
                  tooltip: l10n.notThisPerson,
                  icon: const Icon(Icons.person_off_outlined),
                  onPressed: onReject,
                ),
              if (canSetCover)
                IconButton(
                  key: const Key('selection-cover'),
                  tooltip: l10n.setAsCover,
                  icon: const Icon(Icons.account_circle_outlined),
                  onPressed: onCover,
                ),
              IconButton(
                key: const Key('selection-delete'),
                tooltip: l10n.delete,
                icon: const Icon(Icons.delete_outline),
                onPressed: onDelete,
              ),
              IconButton(
                key: const Key('selection-more'),
                tooltip: l10n.peopleAction('more'),
                onPressed: onMore,
                icon: const Icon(Icons.more_horiz),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
