import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';

import '../media/media_library.dart';
import '../platform/video_frames.dart';
import 'crop_cache.dart';

/// Decodes [source] once with the engine, draws each crop at its preview size
/// and encodes JPEGs in order (null for any box that fails to render/encode).
Future<List<Uint8List?>> cutCrops(
  Uint8List source,
  CropKind kind,
  List<({double x, double y, double w, double h})> boxes, {
  bool pad = true,
}) async {
  if (boxes.isEmpty) return const [];
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(source);
    image = (await codec.getNextFrame()).image;
    codec.dispose();
    codec = null;
    final results = <Uint8List?>[];
    for (final box in boxes) {
      ui.Picture? picture;
      ui.Image? out;
      try {
        final r = cropPixels(kind, box, image.width, image.height, pad: pad);
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawImageRect(
          image,
          Rect.fromLTWH(
            r.left.toDouble(),
            r.top.toDouble(),
            r.width.toDouble(),
            r.height.toDouble(),
          ),
          Rect.fromLTWH(0, 0, r.outWidth.toDouble(), r.outHeight.toDouble()),
          Paint()..filterQuality = FilterQuality.medium,
        );
        picture = recorder.endRecording();
        out = await picture.toImage(r.outWidth, r.outHeight);
        picture.dispose();
        picture = null;
        final png = await out.toByteData(format: ui.ImageByteFormat.png);
        out.dispose();
        out = null;
        if (png == null) {
          results.add(null);
          continue;
        }
        results.add(
          await FlutterImageCompress.compressWithList(
            png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
            minWidth: r.outWidth,
            minHeight: r.outHeight,
            quality: 85,
            format: CompressFormat.jpeg,
          ),
        );
      } catch (_) {
        results.add(null);
      } finally {
        picture?.dispose();
        out?.dispose();
      }
    }
    return results;
  } catch (_) {
    return List<Uint8List?>.filled(boxes.length, null);
  } finally {
    codec?.dispose();
    image?.dispose();
  }
}

/// Decodes [source] with the engine, draws the crop at its preview size and encodes a JPEG.
Future<Uint8List?> cutCrop(
  Uint8List source,
  CropKind kind,
  ({double x, double y, double w, double h}) box, {
  bool pad = true,
}) async {
  final results = await cutCrops(source, kind, [box], pad: pad);
  return results.isEmpty ? null : results.first;
}

/// Originals as the scan analysed them: photos through the same upright preview the Review viewer
/// draws its boxes on, video frames through the scan's own decoder (it reopens per video, so a
/// running scan only pays one reopen).
OriginalLoader originalLoader(MediaLibrary media, LocalVideoFrames? frames) =>
    (assetId, video, timestampMs) async {
      if (!video) return media.viewerImage(assetId, maxSide: 2048);
      if (frames == null) return null;
      final out = await frames.frames(assetId, [timestampMs ?? 0]);
      return out.isEmpty ? null : out.first;
    };
