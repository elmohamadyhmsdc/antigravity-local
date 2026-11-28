import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../core/router.dart';
import '../../domain/geometry/outline.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/repositories/review_visual_repository.dart';
import '../../data/repositories/media_queries.dart';
import '../../data/repositories/people_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../media/video_media_view.dart';
import '../shared/crop_image.dart';
import '../shared/image_preview.dart';
import '../shared/empty_state.dart';
import 'review_action_scope.dart';
import 'review_photo_grid.dart';

typedef ReviewViewerAction = ({String label, Future<bool> Function() save});
typedef ReviewViewerSave = Future<bool> Function();

class ReviewViewerDecisions {
  const ReviewViewerDecisions({
    required this.acceptLabel,
    this.rejectLabel,
    this.save,
    this.isEnabled,
    this.more = const [],
    this.selectionSummary,
    this.prepare,
    this.requireSelectionForAccept = false,
  }) : assert(save != null || prepare != null);

  final String acceptLabel;
  final String? rejectLabel;
  final Future<bool> Function(bool accept)? save;
  final bool Function(bool accept)? isEnabled;
  final List<ReviewViewerAction> more;
  final String Function(int selected)? selectionSummary;
  final Future<ReviewViewerSave?> Function(BuildContext context, bool accept)?
  prepare;
  final bool requireSelectionForAccept;
}

Future<void> openReviewOriginal(
  BuildContext context,
  int mediaId, {
  int? timestamp,
}) => context.push<void>(
  Uri(
    path: '${Routes.media}/$mediaId',
    queryParameters: {'at': ?timestamp?.toString()},
  ).toString(),
);

Future<bool?> openReviewMedia(
  BuildContext context,
  List<ReviewTarget> targets, {
  int initialTarget = 0,
  String? title,
  Set<(String, int)>? selectedTargets,
  ReviewSelectionChanged? onSelectionChanged,
  ReviewViewerDecisions? decisions,
  PersonSummary? reference,
  bool compareInitially = false,
  String? Function(ReviewTarget target)? evidence,
}) => Navigator.of(context).push<bool>(
  MaterialPageRoute(
    builder: (_) => ReviewMediaViewer(
      targets: targets,
      initialTarget: initialTarget,
      title: title,
      selectedTargets: selectedTargets,
      onSelectionChanged: onSelectionChanged,
      decisions: decisions,
      reference: reference,
      compareInitially: compareInitially,
      evidence: evidence,
    ),
  ),
);

Future<bool?> reviewPersonPhotos(
  BuildContext context,
  int personId,
  String name, {
  PersonSummary? reference,
  int? initialFace,
  ReviewViewerDecisions? decisions,
  String? evidence,
}) => Navigator.of(context).push<bool>(
  MaterialPageRoute(
    builder: (_) => ReviewMediaViewer(
      targets: const [],
      sourcePersonId: personId,
      initialFace: initialFace,
      title: name,
      reference: reference,
      compareInitially: reference != null,
      decisions: decisions,
      evidence: evidence == null ? null : (_) => evidence,
    ),
  ),
);

class ReviewMediaViewer extends ConsumerStatefulWidget {
  const ReviewMediaViewer({
    super.key,
    required this.targets,
    this.initialTarget = 0,
    this.title,
    this.selectedTargets,
    this.onSelectionChanged,
    this.decisions,
    this.reference,
    this.compareInitially = false,
    this.sourcePersonId,
    this.initialFace,
    this.evidence,
  });
  final List<ReviewTarget> targets;
  final int initialTarget;
  final String? title;
  final Set<(String, int)>? selectedTargets;
  final ReviewSelectionChanged? onSelectionChanged;
  final ReviewViewerDecisions? decisions;
  final PersonSummary? reference;
  final bool compareInitially;
  final int? sourcePersonId, initialFace;
  final String? Function(ReviewTarget target)? evidence;
  @override
  ConsumerState<ReviewMediaViewer> createState() => _ReviewMediaViewerState();
}

class _ReviewMediaViewerState extends ConsumerState<ReviewMediaViewer> {
  late Future<List<ReviewVisual>> future;
  PageController? controller;
  static const _thumbExtent = 64.0;
  final _thumbnails = ScrollController();
  final _loadingProgress = ValueNotifier<(int, int)?>(null);
  int page = 0;
  bool showCrop = false;
  late bool _comparing = widget.compareInitially && widget.reference != null;
  ReviewVisual? _pinned;
  bool deciding = false;
  bool _preparing = false;
  bool get _busy => deciding || _preparing;
  bool searching = false;
  late final selected = {...?widget.selectedTargets};
  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _loadingProgress.value = null;
    future = _readPhotos();
  }

  Future<List<ReviewVisual>> _readPhotos() async {
    final repository = ReviewVisualRepository(ref.read(databaseProvider));
    var targets = widget.targets;
    var initialTarget = widget.initialTarget;
    if (widget.sourcePersonId case final person?) {
      final ids = await ref
          .read(peopleRepositoryProvider)
          .visiblePersonFaceIds(person);
      if (!mounted) return const [];
      targets = [for (final id in ids) ReviewTarget('f', id)];
      if (widget.initialFace case final face?) {
        initialTarget = ids.indexOf(face);
      }
    }
    final items = await repository.load(
      targets,
      includeOutline: false,
      isCancelled: () => !mounted,
      onProgress: (loaded, total) => _loadingProgress.value = (loaded, total),
    );
    if (!mounted) return items;
    if (targets.isNotEmpty) {
      final target = targets[initialTarget.clamp(0, targets.length - 1)];
      final index = items.indexWhere(
        (v) => v.target.kind == target.kind && v.target.id == target.id,
      );
      page = index < 0 ? 0 : index;
    }
    if (widget.compareInitially &&
        widget.reference == null &&
        items.length > 1) {
      _pinned = items[page];
      page = page == items.length - 1 ? page - 1 : page + 1;
    }
    controller = PageController(initialPage: page);
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealThumbnail());
    return items;
  }

  @override
  void dispose() {
    controller?.dispose();
    _thumbnails.dispose();
    _loadingProgress.dispose();
    super.dispose();
  }

  void _changeSelection(Iterable<(String, int)> keys, bool include) {
    if (!mounted || _busy) return;
    setState(() {
      if (include) {
        selected.addAll(keys);
      } else {
        selected.removeAll(keys);
      }
      widget.onSelectionChanged!(keys, include);
    });
  }

  Future<void> _browsePhotos(List<ReviewVisual> items) async {
    final index = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ReviewPhotoGrid(
        items: items,
        current: page,
        selected: selected,
        onSelectionChanged: widget.onSelectionChanged == null
            ? null
            : _changeSelection,
      ),
    );
    if (index != null && mounted && controller!.hasClients) {
      controller!.jumpToPage(index);
    }
  }

  void _revealThumbnail() {
    if (!mounted || !_thumbnails.hasClients) return;
    final scroll = _thumbnails.position;
    final start = page * _thumbExtent;
    final end = start + _thumbExtent;
    if (start >= scroll.pixels &&
        end <= scroll.pixels + scroll.viewportDimension) {
      return;
    }
    _thumbnails.jumpTo(
      (start - (scroll.viewportDimension - _thumbExtent) / 2).clamp(
        0.0,
        scroll.maxScrollExtent,
      ),
    );
  }

  Future<void> _jumpToPhoto(int count) async {
    final target = await showDialog<int>(
      context: context,
      builder: (_) => _JumpToPhoto(count: count, current: page + 1),
    );
    if (target != null && mounted && controller!.hasClients) {
      controller!.jumpToPage(target - 1);
    }
  }

  Future<void> _searchLens() async {
    final index = page;
    final cropOnly = showCrop;
    setState(() => searching = true);
    try {
      final items = await future;
      if (!mounted || items.isEmpty) return;
      final v = items[index.clamp(0, items.length - 1)];
      final crop = ImagePreviewSource.crop(v.cropPath);
      await searchPreviewImage(
        context,
        ref,
        cropOnly || v.assetId == null
            ? crop
            : ImagePreviewSource.asset(
                v.assetId!,
                video: v.mediaKind == 'video',
                timestampMs: v.timestampMs ?? 0,
              ),
        fallback: crop,
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppLocalizations.of(context).googleLensError)),
        );
      }
    } finally {
      if (mounted) setState(() => searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final decisions = widget.decisions;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.title ?? l.reviewPhotos,
            maxLines: 2,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          actions: [
            IconButton(
              key: const Key('google-lens'),
              tooltip: l.searchGoogleLens,
              icon: const Icon(Icons.image_search),
              onPressed: searching ? null : _searchLens,
            ),
            IconButton(
              key: const Key('review-toggle-crop'),
              tooltip: showCrop ? l.reviewFullPhoto : l.reviewCrop,
              onPressed: () => setState(() => showCrop = !showCrop),
              icon: Icon(showCrop ? Icons.photo_outlined : Icons.crop),
            ),
            if (widget.reference != null)
              IconButton(
                key: const Key('review-toggle-comparison'),
                isSelected: _comparing,
                tooltip: _comparing
                    ? l.reviewCloseComparison
                    : l.reviewCompareToggle,
                onPressed: () => setState(() => _comparing = !_comparing),
                icon: const Icon(Icons.compare_outlined),
                selectedIcon: const Icon(Icons.compare),
              ),
          ],
        ),
        body: FutureBuilder<List<ReviewVisual>>(
          future: future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return ValueListenableBuilder(
                valueListenable: _loadingProgress,
                builder: (context, progress, _) => ReviewLoadingIndicator(
                  key: const Key('review-photo-list-loading'),
                  label: progress == null
                      ? l.reviewPreparingPhotos
                      : l.reviewPreparingProgress(progress.$1, progress.$2),
                  value: progress == null ? null : progress.$1 / progress.$2,
                ),
              );
            }
            if (snapshot.hasError) {
              return RetryState(onRetry: () => setState(_load));
            }
            final items = snapshot.data!;
            if (items.isEmpty) return Center(child: Text(l.reviewNoPhotos));
            final current = items[page];
            final evidence = widget.evidence?.call(current.target);
            final pinned = _pinned;
            final comparing = _comparing || pinned != null;
            final selectionKey = (current.target.kind, current.target.id);
            final pages = PageView.builder(
              key: const Key('review-photo-pages'),
              controller: controller,
              itemCount: items.length,
              onPageChanged: (i) {
                setState(() => page = i);
                _revealThumbnail();
              },
              itemBuilder: (_, i) => _ReviewSource(
                key: ValueKey((items[i].target.kind, items[i].target.id, i)),
                visual: items[i],
                crop: showCrop,
              ),
            );
            final direction = Directionality.of(context);
            return LayoutBuilder(
              builder: (context, constraints) => Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                showCrop
                                    ? (current.target.kind == 'f'
                                          ? l.faceBox
                                          : l.bodyBox)
                                    : current.target.kind == 'f'
                                    ? l.reviewFaceHighlighted
                                    : l.reviewBodyHighlighted,
                                key: const Key('review-target-label'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              if (evidence != null)
                                Text(
                                  evidence,
                                  key: const Key('review-photo-evidence'),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                        if (current.mediaId case final media?)
                          IconButton(
                            key: const Key('review-open-in-gallery'),
                            tooltip: l.reviewOpenInGallery,
                            onPressed: _busy
                                ? null
                                : () => openReviewOriginal(
                                    context,
                                    media,
                                    timestamp: current.timestampMs,
                                  ),
                            icon: const Icon(Icons.open_in_new),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: KeyedSubtree(
                              key: const Key('review-primary-pane'),
                              child: Column(
                                children: [
                                  if (comparing)
                                    Text(
                                      l.reviewCompareCandidate,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.labelMedium,
                                    ),
                                  Expanded(child: pages),
                                ],
                              ),
                            ),
                          ),
                          if (comparing) ...[
                            const VerticalDivider(width: 12),
                            Expanded(
                              flex: 2,
                              child: pinned == null
                                  ? _ReferencePane(person: widget.reference!)
                                  : Column(
                                      children: [
                                        Text(
                                          l.reviewPinnedPhoto,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        Expanded(
                                          child: _ReviewSource(
                                            key: ObjectKey(pinned),
                                            visual: pinned,
                                            crop: showCrop,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: l.reviewCloseComparison,
                                          onPressed: () =>
                                              setState(() => _pinned = null),
                                          icon: const Icon(Icons.close),
                                        ),
                                      ],
                                    ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  SafeArea(
                    top: false,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight * .62,
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (widget.reference == null &&
                                    items.length > 1)
                                  IconButton(
                                    tooltip: l.reviewPinPhoto,
                                    onPressed: pinned == current
                                        ? null
                                        : () =>
                                              setState(() => _pinned = current),
                                    icon: const Icon(Icons.push_pin_outlined),
                                  ),
                                IconButton(
                                  key: const Key('review-photo-previous'),
                                  tooltip: l.reviewPreviousPhoto,
                                  onPressed: page == 0
                                      ? null
                                      : () => controller!.jumpToPage(page - 1),
                                  icon: Icon(
                                    direction == TextDirection.ltr
                                        ? Icons.chevron_left
                                        : Icons.chevron_right,
                                  ),
                                ),
                                Flexible(
                                  child: Tooltip(
                                    message: l.reviewJumpPhoto,
                                    child: TextButton(
                                      onPressed: items.length > 1
                                          ? () => _jumpToPhoto(items.length)
                                          : null,
                                      child: Text(
                                        '${page + 1} / ${items.length}',
                                        key: const Key('review-photo-count'),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: const Key('review-photo-next'),
                                  tooltip: l.reviewNextPhoto,
                                  onPressed: page == items.length - 1
                                      ? null
                                      : () => controller!.jumpToPage(page + 1),
                                  icon: Icon(
                                    direction == TextDirection.ltr
                                        ? Icons.chevron_right
                                        : Icons.chevron_left,
                                  ),
                                ),
                                if (items.length > 1)
                                  IconButton(
                                    key: const Key('review-open-photo-grid'),
                                    tooltip: l.reviewBrowsePhotos,
                                    icon: const Icon(Icons.grid_view_outlined),
                                    onPressed: _busy
                                        ? null
                                        : () => _browsePhotos(items),
                                  ),
                              ],
                            ),
                            if (current.timestampMs != null)
                              Text(videoTime(current.timestampMs!)),
                            if (widget.onSelectionChanged != null)
                              CheckboxListTile(
                                key: const Key('review-viewer-include'),
                                title: Text(
                                  current.target.kind == 'f'
                                      ? l.reviewIncludeFace
                                      : l.reviewIncludeBody,
                                ),
                                subtitle: Text(
                                  decisions?.selectionSummary?.call(
                                        selected.length,
                                      ) ??
                                      l.selectedCount(selected.length),
                                ),
                                dense: true,
                                value: selected.contains(selectionKey),
                                onChanged: _busy
                                    ? null
                                    : (include) => _changeSelection([
                                        selectionKey,
                                      ], include!),
                              ),
                            if (deciding)
                              const Padding(
                                padding: EdgeInsets.all(8),
                                child: ReviewSavingIndicator(),
                              ),
                            if (decisions != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  0,
                                  12,
                                  8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: FilledButton(
                                        key: const Key('review-viewer-yes'),
                                        onPressed:
                                            _busy ||
                                                (decisions
                                                        .requireSelectionForAccept &&
                                                    selected.isEmpty) ||
                                                decisions.isEnabled?.call(
                                                      true,
                                                    ) ==
                                                    false
                                            ? null
                                            : () => _answer(decisions, true),
                                        child: Text(
                                          decisions.acceptLabel,
                                          textAlign: TextAlign.center,
                                        ),
                                      ),
                                    ),
                                    if (decisions.rejectLabel
                                        case final rejectLabel?) ...[
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: OutlinedButton(
                                          key: const Key('review-viewer-no'),
                                          onPressed:
                                              _busy ||
                                                  decisions.isEnabled?.call(
                                                        false,
                                                      ) ==
                                                      false
                                              ? null
                                              : () => _answer(decisions, false),
                                          child: Text(
                                            rejectLabel,
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (decisions.more.isNotEmpty)
                                      PopupMenuButton<ReviewViewerAction>(
                                        key: const Key('review-viewer-more'),
                                        tooltip: l.peopleAction('more'),
                                        enabled: !_busy,
                                        onSelected: (action) =>
                                            _decide(action.save),
                                        itemBuilder: (_) => [
                                          for (final action in decisions.more)
                                            PopupMenuItem(
                                              value: action,
                                              child: Text(action.label),
                                            ),
                                        ],
                                      ),
                                  ],
                                ),
                              ),
                            if (items.length > 1)
                              SizedBox(
                                height: 64,
                                child: ListView.builder(
                                  controller: _thumbnails,
                                  scrollDirection: Axis.horizontal,
                                  itemExtent: _thumbExtent,
                                  itemCount: items.length,
                                  itemBuilder: (_, i) => Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Semantics(
                                      selected: page == i,
                                      child: InkWell(
                                        key: Key('review-photo-thumb-$i'),
                                        onTap: () => controller!.jumpToPage(i),
                                        child: Container(
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              width: page == i ? 3 : 1,
                                              color: page == i
                                                  ? Theme.of(
                                                      context,
                                                    ).colorScheme.primary
                                                  : Theme.of(context)
                                                        .colorScheme
                                                        .outlineVariant,
                                            ),
                                          ),
                                          child: CropImage(
                                            path: items[i].cropPath,
                                            cacheWidth: 160,
                                            expandable: false,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _answer(ReviewViewerDecisions decisions, bool accept) => _decide(
    () => decisions.save!(accept),
    prepare: decisions.prepare == null
        ? null
        : () => decisions.prepare!(context, accept),
  );

  Future<void> _decide(
    ReviewViewerSave save, {
    Future<ReviewViewerSave?> Function()? prepare,
  }) async {
    if (_busy) return;
    try {
      if (prepare != null) {
        setState(() => _preparing = true);
        final prepared = await prepare();
        if (!mounted || prepared == null) return;
        save = prepared;
      }
      setState(() => deciding = true);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final saved = await save();
      if (mounted && saved && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).peopleActionError('$e')),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          deciding = false;
          _preparing = false;
        });
      }
    }
  }
}

class _JumpToPhoto extends StatefulWidget {
  const _JumpToPhoto({required this.count, required this.current});

  final int count;
  final int current;

  @override
  State<_JumpToPhoto> createState() => _JumpToPhotoState();
}

class _JumpToPhotoState extends State<_JumpToPhoto> {
  late int? _number = widget.current;

  bool get _valid =>
      _number != null && _number! > 0 && _number! <= widget.count;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.reviewJumpPhoto),
      content: TextFormField(
        initialValue: '${widget.current}',
        autofocus: true,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: l.reviewPhotoNumber(widget.count),
        ),
        onChanged: (text) =>
            setState(() => _number = int.tryParse(text.trim())),
        onFieldSubmitted: (_) {
          if (_valid) Navigator.pop(context, _number);
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.cancel),
        ),
        FilledButton(
          onPressed: _valid ? () => Navigator.pop(context, _number) : null,
          child: Text(l.reviewJumpPhoto),
        ),
      ],
    );
  }
}

final _referenceFacesProvider = FutureProvider.autoDispose
    .family<List<FaceItem>, (int, int)>(
      (ref, key) => ref
          .watch(peopleRepositoryProvider)
          .reviewReferenceFaces(key.$1, key.$2),
    );

final _referenceOriginalProvider = FutureProvider.autoDispose
    .family<ReviewVisual?, int>((ref, id) async {
      final visuals = await ReviewVisualRepository(
        ref.watch(databaseProvider),
      ).load([ReviewTarget('f', id)], includeOutline: false);
      return visuals.firstOrNull;
    });

class _ReferencePane extends ConsumerStatefulWidget {
  const _ReferencePane({required this.person});

  final PersonSummary person;

  @override
  ConsumerState<_ReferencePane> createState() => _ReferencePaneState();
}

class _ReferencePaneState extends ConsumerState<_ReferencePane> {
  int _index = 0;
  bool _showOriginal = false;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final key = (widget.person.id, _index);
    final faces = ref.watch(_referenceFacesProvider(key));
    final ltr = Directionality.of(context) == TextDirection.ltr;
    final name = personName(l, widget.person);
    return Column(
      key: const Key('review-reference-pane'),
      children: [
        Text(
          l.reviewCompareReference,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium,
        ),
        Expanded(
          child: faces.when(
            loading: () =>
                ReviewLoadingIndicator(label: l.reviewLoadingReference),
            error: (_, _) => Center(
              child: IconButton(
                tooltip: l.retry,
                onPressed: () => ref.invalidate(_referenceFacesProvider(key)),
                icon: const Icon(Icons.refresh),
              ),
            ),
            data: (items) => items.isEmpty
                ? Center(
                    child: Text(
                      l.reviewNoReference,
                      textAlign: TextAlign.center,
                    ),
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      _referencePhoto(items.first),
                      Align(
                        alignment: AlignmentDirectional.topEnd,
                        child: IconButton.filledTonal(
                          key: const Key('review-toggle-reference-original'),
                          tooltip: _showOriginal
                              ? l.reviewCrop
                              : l.reviewFullPhoto,
                          onPressed: () =>
                              setState(() => _showOriginal = !_showOriginal),
                          icon: Icon(
                            _showOriginal ? Icons.crop : Icons.photo_outlined,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
        Tooltip(
          message: name,
          child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        if (_index > 0 || (faces.value?.length ?? 0) > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: l.reviewPreviousReference,
                onPressed: _index > 0 ? () => setState(() => _index--) : null,
                icon: Icon(ltr ? Icons.chevron_left : Icons.chevron_right),
              ),
              Flexible(child: Text('${_index + 1}', maxLines: 1)),
              IconButton(
                tooltip: l.reviewNextReference,
                onPressed: (faces.value?.length ?? 0) > 1
                    ? () => setState(() => _index++)
                    : null,
                icon: Icon(ltr ? Icons.chevron_right : Icons.chevron_left),
              ),
            ],
          ),
      ],
    );
  }

  Widget _referencePhoto(FaceItem face) {
    if (_showOriginal) {
      return ref
          .watch(_referenceOriginalProvider(face.id))
          .when(
            loading: () => ReviewLoadingIndicator(
              label: AppLocalizations.of(context).reviewLoadingReference,
            ),
            error: (_, _) => _referenceCrop(face),
            data: (visual) => visual == null
                ? _referenceCrop(face)
                : _ReviewSource(
                    key: ValueKey(face.id),
                    visual: visual,
                    crop: false,
                  ),
          );
    }
    return _referenceCrop(face);
  }

  Widget _referenceCrop(FaceItem face) => InteractiveViewer(
    key: ValueKey(face.id),
    maxScale: 6,
    child: Center(
      child: CropImage(
        path: face.cropPath,
        fit: BoxFit.contain,
        cacheWidth: 900,
        expandable: false,
      ),
    ),
  );
}

class _ReviewSource extends ConsumerStatefulWidget {
  const _ReviewSource({super.key, required this.visual, required this.crop});
  final ReviewVisual visual;
  final bool crop;
  @override
  ConsumerState<_ReviewSource> createState() => _ReviewSourceState();
}

class _ReviewSourceState extends ConsumerState<_ReviewSource> {
  Future<(Uint8List, int, int)?>? _photo;
  Future<List<Offset>?>? _outline;

  Future<(Uint8List, int, int)?> _load() async {
    final v = widget.visual;
    if (v.assetId == null || v.mediaKind == 'video') return null;
    try {
      final bytes = await ref
          .read(mediaLibraryProvider)
          .viewerImage(v.assetId!, maxSide: 2560);
      if (bytes == null) return null;
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        final result = (bytes, frame.image.width, frame.image.height);
        frame.image.dispose();
        return result;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  Future<List<Offset>?> _loadOutline() async {
    final v = widget.visual;
    if (v.assetId == null) return null;
    if (v.outline != null) return v.outline;
    final outline = v.detectionId == null
        ? null
        : await ReviewVisualRepository(
            ref.read(databaseProvider),
          ).outlineFor(v.detectionId!);
    if (mounted &&
        outline == null &&
        v.mediaKind != 'video' &&
        v.mediaId != null) {
      ref
          .read(outlineBackfillProvider)
          .backfillPhoto(v.mediaId!, assetId: v.assetId);
    }
    return outline;
  }

  Widget _crop(BuildContext context, {bool missing = false}) => Stack(
    fit: StackFit.expand,
    children: [
      InteractiveViewer(
        minScale: 1,
        maxScale: 6,
        child: Center(
          child: CropImage(
            path: widget.visual.cropPath,
            fit: BoxFit.contain,
            cacheWidth: 1200,
            expandable: false,
          ),
        ),
      ),
      if (missing)
        Align(
          alignment: Alignment.topCenter,
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                AppLocalizations.of(context).reviewOriginalMissing,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    if (widget.crop) return _crop(context);
    return FutureBuilder(
      future: _outline ??= _loadOutline(),
      builder: (context, snapshot) => _original(context, l, snapshot.data),
    );
  }

  Widget _original(
    BuildContext context,
    AppLocalizations l,
    List<Offset>? outline,
  ) {
    final v = widget.visual;
    if (v.mediaKind == 'video' && v.assetId != null) {
      final target = MediaDetection(
        id: -1,
        kind: v.target.kind,
        refId: v.target.id,
        x: v.x,
        y: v.y,
        w: v.w,
        h: v.h,
        personId: null,
        cropPath: v.cropPath,
        timestampMs: v.timestampMs ?? 0,
        outline: outline,
      );
      return VideoMediaView(
        key: ValueKey('${v.assetId}:${v.timestampMs}'),
        assetId: v.assetId!,
        library: ref.watch(mediaLibraryProvider),
        loadingPreview: ReviewLoadingIndicator(label: l.reviewLoadingOriginal),
        detections: [target],
        people: const {},
        showBodies: true,
        initialTimestampMs: v.timestampMs ?? 0,
        onTapBox: (_) {},
        focusKind: v.target.kind,
        focusRefId: v.target.id,
      );
    }
    return FutureBuilder(
      future: _photo ??= _load(),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return ReviewLoadingIndicator(label: l.reviewLoadingOriginal);
        }
        final image = snapshot.data;
        if (image == null) return _crop(context, missing: true);
        return Center(
          child: AspectRatio(
            aspectRatio: image.$2 / image.$3,
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 6,
              child: Semantics(
                label: v.target.kind == 'f'
                    ? l.reviewFaceHighlighted
                    : l.reviewBodyHighlighted,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.memory(image.$1, fit: BoxFit.fill),
                    IgnorePointer(
                      child: CustomPaint(
                        key: const Key('review-target-highlight'),
                        painter: ReviewHighlightPainter(
                          Rect.fromLTWH(v.x, v.y, v.w, v.h),
                          label: v.target.kind == 'f'
                              ? l.reviewFace
                              : l.reviewBody,
                          isFace: v.target.kind == 'f',
                          outline: outline,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class ReviewHighlightPainter extends CustomPainter {
  const ReviewHighlightPainter(
    this.box, {
    required this.label,
    this.isFace = false,
    this.outline,
  });

  final Rect box;
  final String label;
  final bool isFace;
  final List<Offset>? outline;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final target = Rect.fromLTRB(
      box.left * size.width,
      box.top * size.height,
      box.right * size.width,
      box.bottom * size.height,
    ).intersect(bounds);
    if (target.isEmpty) return;

    final targetPath = detectionPath(target, outline: outline, isFace: isFace);

    // Cutout in the dark mask
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(bounds),
        targetPath,
      ),
      Paint()..color = Colors.black.withValues(alpha: .5),
    );

    // Colored translucent fill inside the body or face
    final fillColor = Colors.amberAccent.withValues(
      alpha: isFace ? 0.08 : 0.22,
    );
    canvas.drawPath(
      targetPath,
      Paint()
        ..color = fillColor
        ..style = PaintingStyle.fill,
    );

    // Glowing border outline
    canvas.drawPath(
      targetPath,
      Paint()
        ..color = Colors.amberAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );

    final text = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: Colors.black,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width);
    final x = target.left.clamp(
      0.0,
      (size.width - text.width - 12).clamp(0.0, size.width),
    );
    final y = (target.top - text.height - 8).clamp(
      0.0,
      (size.height - text.height - 8).clamp(0.0, size.height),
    );
    canvas.drawRect(
      Rect.fromLTWH(x, y, text.width + 12, text.height + 8),
      Paint()..color = Colors.amberAccent,
    );
    text.paint(canvas, Offset(x + 6, y + 4));
  }

  @override
  bool shouldRepaint(ReviewHighlightPainter oldDelegate) =>
      oldDelegate.box != box ||
      oldDelegate.label != label ||
      oldDelegate.isFace != isFace ||
      !listEquals(oldDelegate.outline, outline);
}
