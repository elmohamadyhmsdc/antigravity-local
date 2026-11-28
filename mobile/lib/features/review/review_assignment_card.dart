import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_repository.dart';
import '../../data/repositories/review_visual_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../shared/crop_image.dart';
import 'review_action_scope.dart';
import 'review_case_card.dart';
import 'review_media_viewer.dart';
import 'review_photo_tile.dart';

class ReviewAssignmentCard extends ConsumerStatefulWidget {
  const ReviewAssignmentCard({super.key, required this.batch});

  final ReviewDoubtfulItem batch;

  @override
  ConsumerState<ReviewAssignmentCard> createState() =>
      _ReviewAssignmentCardState();
}

class _ReviewAssignmentCardState extends ConsumerState<ReviewAssignmentCard>
    with AutomaticKeepAliveClientMixin<ReviewAssignmentCard> {
  final _out = <int>{};

  @override
  bool get wantKeepAlive => _out.isNotEmpty;

  void _include(Iterable<int> ids, bool include) {
    if (!mounted) return;
    setState(() {
      if (include) {
        _out.removeAll(ids);
      } else {
        _out.addAll(ids);
      }
    });
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l = AppLocalizations.of(context);
    final batch = widget.batch;
    final person = batch.person;
    final repo = reviewRepositoryFor(ref, person.kind);
    final database = ref.read(databaseProvider);
    final total = batch.faces.length;
    final title = l.quickCheckPerson(personName(l, person));
    final selected = {
      for (final face in batch.faces)
        if (!_out.contains(face.faceId)) face.faceId,
    };
    bool hasSelection() =>
        batch.faces.any((face) => !_out.contains(face.faceId));
    Future<bool> decide(bool keep) async {
      final ids = {for (final face in batch.faces) face.faceId};
      final kept = ids.difference(_out);
      await database.transaction(() async {
        if (keep) {
          await repo.confirmDoubtful(kept, person.id);
          await repo.removeDoubtful(ids.intersection(_out), person.id);
        } else {
          await repo.removeDoubtful(kept, person.id);
        }
      });
      return true;
    }

    final suggestions = {
      for (final person
          in batch.faces
              .map((face) => face.suggested)
              .whereType<PersonSummary>())
        person.id: person,
    };
    final moves = batch.faces.where((face) => face.suggested != null).length;
    final messenger = ScaffoldMessenger.of(context);
    final more = <ReviewViewerAction>[
      for (final suggestion in suggestions.values)
        (
          label: l.reviewMoveToPerson(personName(l, suggestion)),
          save: () async {
            final moved = await repo.moveSuggestedFaces(
              faceIds: [
                for (final face in batch.faces)
                  if (face.suggested?.id == suggestion.id &&
                      (_out.isEmpty || _out.contains(face.faceId)))
                    face.faceId,
              ],
              fromPersonId: person.id,
              toPersonId: suggestion.id,
            );
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  moved == 0
                      ? l.quickSuggestionChanged
                      : l.quickMovedTo(personName(l, suggestion), moved),
                ),
              ),
            );
            return moved > 0;
          },
        ),
    ];
    void open([int index = 0]) {
      final faces = {for (final face in batch.faces) face.faceId: face};
      openReviewMedia(
        context,
        [for (final face in batch.faces) ReviewTarget('f', face.faceId)],
        initialTarget: index,
        title: title,
        reference: person,
        compareInitially: true,
        evidence: (target) => switch (faces[target.id]?.suggested) {
          final suggested? => l.reviewSuggestedPerson(personName(l, suggested)),
          null => null,
        },
        selectedTargets: {for (final id in selected) ('f', id)},
        onSelectionChanged: (keys, include) =>
            _include(keys.map((key) => key.$2), include),
        decisions: ReviewViewerDecisions(
          acceptLabel: l.reviewApplySelection,
          rejectLabel: l.reviewRemoveSelected,
          selectionSummary: (count) =>
              l.reviewAssignmentOutcome(count, total - count),
          isEnabled: (keep) => keep || hasSelection(),
          save: decide,
          more: more,
        ),
      );
    }

    return ReviewCaseCard(
      heading: ReviewCaseHeading(
        title: title,
        subtitle: l.reviewAssignmentOutcome(
          selected.length,
          total - selected.length,
        ),
        trailing: more.isEmpty
            ? null
            : PopupMenuButton<int>(
                tooltip: l.peopleAction('more'),
                onSelected: (index) => ReviewActionScope.run(context, () async {
                  await more[index].save();
                }),
                itemBuilder: (_) => [
                  for (final (index, action) in more.indexed)
                    PopupMenuItem(value: index, child: Text(action.label)),
                ],
              ),
      ),
      evidence: ReviewEvidenceStrip(
        label: moves == 0 ? null : l.reviewSuggestedMovesCount(moves),
        reference: ReviewEvidenceTile(
          title: l.reviewKnownFaceLabel,
          subtitle: l.compare,
          cropPath: person.avatarCropPath,
          onTap: open,
        ),
        itemCount: total,
        itemBuilder: (context, index) {
          final face = batch.faces[index];
          return ReviewPhotoTile(
            photoKey: Key('doubtful-view-${face.faceId}'),
            selectionKey: Key('doubtful-select-${face.faceId}'),
            cropPath: face.cropPath,
            selected: selected.contains(face.faceId),
            caption: switch (face.suggested) {
              final suggested? => l.reviewMoveToPerson(
                personName(l, suggested),
              ),
              null => null,
            },
            onOpen: () => open(index),
            onSelect: () => _include([face.faceId], _out.contains(face.faceId)),
          );
        },
      ),
      actions: ReviewCaseActions(
        primary: FilledButton(
          key: Key('doubtful-confirm-${person.id}'),
          onPressed: () => ReviewActionScope.run(context, () async {
            await decide(true);
          }),
          child: Text(
            selected.length == total
                ? l.reviewKeepSelected
                : l.reviewApplySelection,
          ),
        ),
        secondary: OutlinedButton(
          key: Key('doubtful-remove-${person.id}'),
          onPressed: selected.isEmpty
              ? null
              : () => ReviewActionScope.run(context, () async {
                  await decide(false);
                }),
          child: Text(l.reviewRemoveSelected),
        ),
      ),
    );
  }
}
