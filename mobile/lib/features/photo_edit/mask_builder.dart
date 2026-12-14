import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';

import 'selection_model.dart';

class MaskBuilder {
  /// Builds a PNG mask where selected pixels are 255 (white) and unselected pixels are 0 (black).
  static Future<Uint8List> buildMaskPng(
    SelectionModel model, {
    required int width,
    required int height,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );

    // Initial background: solid black (0)
    final bgPaint = Paint()..color = const Color(0xFF000000);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      bgPaint,
    );

    final fgPaint = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final eraserPaint = Paint()
      ..color = const Color(0xFF000000)
      ..blendMode = BlendMode.src
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final fillPaint = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..style = PaintingStyle.fill;

    final fillEraser = Paint()
      ..color = const Color(0xFF000000)
      ..blendMode = BlendMode.src
      ..style = PaintingStyle.fill;

    final maskImageAddPaint = Paint()
      ..filterQuality = FilterQuality.none
      ..colorFilter = const ColorFilter.matrix(<double>[
        0, 0, 0, 0, 255, // R' = 255
        0, 0, 0, 0, 255, // G' = 255
        0, 0, 0, 0, 255, // B' = 255
        1, 0, 0, 0, 0, // A' = R (0 for unselected black, 255 for selected white)
      ]);

    final maskImageErasePaint = Paint()
      ..filterQuality = FilterQuality.none
      ..colorFilter = const ColorFilter.matrix(<double>[
        0, 0, 0, 0, 0, // R' = 0
        0, 0, 0, 0, 0, // G' = 0
        0, 0, 0, 0, 0, // B' = 0
        1, 0, 0, 0, 0, // A' = R
      ]);

    final decodedToDispose = <ui.Image>[];
    final targetRect = Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());

    for (final stroke in model.strokes) {
      ui.Image? maskImg = stroke.maskImage;
      if (maskImg == null &&
          stroke.maskPng != null &&
          stroke.maskPng!.isNotEmpty) {
        final codec = await ui.instantiateImageCodec(stroke.maskPng!);
        final frame = await codec.getNextFrame();
        codec.dispose();
        maskImg = frame.image;
        decodedToDispose.add(maskImg);
      }
      if (maskImg != null) {
        final srcRect = Rect.fromLTWH(
          0,
          0,
          maskImg.width.toDouble(),
          maskImg.height.toDouble(),
        );
        canvas.drawImageRect(
          maskImg,
          srcRect,
          targetRect,
          stroke.isEraser ? maskImageErasePaint : maskImageAddPaint,
        );
      }

      if (stroke.filledRects != null && stroke.filledRects!.isNotEmpty) {
        final p = stroke.isEraser ? fillEraser : fillPaint;
        for (final r in stroke.filledRects!) {
          canvas.drawRect(
            Rect.fromLTRB(
              r.left * width,
              r.top * height,
              r.right * width,
              r.bottom * height,
            ),
            p,
          );
        }
      }

      if (stroke.points.isNotEmpty) {
        final strokeWidth = stroke.radius * 2 * width;
        final paint = stroke.isEraser
            ? (eraserPaint..strokeWidth = strokeWidth)
            : (fgPaint..strokeWidth = strokeWidth);

        if (stroke.points.length == 1) {
          final p = Offset(
            stroke.points[0].dx * width,
            stroke.points[0].dy * height,
          );
          canvas.drawCircle(
            p,
            stroke.radius * width,
            stroke.isEraser ? fillEraser : fillPaint,
          );
        } else {
          final path = Path();
          final first = Offset(
            stroke.points[0].dx * width,
            stroke.points[0].dy * height,
          );
          path.moveTo(first.dx, first.dy);
          for (var i = 1; i < stroke.points.length; i++) {
            final pt = Offset(
              stroke.points[i].dx * width,
              stroke.points[i].dy * height,
            );
            path.lineTo(pt.dx, pt.dy);
          }
          canvas.drawPath(path, paint);
        }
      }
    }

    final picture = recorder.endRecording();
    final img = await picture.toImage(width, height);
    picture.dispose();
    for (final decoded in decodedToDispose) {
      decoded.dispose();
    }
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return byteData!.buffer.asUint8List();
  }
}
