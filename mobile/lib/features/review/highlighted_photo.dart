import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/review_visual_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../shared/crop_image.dart';
import '../shared/image_preview.dart';
import 'review_action_scope.dart';
import 'review_media_viewer.dart';

/// Where a face or body was found (its first occurrence).
final reviewVisualProvider = FutureProvider.autoDispose
    .family<ReviewVisual?, (String, int)>((ref, target) async {
      final visuals = await ReviewVisualRepository(
        ref.watch(databaseProvider),
      ).load([ReviewTarget(target.$1, target.$2)]);
      return visuals.isEmpty ? null : visuals.first;
    });

/// A photo, decoded once to learn its size. Null when the original is gone.
final _photoProvider = FutureProvider.autoDispose
    .family<(Uint8List, int, int)?, (String, int, int?)>((ref, key) async {
      try {
        final bytes = key.$3 == null
            ? await ref
                  .watch(mediaLibraryProvider)
                  .viewerImage(key.$1, maxSide: key.$2)
            : (await ref.watch(previewVideoFramesProvider).frames(key.$1, [
                key.$3!,
              ], maxSide: key.$2)).firstOrNull;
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
    });

/// The whole photo with one face (`kind` 'f') or body ('b') highlighted and its crop as an inset,
/// the way the quick review and the album review show a question. Videos and missing originals
/// fall back to the crop.
class HighlightedPhoto extends ConsumerWidget {
  const HighlightedPhoto({
    super.key,
    required this.kind,
    required this.id,
    this.maxSide = 1600,
    this.inset = true,
    this.label = true,
    this.inlinePreview = false,
    this.onExpand,
  });

  final String kind;
  final int id;
  final int maxSide;
  final bool inset;
  final bool label;
  final bool inlinePreview;
  final VoidCallback? onExpand;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final visual = ref.watch(reviewVisualProvider((kind, id)));
    final placeholder = kind == 'f'
        ? Icons.face_outlined
        : Icons.accessibility_new;
    Widget crop(String? path) => Center(
      child: CropImage(
        key: Key('highlight-crop-$kind-$id'),
        path: path,
        fit: inlinePreview ? BoxFit.scaleDown : BoxFit.contain,
        cacheWidth: inlinePreview ? null : 800,
        placeholderIcon: placeholder,
        expandable: !inlinePreview,
      ),
    );
    return visual.when(
      loading: () => inlinePreview
          ? crop(null)
          : ReviewLoadingIndicator(label: l.reviewLoadingOriginal),
      error: (_, _) => crop(null),
      data: (v) {
        if (v == null) return crop(null);
        final video = v.mediaKind == 'video';
        if (v.assetId == null ||
            (video && (!inlinePreview || v.timestampMs == null))) {
          return crop(v.cropPath);
        }
        if (!inlinePreview && v.outline == null && v.mediaId != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            ref
                .read(outlineBackfillProvider)
                .backfillPhoto(v.mediaId!, assetId: v.assetId);
          });
        }
        final photo = ref.watch(
          _photoProvider((v.assetId!, maxSide, video ? v.timestampMs : null)),
        );
        return photo.when(
          loading: () => inlinePreview
              ? crop(v.cropPath)
              : ReviewLoadingIndicator(label: l.reviewLoadingOriginal),
          error: (_, _) => crop(v.cropPath),
          data: (image) {
            if (image == null) return crop(v.cropPath);
            final preview = Center(
              child: AspectRatio(
                aspectRatio: image.$2 / image.$3,
                child: Semantics(
                  label: kind == 'f'
                      ? l.reviewFaceHighlighted
                      : l.reviewBodyHighlighted,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.memory(
                        image.$1,
                        fit: BoxFit.fill,
                        gaplessPlayback: true,
                      ),
                      IgnorePointer(
                        child: CustomPaint(
                          key: Key('highlight-$kind-$id'),
                          painter: ReviewHighlightPainter(
                            Rect.fromLTWH(v.x, v.y, v.w, v.h),
                            label: label
                                ? (kind == 'f' ? l.reviewFace : l.reviewBody)
                                : '',
                            isFace: kind == 'f',
                            outline: v.outline,
                          ),
                        ),
                      ),
                      if (inset && v.cropPath != null)
                        Positioned(
                          right: 8,
                          bottom: 8,
                          width: 76,
                          height: kind == 'f' ? 76 : 104,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.white, width: 2),
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: const [
                                BoxShadow(blurRadius: 6, color: Colors.black45),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: CropImage(
                                path: v.cropPath,
                                cacheWidth: 240,
                                placeholderIcon: placeholder,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
            return inlinePreview
                ? preview
                : ImageExpand(
                    source: ImagePreviewSource.asset(v.assetId!),
                    onExpand:
                        onExpand ??
                        () =>
                            openReviewMedia(context, [ReviewTarget(kind, id)]),
                    child: preview,
                  );
          },
        );
      },
    );
  }
}
