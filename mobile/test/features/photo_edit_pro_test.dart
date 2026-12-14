import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:antigravity_mobile/data/api/dtos/jobs.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/api/mobile_api.dart';
import 'package:antigravity_mobile/data/api/studio_api.dart';
import 'package:antigravity_mobile/domain/jobs/job_tracker.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/features/photo_edit/mask_builder.dart';
import 'package:antigravity_mobile/features/photo_edit/photo_edit_screen.dart';
import 'package:antigravity_mobile/features/photo_edit/selection_model.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:antigravity_mobile/studio_providers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/fixtures.dart';

class _FakeEditStudioApi extends FakeMobileApi implements StudioApi {
  _FakeEditStudioApi(this.resultBytes);

  final Uint8List resultBytes;
  final createdRequests = <Map<String, dynamic>>[];
  final uploadedBlobs = <String, int>{};

  @override
  String get serverId => testSession.serverId;

  @override
  Future<({bool exists, int offset})> blobOffset(String sha256) async {
    final size = uploadedBlobs[sha256];
    return (exists: size != null, offset: size ?? 0);
  }

  @override
  Future<int> uploadChunk(
    String sha256,
    Uint8List bytes,
    int offset,
    int total,
  ) async {
    uploadedBlobs[sha256] = total;
    return total;
  }

  @override
  Future<StudioJobStatus> createStudioJob(Map<String, dynamic> request) async {
    createdRequests.add(request);
    return StudioJobStatus.fromJson({
      'job_id': 'remote_${createdRequests.length}',
      'status': 'completed',
      'progress': 1.0,
    });
  }

  @override
  Future<StudioJobStatus> studioJob(String id) async => StudioJobStatus.fromJson(
    {'job_id': id, 'status': 'completed', 'progress': 1.0},
  );

  @override
  Future<StudioJobStatus> controlStudioJob(
    String id, {
    required bool resume,
  }) async => StudioJobStatus.fromJson({
    'job_id': id,
    'status': resume ? 'running' : 'paused',
    'progress': 0.5,
  });

  @override
  Stream<StudioJobStatus> studioEvents(String id) => const Stream.empty();

  @override
  Future<StudioResultFile> studioResult(String id) async =>
      StudioResultFile.fromJson({
        'name': 'result.png',
        'mime': 'image/png',
        'size': resultBytes.length,
        'sha256': sha256.convert(resultBytes).toString(),
      });

  @override
  Future<void> downloadStudioResult(String id, String name, File target) async {
    await target.writeAsBytes(resultBytes);
  }

  @override
  Future<void> deleteVideoJob(String id) async {}

  @override
  Future<VideoJobStatus> createVideoJob(Map<String, dynamic> request) =>
      throw UnimplementedError();

  @override
  Future<VideoJobStatus> videoJob(String id) => throw UnimplementedError();

  @override
  Future<VideoJobStatus> controlVideoJob(String id, {required bool resume}) =>
      throw UnimplementedError();

  @override
  Future<VideoResultFile> videoResult(String id) => throw UnimplementedError();

  @override
  Future<void> downloadVideoResult(String id, File target) =>
      throw UnimplementedError();
}

Capabilities _proCapabilities() {
  final json = fixture('Capabilities.photo_edit_models');
  final engines = Map<String, dynamic>.from(json['engines'] as Map);
  engines['photo_edit_upscale'] = true;
  engines['photo_edit_watermark'] = true;
  engines['photo_edit_person_mask'] = true;
  engines['photo_edit_pro_remove'] = true;
  json['engines'] = engines;
  return Capabilities.fromJson(json);
}

Future<Uint8List> _makeSolidPng(
  int w,
  int h,
  Color bg, {
  Rect? innerRect,
  Color? innerColor,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
  );
  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = bg,
  );
  if (innerRect != null && innerColor != null) {
    canvas.drawRect(innerRect, Paint()..color = innerColor);
  }
  final picture = recorder.endRecording();
  final img = await picture.toImage(w, h);
  picture.dispose();
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return bytes!.buffer.asUint8List();
}

Future<void> _pumpReadyEditor(
  WidgetTester tester, {
  required TestEnv env,
  required Capabilities caps,
  required Uint8List photoBytes,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...env.overrides,
        serverStatusProvider.overrideWith(
          (ref) => Stream.value(ServerReady(caps)),
        ),
        studioKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
        jobTrackerProvider.overrideWith((ref) {
          final tracker = JobTracker(
            repository: ref.watch(studioRepositoryProvider),
            api: () => ref.read(studioApiProvider),
            keepAlive: const NoKeepAlive(),
            onCompleted: (_) async {},
          );
          ref.onDispose(tracker.dispose);
          return tracker;
        }),
      ],
      child: MaterialApp(home: PhotoEditScreen(initialPhotoBytes: photoBytes)),
    ),
  );
  await tester.runAsync(() async {
    for (var i = 0; i < 40; i++) {
      await tester.pump();
      if (tester.any(find.byKey(const Key('photo-edit-canvas')))) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  await tester.pump();
}

Future<void> _submitAndWaitForResult(WidgetTester tester) async {
  await tester.runAsync(() async {
    await tester.tap(find.byKey(const Key('generate-button')));
    for (var i = 0; i < 80; i++) {
      await tester.pump();
      if (tester.any(find.byKey(const Key('edit-result-button')))) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  });
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PhotoEditMaskResult and Engines pro flags decode cleanly', () {
    final res = PhotoEditMaskResult.fromJson({
      'mask_png_b64': base64Encode(tinyPng),
      'width': 1,
      'height': 1,
      'coverage': 0.125,
      'matched': true,
    });
    expect(res.maskPngBytes, equals(tinyPng));
    expect(res.width, 1);
    expect(res.height, 1);
    expect(res.coverage, closeTo(0.125, 1e-6));
    expect(res.matched, isTrue);

    final caps = _proCapabilities();
    expect(caps.engines.photoEditUpscale, isTrue);
    expect(caps.engines.photoEditWatermark, isTrue);
    expect(caps.engines.photoEditPersonMask, isTrue);
    expect(caps.engines.photoEditProRemove, isTrue);
  });

  test('SelectionModel supports maskPng strokes with Undo, Redo, and Clear', () {
    final model = SelectionModel();
    expect(model.hasSelection, isFalse);
    expect(model.canUndo, isFalse);

    model.addStroke(
      SelectionStroke(points: const [], radius: 0, maskPng: tinyPng),
    );
    expect(model.hasSelection, isTrue);
    expect(model.canUndo, isTrue);
    expect(model.canRedo, isFalse);

    model.undo();
    expect(model.hasSelection, isFalse);
    expect(model.canRedo, isTrue);

    model.redo();
    expect(model.hasSelection, isTrue);
    expect(model.canRedo, isFalse);

    model.clear();
    expect(model.hasSelection, isFalse);
    model.undo();
    expect(model.hasSelection, isTrue);
  });

  testWidgets(
    'MaskBuilder composites maskPng strokes with brush and eraser touch-ups',
    (tester) async {
      late Uint8List builtPng;
      late Uint8List rgba;

      await tester.runAsync(() async {
        final maskPng = await _makeSolidPng(
          16,
          16,
          const Color(0xFF000000),
          innerRect: const Rect.fromLTWH(2, 2, 12, 12),
          innerColor: const Color(0xFFFFFFFF),
        );
        final model = SelectionModel();
        model.addStroke(
          SelectionStroke(points: const [], radius: 0, maskPng: maskPng),
        );
        // Erase the center of the maskPng region
        model.addStroke(
          const SelectionStroke(
            points: [Offset(0.5, 0.5)],
            radius: 0.15,
            isEraser: true,
          ),
        );

        builtPng = await MaskBuilder.buildMaskPng(model, width: 16, height: 16);
        final codec = await ui.instantiateImageCodec(builtPng);
        final frame = await codec.getNextFrame();
        codec.dispose();
        final data = await frame.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        frame.image.dispose();
        rgba = data!.buffer.asUint8List();
      });

      int redAt(int x, int y) => rgba[(y * 16 + x) * 4];

      expect(redAt(0, 0), lessThan(30), reason: 'outside mask stays black');
      expect(
        redAt(3, 3),
        greaterThan(220),
        reason: 'maskPng selected pixel is white',
      );
      expect(
        redAt(8, 8),
        lessThan(30),
        reason: 'eraser clears center back to black',
      );
    },
  );

  testWidgets('switches cleanly across Remove, Watermark, Upscale, and Replace', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(411, 891);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final caps = _proCapabilities();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          serverStatusProvider.overrideWith(
            (ref) => Stream.value(ServerReady(caps)),
          ),
        ],
        child: MaterialApp(home: PhotoEditScreen(initialPhotoBytes: tinyPng)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Remove mode
    expect(find.byKey(const Key('op-remove')), findsOneWidget);
    expect(find.byKey(const Key('op-watermark')), findsOneWidget);
    expect(find.byKey(const Key('op-upscale')), findsOneWidget);
    expect(find.byKey(const Key('op-replace')), findsOneWidget);
    expect(find.byKey(const Key('tool-person-tap')), findsOneWidget);
    expect(find.byKey(const Key('remove-quality-clean')), findsOneWidget);
    expect(find.byKey(const Key('remove-quality-pro')), findsOneWidget);
    expect(find.text('PRO'), findsOneWidget);

    // Watermark mode
    await tester.tap(find.byKey(const Key('op-watermark')));
    await tester.pump();
    expect(find.byKey(const Key('tool-watermark-box')), findsOneWidget);
    expect(find.byKey(const Key('watermark-auto-detect')), findsOneWidget);
    expect(find.byKey(const Key('tool-brush')), findsOneWidget);
    expect(find.byKey(const Key('tool-eraser')), findsOneWidget);

    // Upscale mode (mask-free UI)
    await tester.tap(find.byKey(const Key('op-upscale')));
    await tester.pump();
    expect(find.byKey(const Key('tool-brush')), findsNothing);
    expect(find.byKey(const Key('edit-undo')), findsNothing);
    expect(find.byKey(const Key('upscale-factor-2')), findsOneWidget);
    expect(find.byKey(const Key('upscale-factor-4')), findsOneWidget);
    expect(find.byKey(const Key('upscale-preset-photo')), findsOneWidget);
    expect(find.byKey(const Key('upscale-preset-anime')), findsOneWidget);
    expect(find.byKey(const Key('face-enhance-off')), findsOneWidget);
    expect(find.byKey(const Key('face-enhance-natural')), findsOneWidget);
    expect(find.byKey(const Key('face-enhance-strong')), findsOneWidget);
    final generateBtn = tester.widget<FilledButton>(
      find.byKey(const Key('generate-button')),
    );
    expect(generateBtn.onPressed, isNotNull);

    // Replace mode
    await tester.tap(find.byKey(const Key('op-replace')));
    await tester.pump();
    expect(find.byKey(const Key('instruction-input')), findsOneWidget);
    expect(find.byKey(const Key('tool-brush')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Upscale submits maskless job, displays split slider, and Edit result chains',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(411, 891);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      late Uint8List photo;
      late Uint8List result;
      await tester.runAsync(() async {
        photo = await _makeSolidPng(32, 32, const Color(0xFF335577));
        result = await _makeSolidPng(64, 64, const Color(0xFF44AA66));
      });
      final api = _FakeEditStudioApi(result);
      final env = TestEnv(session: testSession, api: api);
      addTearDown(() => env.dispose(tester));

      await _pumpReadyEditor(
        tester,
        env: env,
        caps: _proCapabilities(),
        photoBytes: photo,
      );

      await tester.tap(find.byKey(const Key('op-upscale')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('upscale-factor-4')));
      await tester.tap(find.byKey(const Key('upscale-preset-anime')));
      await tester.tap(find.byKey(const Key('face-enhance-strong')));
      await tester.pump();

      await _submitAndWaitForResult(tester);

      expect(api.createdRequests, hasLength(1));
      final req = api.createdRequests.single;
      expect(req['type'], 'edit_image');
      expect((req['inputs'] as Map).keys, equals(['image']));
      expect(req['params'], {
        'operation': 'upscale',
        'upscale_factor': 4,
        'upscale_preset': 'anime',
        'face_enhance': 'strong',
      });

      // Interactive Before / After split slider & Save Copy + Edit result
      expect(find.byKey(const Key('before-after-slider')), findsOneWidget);
      expect(find.byKey(const Key('before-after-handle')), findsOneWidget);
      expect(find.byKey(const Key('save-copy-button')), findsOneWidget);
      expect(find.byKey(const Key('edit-result-button')), findsOneWidget);

      await tester.drag(
        find.byKey(const Key('before-after-slider')),
        const Offset(80, 0),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Chain result back into editor
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('edit-result-button')));
        for (var i = 0; i < 40; i++) {
          await tester.pump();
          if (tester.any(find.byKey(const Key('photo-edit-canvas')))) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();
      expect(find.byKey(const Key('photo-edit-canvas')), findsOneWidget);
      expect(find.byKey(const Key('before-after-slider')), findsNothing);
    },
  );

  testWidgets(
    'Remove personTap calls photoEditMask, supports Undo/Redo, and sends remove_quality',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(411, 891);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      late Uint8List photo;
      late Uint8List mask;
      await tester.runAsync(() async {
        photo = await _makeSolidPng(32, 32, const Color(0xFF223344));
        mask = await _makeSolidPng(
          32,
          32,
          const Color(0xFF000000),
          innerRect: const Rect.fromLTWH(8, 8, 16, 16),
          innerColor: const Color(0xFFFFFFFF),
        );
      });
      final api = _FakeEditStudioApi(photo)
        ..photoEditMaskResult = PhotoEditMaskResult(
          maskPngBytes: mask,
          width: 32,
          height: 32,
          coverage: 0.25,
          matched: true,
        );
      final env = TestEnv(session: testSession, api: api);
      addTearDown(() => env.dispose(tester));

      await _pumpReadyEditor(
        tester,
        env: env,
        caps: _proCapabilities(),
        photoBytes: photo,
      );

      await tester.tap(find.byKey(const Key('tool-person-tap')));
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('photo-edit-canvas')));
        for (var i = 0; i < 40; i++) {
          await tester.pump();
          if (api.photoEditMaskCalls.isNotEmpty &&
              tester
                      .widget<FilledButton>(
                        find.byKey(const Key('generate-button')),
                      )
                      .onPressed !=
                  null) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();

      expect(api.photoEditMaskCalls, hasLength(1));
      expect(api.photoEditMaskCalls.single.mode, 'person_tap');
      expect(api.photoEditMaskCalls.single.point, isNotNull);

      // Undo disables generate, Redo re-enables
      await tester.tap(find.byKey(const Key('edit-undo')));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('generate-button')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('edit-redo')));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('generate-button')))
            .onPressed,
        isNotNull,
      );

      // Select Pro (SDXL) quality and submit
      await tester.tap(find.byKey(const Key('remove-quality-pro')));
      await tester.pump();
      await _submitAndWaitForResult(tester);

      expect(api.createdRequests, hasLength(1));
      final req = api.createdRequests.single;
      expect((req['inputs'] as Map).containsKey('mask'), isTrue);
      expect((req['params'] as Map)['operation'], 'remove');
      expect((req['params'] as Map)['remove_quality'], 'pro');
    },
  );

  testWidgets(
    'Watermark Auto-Detect and Smart Box call photoEditMask and submit watermark job',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(411, 891);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      late Uint8List photo;
      late Uint8List mask;
      await tester.runAsync(() async {
        photo = await _makeSolidPng(40, 40, const Color(0xFF556677));
        mask = await _makeSolidPng(
          40,
          40,
          const Color(0xFF000000),
          innerRect: const Rect.fromLTWH(20, 28, 16, 8),
          innerColor: const Color(0xFFFFFFFF),
        );
      });
      final api = _FakeEditStudioApi(photo)
        ..photoEditMaskResult = PhotoEditMaskResult(
          maskPngBytes: mask,
          width: 40,
          height: 40,
          coverage: 0.08,
          matched: true,
        );
      final env = TestEnv(session: testSession, api: api);
      addTearDown(() => env.dispose(tester));

      await _pumpReadyEditor(
        tester,
        env: env,
        caps: _proCapabilities(),
        photoBytes: photo,
      );

      await tester.tap(find.byKey(const Key('op-watermark')));
      await tester.pump();

      // 1. Auto-Detect
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('watermark-auto-detect')));
        for (var i = 0; i < 40; i++) {
          await tester.pump();
          if (api.photoEditMaskCalls.isNotEmpty &&
              tester
                      .widget<FilledButton>(
                        find.byKey(const Key('generate-button')),
                      )
                      .onPressed !=
                  null) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();
      expect(api.photoEditMaskCalls.single.mode, 'watermark_auto');

      // Clear and test Smart Box drag
      await tester.tap(find.byKey(const Key('edit-clear')));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('generate-button')))
            .onPressed,
        isNull,
      );

      await tester.runAsync(() async {
        final canvasCenter = tester.getCenter(
          find.byKey(const Key('photo-edit-canvas')),
        );
        final gesture = await tester.startGesture(
          canvasCenter - const Offset(50, 40),
        );
        await tester.pump();
        await gesture.moveTo(canvasCenter);
        await tester.pump();
        await gesture.moveTo(canvasCenter + const Offset(50, 40));
        await tester.pump();
        await gesture.up();
        await tester.pump();
        for (var i = 0; i < 40; i++) {
          await tester.pump();
          if (api.photoEditMaskCalls.length >= 2 &&
              tester
                      .widget<FilledButton>(
                        find.byKey(const Key('generate-button')),
                      )
                      .onPressed !=
                  null) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();

      expect(api.photoEditMaskCalls, hasLength(2));
      expect(api.photoEditMaskCalls.last.mode, 'watermark_roi');
      final roi = api.photoEditMaskCalls.last.roi;
      expect(roi, isNotNull);
      expect(roi!.width, greaterThan(0.05));
      expect(roi.height, greaterThan(0.05));

      await _submitAndWaitForResult(tester);
      expect(api.createdRequests, hasLength(1));
      final req = api.createdRequests.single;
      expect((req['inputs'] as Map).containsKey('mask'), isTrue);
      expect((req['params'] as Map)['operation'], 'watermark');
    },
  );
}
