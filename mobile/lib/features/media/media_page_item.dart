import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../../data/repositories/media_queries.dart';
import '../../data/repositories/people_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../shared/empty_state.dart';
import 'detection_overlay.dart';
import 'layers_popover.dart';
import 'video_media_view.dart';
import 'viewer_image_cache.dart';

final mediaRowProvider = StreamProvider.autoDispose.family<MediaRow?, int>(
  (ref, id) => ref.watch(libraryRepositoryProvider).watchMedia(id),
);

final galleryMediaRowProvider = StreamProvider.autoDispose
    .family<MediaRow?, AssetInfo>((ref, asset) async* {
      final repo = ref.watch(libraryRepositoryProvider);
      final row = await repo.ensureBrowsableAsset(asset);
      yield row;
      yield* repo.watchMedia(row.id);
    });

final mediaPeopleProvider = StreamProvider.autoDispose
    .family<Map<int, PersonSummary>, String>(
      (ref, ids) => ref
          .watch(peopleRepositoryProvider)
          .watchPeopleByIds(ids.split(',').map(int.parse)),
    );

final detectionsProvider = StreamProvider.autoDispose
    .family<List<MediaDetection>, int>(
      (ref, id) => ref.watch(mediaQueriesProvider).watchDetections(id),
    );

/// L3 / P5b — Page view item for photo or video inside the media viewer.
class MediaPageViewItem extends ConsumerStatefulWidget {
  const MediaPageViewItem({
    super.key,
    required this.media,
    this.asset,
    this.inactiveMediaId,
    required this.isActive,
    required this.onToggleChrome,
    required this.onZoomChanged,
    required this.layers,
    required this.people,
    required this.detections,
    required this.openingVideo,
    required this.onRetry,
    required this.onTapBox,
    this.initialTimestampMs,
    required this.onPlayVideo,
  });

  final AsyncValue<MediaRow?> media;
  final AssetInfo? asset;
  final int? inactiveMediaId;
  final bool isActive;
  final VoidCallback onToggleChrome;
  final ValueChanged<bool> onZoomChanged;
  final ViewerLayers layers;
  final Map<int, PersonSummary> people;
  final List<MediaDetection> detections;
  final bool openingVideo;
  final VoidCallback onRetry;
  final void Function(MediaDetection) onTapBox;
  final int? initialTimestampMs;
  final void Function(MediaRow, int?) onPlayVideo;

  @override
  ConsumerState<MediaPageViewItem> createState() => _MediaPageViewItemState();
}

class _MediaPageViewItemState extends ConsumerState<MediaPageViewItem> {
  final _transform = TransformationController();
  Offset _doubleTap = Offset.zero;
  Future<LoadedImage?>? _image;
  Future<Uint8List?>? _thumbnail;
  (String, String)? _source;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    widget.onZoomChanged(zoomed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (!widget.isActive) {
      String? assetId = widget.asset?.id;
      if (widget.inactiveMediaId case final id?) {
        assetId = ref.watch(mediaRowProvider(id)).value?.assetId;
      }
      return assetId == null ? const LoadingBox() : _preview(assetId);
    }
    final row = widget.media;
    return row.when(
      loading: () => switch (widget.asset) {
        final asset? => _preview(asset.id),
        null => const LoadingBox(),
      },
      error: (_, _) => RetryState(onRetry: widget.onRetry),
      data: (media) {
        if (media == null) {
          return EmptyState(icon: Icons.photo_outlined, title: l10n.photoGone);
        }
        final source = (media.assetId, media.kind);
        final images = ref.read(viewerImageCacheProvider);
        if (_source != source) {
          _source = source;
          _thumbnail = null;
          _image = media.kind == 'photo'
              ? images.get(
                  media.assetId,
                  width: media.width,
                  height: media.height,
                )
              : null;
        }

        final detections = widget.detections;
        if (media.kind == 'video') {
          final showDetections =
              widget.initialTimestampMs != null ||
              widget.layers.faces ||
              widget.layers.bodies;
          final isAndroid = defaultTargetPlatform == TargetPlatform.android;
          if (showDetections || !isAndroid) {
            return VideoMediaView(
              key: ValueKey(media.assetId),
              assetId: media.assetId,
              initialTimestampMs: widget.initialTimestampMs,
              library: ref.watch(mediaLibraryProvider),
              detections: detections,
              people: widget.people,
              showBodies: widget.layers.bodies,
              showFaces: widget.layers.faces,
              onTapBox: widget.onTapBox,
              loadingPreview: _preview(media.assetId, preparing: true),
              onOpenNativePlayer: isAndroid
                  ? (position) => widget.onPlayVideo(media, position)
                  : null,
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              _preview(media.assetId),
              Center(
                child: IconButton.filled(
                  key: const Key('media-play-video'),
                  tooltip: l10n.videoPlay,
                  iconSize: 44,
                  onPressed: widget.openingVideo
                      ? null
                      : () => widget.onPlayVideo(media, null),
                  icon: widget.openingVideo
                      ? const SizedBox.square(
                          dimension: 26,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_rounded),
                ),
              ),
            ],
          );
        }

        final cached = images.peek(media.assetId);
        if (cached != null) return _photo(cached, detections);
        return FutureBuilder<LoadedImage?>(
          key: ValueKey(source),
          future: _image,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return _preview(media.assetId, preparing: true);
            }
            final image = snapshot.data;
            if (image == null) {
              return EmptyState(
                icon: Icons.photo_outlined,
                title: l10n.photoGone,
                body: l10n.photoGoneBody,
              );
            }
            return _photo(image, detections);
          },
        );
      },
    );
  }

  Widget _preview(String assetId, {bool preparing = false}) {
    final thumbs = ref.read(thumbnailServiceProvider);
    Widget render(Uint8List? bytes) {
      if (bytes == null) return const LoadingBox();
      final preview = Center(child: Image.memory(bytes, fit: BoxFit.contain));
      if (!preparing) return preview;
      return Stack(
        fit: StackFit.expand,
        children: [
          preview,
          const PositionedDirectional(
            end: 16,
            bottom: 16,
            child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ],
      );
    }

    final cached = thumbs.getSync(assetId);
    if (cached != null) return render(cached);
    return FutureBuilder<Uint8List?>(
      key: ValueKey(assetId),
      future: _thumbnail ??= thumbs.get(assetId),
      builder: (context, snapshot) {
        if (!preparing &&
            snapshot.connectionState == ConnectionState.done &&
            snapshot.data == null) {
          return const Center(
            child: Icon(Icons.hide_image_outlined, color: Colors.white54),
          );
        }
        return render(snapshot.data);
      },
    );
  }

  Widget _photo(LoadedImage image, List<MediaDetection> detections) {
    return Stack(
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final fitted = applyBoxFit(
              BoxFit.contain,
              Size(image.width.toDouble(), image.height.toDouble()),
              constraints.biggest,
            ).destination;
            return Center(
              child: GestureDetector(
                onTap: widget.onToggleChrome,
                onDoubleTapDown: (details) =>
                    _doubleTap = details.localPosition,
                onDoubleTap: () {
                  _transform.value = _transform.value.getMaxScaleOnAxis() > 1.01
                      ? Matrix4.identity()
                      : (Matrix4.identity()
                          ..translateByDouble(
                            -_doubleTap.dx * 2,
                            -_doubleTap.dy * 2,
                            0,
                            1,
                          )
                          ..scaleByDouble(3, 3, 1, 1));
                },
                child: InteractiveViewer(
                  transformationController: _transform,
                  maxScale: 5,
                  panEnabled: _transform.value.getMaxScaleOnAxis() > 1.01,
                  child: SizedBox(
                    key: const Key('annotated-photo'),
                    width: fitted.width,
                    height: fitted.height,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.memory(
                          image.bytes,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                        ),
                        if (!image.fallback)
                          DetectionOverlay(
                            detections: detections,
                            fittedSize: fitted,
                            layers: widget.layers,
                            people: widget.people,
                            onTapDetection: widget.onTapBox,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        if (image.fallback)
          const Positioned(
            bottom: 8,
            left: 8,
            child: ColoredBox(
              color: Colors.black87,
              child: Padding(
                padding: EdgeInsets.all(8),
                child: Text(
                  'Preview only · original unavailable',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
