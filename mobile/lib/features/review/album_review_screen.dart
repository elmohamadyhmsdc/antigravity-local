import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_questions.dart';
import '../../data/repositories/review_repository.dart';
import '../../data/repositories/review_visual_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../people/person_detail_screen.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/screen_layout.dart';
import 'highlighted_photo.dart';
import 'review_action_scope.dart';
import 'review_media_viewer.dart';
import 'review_words.dart';

/// How many suggestions wait inside one person's album (faces by likeness, bodies by outfit).
int albumReviewCount(WidgetRef ref, int personId, [String kind = 'person']) {
  final faces = ref.watch(personMatchesProvider(personId)).value?.length ?? 0;
  final bodies =
      (ref.watch(personBodyLinksProvider(personId)).value ??
              const <ReviewBodyLinkItem>[])
          .where((l) => l.person.id == personId)
          .length;
  return faces + bodies;
}

Future<void> openAlbumReview(BuildContext context, PersonSummary person) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AlbumReviewScreen(person: person)),
    );

/// Review suggested appearances against the person's cover.
class AlbumReviewScreen extends ConsumerStatefulWidget {
  const AlbumReviewScreen({super.key, required this.person});

  final PersonSummary person;

  @override
  ConsumerState<AlbumReviewScreen> createState() => _AlbumReviewScreenState();
}

class _AlbumReviewScreenState extends ConsumerState<AlbumReviewScreen> {
  final _selected = <(String, int)>{};
  List<ReviewMatchFace>? _lastFaces;
  List<ReviewBodyLinkItem>? _lastLinks;
  Map<int, ReviewMatchFace> _matches = const {};
  Map<int, ReviewBodyLinkItem> _bodyLinks = const {};
  List<ReviewTarget> _faces = const [], _bodies = const [], _items = const [];
  String? _filter;
  var _saving = false;

  Future<bool> _save({required bool reject}) async {
    if (_saving || _selected.isEmpty) return false;
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final review = reviewRepositoryFor(ref, widget.person.kind);
    final faces = [
      for (final (kind, id) in _selected)
        if (kind == 'f') id,
    ];
    final bodies = [
      for (final (kind, id) in _selected)
        if (kind == 'b') id,
    ];
    setState(() => _saving = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      final result = await review.answerAlbum(
        personId: widget.person.id,
        faceIds: faces,
        excludedFaces: reject ? faces.toSet() : const {},
        bodyIds: bodies,
        excludedBodies: reject ? bodies.toSet() : const {},
      );
      if (!mounted) return true;
      setState(_selected.clear);
      messenger.showSnackBar(
        SnackBar(
          content: Text(l.albumReviewSaved(result.added, result.rejected)),
        ),
      );
      return true;
    } catch (e) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(l.peopleActionError('$e'))),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _sync(List<ReviewMatchFace> faces, List<ReviewBodyLinkItem> links) {
    if (identical(faces, _lastFaces) && identical(links, _lastLinks)) return;
    _lastFaces = faces;
    _lastLinks = links;
    _matches = {for (final face in faces) face.faceId: face};
    _faces = [for (final id in _matches.keys) ReviewTarget('f', id)];
    _bodyLinks = {
      for (final link in links)
        if (link.person.id == widget.person.id) link.bodyId: link,
    };
    _bodies = [for (final id in _bodyLinks.keys) ReviewTarget('b', id)];
    _items = [..._faces, ..._bodies];
    _selected.retainAll({for (final t in _items) (t.kind, t.id)});
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final id = widget.person.id;
    final name = personName(l, widget.person);
    final faces = ref.watch(personMatchesProvider(id));
    final links = ref.watch(personBodyLinksProvider(id));
    if (faces.isLoading || links.isLoading) {
      return Scaffold(
        appBar: AppBar(title: Text(l.albumReviewTitle(name))),
        body: ReviewLoadingIndicator(label: l.reviewLoadingSuggestions),
      );
    }
    if (faces.hasError || links.hasError) {
      return Scaffold(
        appBar: AppBar(title: Text(l.albumReviewTitle(name))),
        body: RetryState(
          onRetry: () {
            ref.invalidate(personMatchesProvider(id));
            ref.invalidate(personBodyLinksProvider(id));
          },
        ),
      );
    }
    _sync(faces.value ?? const [], links.value ?? const []);
    final items = switch (_filter) {
      'f' => _faces,
      'b' => _bodies,
      _ => _items,
    };
    final count = _selected.length;
    final advanced = ref.watch(reviewAdvancedProvider);
    void openPhotos(int index, {bool compare = false}) => openReviewMedia(
      context,
      items,
      initialTarget: index,
      title: name,
      reference: widget.person,
      compareInitially: compare,
      evidence: (target) {
        if (target.kind == 'f') {
          final match = _matches[target.id];
          return match == null
              ? null
              : scoreLabel(
                  l,
                  advanced: advanced,
                  kind: ReviewQuestionKind.match,
                  score: match.score,
                );
        }
        final link = _bodyLinks[target.id];
        if (link == null) return null;
        final score = scoreLabel(
          l,
          advanced: advanced,
          kind: ReviewQuestionKind.outfit,
          score: link.confidence,
          method: link.method,
        );
        return advanced
            ? score
            : '${bodyReviewMethod(l, link.method)} · $score';
      },
      selectedTargets: _selected,
      onSelectionChanged: (keys, selected) {
        if (!mounted) return;
        setState(() {
          if (selected) {
            _selected.addAll(keys);
          } else {
            _selected.removeAll(keys);
          }
        });
      },
      decisions: ReviewViewerDecisions(
        acceptLabel: l.albumReviewAdd,
        rejectLabel: l.reject,
        isEnabled: (_) => _selected.isNotEmpty,
        save: (accept) => _save(reject: !accept),
      ),
    );
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l.albumReviewTitle(name)),
          actions: [
            IconButton(
              key: const Key('album-review-compare'),
              tooltip: l.reviewCompareToggle,
              onPressed: _saving || items.isEmpty
                  ? null
                  : () => openPhotos(0, compare: true),
              icon: const Icon(Icons.compare_outlined),
            ),
          ],
        ),
        bottomNavigationBar: _items.isEmpty
            ? null
            : StickyActionBar(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          l.selectedCount(count),
                          key: const Key('album-review-summary'),
                        ),
                        TextButton(
                          key: const Key('album-review-select-visible'),
                          onPressed: _saving || items.isEmpty
                              ? null
                              : () => setState(() {
                                  _selected.addAll(
                                    items.map((t) => (t.kind, t.id)),
                                  );
                                }),
                          child: Text(l.reviewSelectVisible),
                        ),
                        IconButton(
                          key: const Key('album-review-clear-selection'),
                          tooltip: l.clearSelection,
                          onPressed: _saving || count == 0
                              ? null
                              : () => setState(_selected.clear),
                          icon: const Icon(Icons.deselect),
                        ),
                      ],
                    ),
                    if (_saving)
                      LinearProgressIndicator(semanticsLabel: l.reviewSaving),
                    AdaptivePair(
                      first: TextButton(
                        key: const Key('album-review-reject'),
                        onPressed: _saving || count == 0
                            ? null
                            : () => _save(reject: true),
                        child: Text(
                          l.albumReviewReject,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      second: FilledButton(
                        key: const Key('album-review-done'),
                        onPressed: _saving || count == 0
                            ? null
                            : () => _save(reject: false),
                        child: Text(
                          _saving ? l.reviewSaving : l.albumReviewAdd,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
        body: AbsorbPointer(
          absorbing: _saving,
          child: _items.isEmpty
              ? EmptyState(
                  icon: Icons.task_alt,
                  title: l.noSuggestionsTitle,
                  body: l.noSuggestionsBody,
                )
              : CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      sliver: SliverToBoxAdapter(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            for (final (filter, label) in [
                              (null, l.filterAll),
                              ('f', l.reviewAlbumFaces),
                              ('b', l.reviewAlbumBodies),
                            ])
                              ChoiceChip(
                                key: Key(
                                  'album-review-filter-${filter ?? 'all'}',
                                ),
                                label: Text(label),
                                selected: _filter == filter,
                                onSelected: (_) =>
                                    setState(() => _filter = filter),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (items.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: EmptyState(
                          icon: Icons.task_alt,
                          title: l.noSuggestionsTitle,
                        ),
                      ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      sliver: SliverGrid.builder(
                        key: const Key('album-review-grid'),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 210,
                              mainAxisSpacing: 8,
                              crossAxisSpacing: 8,
                            ),
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final t = items[i];
                          final key = (t.kind, t.id);
                          final face = t.kind == 'f' ? _matches[t.id] : null;
                          return _Tile(
                            target: t,
                            portraitPath:
                                face != null &&
                                    face.facePx >= 96 &&
                                    face.quality >= .55
                                ? face.cropPath
                                : null,
                            ticked: _selected.contains(key),
                            onTap: () => setState(() {
                              if (!_selected.remove(key)) _selected.add(key);
                            }),
                            onOpen: () => openPhotos(i),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.target,
    required this.portraitPath,
    required this.ticked,
    required this.onTap,
    required this.onOpen,
  });

  final ReviewTarget target;
  final String? portraitPath;
  final bool ticked;
  final VoidCallback onTap, onOpen;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final original = HighlightedPhoto(
      kind: target.kind,
      id: target.id,
      maxSide: 512,
      inset: false,
      label: false,
      inlinePreview: true,
    );
    return Semantics(
      checked: ticked,
      child: InkWell(
        key: Key('album-review-${target.kind}-${target.id}'),
        onTap: onTap,
        onLongPress: onOpen,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(
                color: scheme.surfaceContainerHighest,
                child: portraitPath != null
                    ? CropImage(
                        path: portraitPath,
                        fit: BoxFit.scaleDown,
                        cacheWidth: null,
                        expandable: false,
                        fallback: original,
                      )
                    : original,
              ),
              if (ticked)
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: scheme.primary, width: 2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              PositionedDirectional(
                top: 6,
                end: 6,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: ticked ? scheme.primary : Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      ticked ? Icons.check : Icons.circle_outlined,
                      size: 16,
                      color: ticked ? scheme.onPrimary : Colors.white,
                    ),
                  ),
                ),
              ),
              if (target.kind == 'b')
                PositionedDirectional(
                  start: 4,
                  bottom: 4,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Text(
                        l.linkOutfit,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ),
                ),
              PositionedDirectional(
                start: 0,
                top: 0,
                child: IconButton(
                  key: Key('album-review-open-${target.kind}-${target.id}'),
                  tooltip: l.reviewFullPhoto,
                  onPressed: onOpen,
                  icon: const Icon(
                    Icons.zoom_in,
                    color: Colors.white,
                    shadows: [Shadow(blurRadius: 4)],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
