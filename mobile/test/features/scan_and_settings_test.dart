// S05 Sources & scan (progress card, album picker), S24 Settings (library part), S26 Backup and the
// new Home tiles.

import 'dart:async';
import 'dart:typed_data';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/grouping.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/media/media_library.dart';
import 'package:antigravity_mobile/data/media/scan_scope.dart';
import 'package:antigravity_mobile/domain/scan/glint_backfill.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/domain/sensitive/embedding_backfill.dart';
import 'package:antigravity_mobile/features/scan/scan_progress_card.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/fixtures.dart';
import '../support/harness.dart';
import '../support/seed.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

Future<void> _openSection(WidgetTester tester, String id) async {
  final section = find.byKey(Key(id));
  await tester.scrollUntilVisible(
    section,
    160,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(section);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tapAt(tester.getTopLeft(section) + const Offset(120, 28));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _open(
  WidgetTester tester,
  TestEnv env,
  String location, {
  ScanProgress? progress,
}) async {
  await env.pump(
    tester,
    settle: progress?.isActive != true,
    extra: [
      initialLocationProvider.overrideWithValue(location),
      if (progress != null)
        scanProgressProvider.overrideWith((ref) => Stream.value(progress)),
    ],
  );
  if (progress?.isActive == true) {
    await tester.pump(const Duration(milliseconds: 100));
  } else {
    await _settle(tester);
  }
}

void main() {
  appTest('shows cumulative video counts across the selected albums', (
    tester,
    env,
  ) async {
    AssetInfo video(String id, int? seconds) => AssetInfo(
      id: id,
      kind: 'video',
      durationMs: seconds == null ? null : seconds * 1000,
      width: 1200,
      height: 800,
      modifiedAt: 1000,
      takenAt: 1000,
    );
    final short = video('short', 299);
    env.library.addAlbum(const AlbumInfo(id: 'a', name: 'Camera', count: 3), [
      short,
      video('at-ten', 600),
      video('unknown', null),
    ]);
    env.library.addAlbum(
      const AlbumInfo(id: 'b', name: 'Downloads', count: 2),
      [short, video('six-minutes', 360)],
    );
    env.library.addAlbum(const AlbumInfo(id: 'c', name: 'Other', count: 1), [
      video('unselected', 1),
    ]);
    await AppSettings(env.db).setAlbumIds(['a', 'b']);
    await _open(tester, env, '/sources');
    final videos = find.byKey(const Key('scan-media-videos'));
    await revealForTap(tester, videos);
    expect(find.text('All videos · 4'), findsOneWidget);
    expect(find.text('Under 5 min · 1'), findsOneWidget);
    expect(find.text('Under 10 min · 2'), findsOneWidget);
    expect(find.text('Under 15 min · 3'), findsOneWidget);
    await tester.tap(videos);
    await _settle(tester);
    final duration = find.byKey(const Key('scan-duration-ten'));
    await revealForTap(tester, duration);
    await tester.tap(duration);
    await _settle(tester);
    final settings = await env.settingsSnapshot();
    expect(settings.mediaType, ScanMediaType.videos);
    expect(settings.videoDurationLimit, VideoDurationLimit.ten);
    final photos = find.byKey(const Key('scan-media-photos'));
    await revealForTap(tester, photos);
    await tester.tap(photos);
    await _settle(tester);
    expect(find.byKey(const Key('scan-duration-ten')), findsNothing);
    expect((await env.settingsSnapshot()).mediaType, ScanMediaType.photos);
  }, session: testSession);

  group('the scan progress card (every state of the scan)', () {
    appTest(
      'shows the media currently being scanned and a video frame timestamp',
      (tester, env) async {
        await _open(
          tester,
          env,
          '/sources',
          progress: const ScanProgress(
            phase: ScanPhase.running,
            total: 1,
            currentAssetId: 'video-current',
            currentKind: 'video',
            previewTimestampMs: 65000,
          ),
        );
        expect(find.byKey(const Key('scan-media-preview')), findsOneWidget);
        expect(find.text('Current video frame · 1:05'), findsOneWidget);
      },
      session: testSession,
    );

    appTest('preparing: counts the photos found so far', (tester, env) async {
      await _open(
        tester,
        env,
        '/sources',
        progress: const ScanProgress(phase: ScanPhase.preparing, found: 1234),
      );
      expect(
        find.descendant(
          of: find.byType(ScanProgressCard),
          matching: find.text('Listing your photos…'),
        ),
        findsOneWidget,
      );
      expect(find.text('1234 photos found'), findsOneWidget);
    }, session: testSession);

    appTest(
      'running: photos, faces, failures and the time left; Pause is offered',
      (tester, env) async {
        await _open(
          tester,
          env,
          '/sources',
          progress: const ScanProgress(
            phase: ScanPhase.running,
            total: 200,
            done: 40,
            failed: 2,
            facesFound: 57,
            facesLinked: 3,
            eta: Duration(minutes: 7),
          ),
        );
        expect(find.text('Scanning…'), findsOneWidget);
        expect(find.text('42 of 200 photos'), findsOneWidget);
        expect(find.text('57 new faces'), findsOneWidget);
        expect(find.text('3 seen before'), findsOneWidget);
        expect(find.text('2 photos could not be read'), findsOneWidget);
        expect(find.text('about 7 min left'), findsOneWidget);
        expect(find.byKey(const Key('scan-pause')), findsOneWidget);
        final bar = tester.widget<LinearProgressIndicator>(
          find.byKey(const Key('scan-progress-bar')),
        );
        expect(bar.value, closeTo(0.21, 1e-9));
      },
      session: testSession,
    );

    appTest('running while the PC sorts faces says so', (tester, env) async {
      await _open(
        tester,
        env,
        '/sources',
        progress: const ScanProgress(
          phase: ScanPhase.running,
          total: 10,
          done: 5,
          grouping: true,
        ),
      );
      expect(find.text('Sorting faces into people…'), findsOneWidget);
    }, session: testSession);

    appTest('waiting for a busy PC', (tester, env) async {
      await _open(
        tester,
        env,
        '/sources',
        progress: const ScanProgress(
          phase: ScanPhase.waiting,
          total: 10,
          done: 5,
          message: 'A train_lora job is running on the GPU.',
        ),
      );
      expect(find.text('Waiting for your PC…'), findsOneWidget);
      expect(
        find.text('A train_lora job is running on the GPU.'),
        findsOneWidget,
      );
    }, session: testSession);

    for (final (reason, text) in [
      (PauseReason.user, 'You paused the scan.'),
      (
        PauseReason.noAccess,
        'Photo access is off. Allow it in Android settings.',
      ),
      (
        PauseReason.pcBusy,
        "Your PC's GPU stayed busy for several minutes. Resume when its other job is done.",
      ),
      (
        PauseReason.offline,
        'The PC could not be reached. Check that the server is running on the same Wi-Fi, then resume.',
      ),
      (
        PauseReason.modelMismatch,
        'Your PC now uses a different face-recognition model than this library. Switch the PC back, or start a new library.',
      ),
    ]) {
      appTest('paused (${reason.name}): says why and offers Resume', (
        tester,
        env,
      ) async {
        await _open(
          tester,
          env,
          '/sources',
          progress: ScanProgress(
            phase: ScanPhase.paused,
            pauseReason: reason,
            total: 10,
            done: 4,
          ),
        );
        expect(find.text('Scan paused'), findsOneWidget);
        expect(find.text(text), findsOneWidget);
        expect(find.byKey(const Key('scan-resume')), findsOneWidget);
      }, session: testSession);
    }

    appTest(
      'paused because the PC revoked this phone: no Resume, it must be paired again',
      (tester, env) async {
        await _open(
          tester,
          env,
          '/sources',
          progress: const ScanProgress(
            phase: ScanPhase.paused,
            pauseReason: PauseReason.revoked,
          ),
        );
        expect(
          find.text('This phone was removed on the PC. Pair again to scan.'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('scan-resume')), findsNothing);
      },
      session: testSession,
    );

    appTest('completed: the summary and a button to the decisions waiting', (
      tester,
      env,
    ) async {
      final sara = await seedPerson(env.db, name: 'Sara');
      final face = await seedFace(env.db, seed: 1);
      await env.db
          .into(env.db.reviewMatches)
          .insert(
            ReviewMatchesCompanion.insert(
              faceId: Value(face),
              personId: sara,
              score: 0.4,
              margin: 0.1,
              decision: 'suggest',
            ),
          );
      await _open(
        tester,
        env,
        '/sources',
        progress: const ScanProgress(
          phase: ScanPhase.completed,
          total: 200,
          done: 198,
          failed: 2,
          facesFound: 310,
        ),
      );
      expect(find.text('Scan finished'), findsOneWidget);
      expect(find.text('198 photos scanned · 310 new faces'), findsOneWidget);
      expect(find.text('1 to review'), findsOneWidget);
    }, session: testSession);

    appTest('idle: nothing is shown', (tester, env) async {
      await _open(tester, env, '/sources');
      expect(find.byKey(const Key('scan-progress-card')), findsNothing);
    }, session: testSession);
  });

  group('S05 Sources', () {
    appTest('albums come from the phone; choosing them is remembered', (
      tester,
      env,
    ) async {
      env.library.addAlbum(
        const AlbumInfo(id: 'all', name: 'Recent', count: 540, isAll: true),
        syntheticAssets(1),
      );
      env.library.addAlbum(
        const AlbumInfo(id: 'cam', name: 'Camera', count: 480),
        syntheticAssets(1),
      );
      env.library.addAlbum(
        const AlbumInfo(id: 'shots', name: 'Screenshots', count: 1),
        syntheticAssets(1),
      );
      await _open(tester, env, '/sources');

      expect(find.text('All photos & videos'), findsOneWidget);
      expect(find.text('Camera'), findsOneWidget);
      expect(find.text('480 items'), findsOneWidget);
      expect(find.text('1 item'), findsOneWidget);
      await tester.scrollUntilVisible(find.byKey(const Key('scan-start')), 200);
      expect(find.text('Choose albums first'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('scan-start')))
            .onPressed,
        isNull,
      );

      await tester.scrollUntilVisible(find.byKey(const Key('album-cam')), -200);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('album-cam')));
      await _settle(tester);
      expect((await env.settingsSnapshot()).albumIds, ['cam']);
      await tester.scrollUntilVisible(find.byKey(const Key('scan-start')), 200);
      expect(find.text('Scan now'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('scan-start')))
            .onPressed,
        isNotNull,
      );

      await tester.scrollUntilVisible(find.byKey(const Key('album-cam')), -200);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('album-cam')));
      await _settle(tester);
      expect((await env.settingsSnapshot()).albumIds, isEmpty);
    }, session: testSession);

    appTest(
      'select all chooses all individual albums allowing exclusion, and deselect all clears',
      (tester, env) async {
        env.library.addAlbum(
          const AlbumInfo(id: 'all', name: 'Recent', count: 540, isAll: true),
          syntheticAssets(1),
        );
        env.library.addAlbum(
          const AlbumInfo(id: 'cam', name: 'Camera', count: 480),
          syntheticAssets(1),
        );
        env.library.addAlbum(
          const AlbumInfo(id: 'shots', name: 'Screenshots', count: 50),
          syntheticAssets(1),
        );
        env.library.addAlbum(
          const AlbumInfo(id: 'wa', name: 'WhatsApp', count: 10),
          syntheticAssets(1),
        );
        await _open(tester, env, '/sources');

        final selectAllBtn = find.byKey(const Key('albums-select-all'));
        final deselectAllBtn = find.byKey(const Key('albums-deselect-all'));

        expect(selectAllBtn, findsOneWidget);
        expect(deselectAllBtn, findsOneWidget);
        expect(tester.widget<TextButton>(selectAllBtn).onPressed, isNotNull);
        expect(tester.widget<TextButton>(deselectAllBtn).onPressed, isNull);

        // Tap "Select all": selects all individual albums (cam, shots, wa) but not "all"
        await tester.tap(selectAllBtn);
        await _settle(tester);

        expect((await env.settingsSnapshot()).albumIds, ['cam', 'shots', 'wa']);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-all')))
              .value,
          isFalse,
        );
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-cam')))
              .value,
          isTrue,
        );
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-shots')))
              .value,
          isTrue,
        );
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-wa')))
              .value,
          isTrue,
        );

        // Now selectAll is disabled because all individual albums are selected
        expect(tester.widget<TextButton>(selectAllBtn).onPressed, isNull);
        // deselectAll is enabled
        expect(tester.widget<TextButton>(deselectAllBtn).onPressed, isNotNull);

        // Exclude one album (Screenshots)
        await tester.tap(find.byKey(const Key('album-shots')));
        await _settle(tester);

        expect((await env.settingsSnapshot()).albumIds, ['cam', 'wa']);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-shots')))
              .value,
          isFalse,
        );
        // selectAll is re-enabled because not all individual albums are selected
        expect(tester.widget<TextButton>(selectAllBtn).onPressed, isNotNull);

        // Tap "Deselect all"
        await tester.tap(deselectAllBtn);
        await _settle(tester);

        expect((await env.settingsSnapshot()).albumIds, isEmpty);
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-cam')))
              .value,
          isFalse,
        );
        expect(
          tester
              .widget<CheckboxListTile>(find.byKey(const Key('album-wa')))
              .value,
          isFalse,
        );
        expect(tester.widget<TextButton>(deselectAllBtn).onPressed, isNull);
        expect(tester.widget<TextButton>(selectAllBtn).onPressed, isNotNull);
      },
      session: testSession,
    );

    appTest(
      'select all and deselect all are disabled while a scan is running',
      (tester, env) async {
        env.library.addAlbum(
          const AlbumInfo(id: 'cam', name: 'Camera', count: 480),
          syntheticAssets(1),
        );
        await _open(
          tester,
          env,
          '/sources',
          progress: const ScanProgress(
            phase: ScanPhase.running,
            total: 10,
            done: 2,
          ),
        );

        expect(
          tester
              .widget<TextButton>(find.byKey(const Key('albums-select-all')))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.byKey(const Key('albums-deselect-all')))
              .onPressed,
          isNull,
        );
      },
      session: testSession,
    );

    appTest('without photo access it explains and offers to ask again', (
      tester,
      env,
    ) async {
      env.library.access = false;
      await _open(tester, env, '/sources');
      expect(find.text('No photo access'), findsOneWidget);
      expect(find.text('Allow photo access'), findsOneWidget);
    }, session: testSession);

    appTest('the scan options are stored', (tester, env) async {
      env.library.addAlbum(
        const AlbumInfo(id: 'cam', name: 'Camera', count: 3),
        syntheticAssets(3),
      );
      await _open(tester, env, '/sources');
      await _openSection(tester, 'library-scan-section');
      await revealForTap(tester, find.byKey(const Key('scan-bodies')));
      await tester.tap(find.byKey(const Key('scan-bodies')));
      await _settle(tester);
      expect((await env.settingsSnapshot()).scanBodies, isFalse);
    }, session: testSession);

    appTest(
      'adaptive video sampling is enabled by default and manual sampling is optional',
      (tester, env) async {
        await env.db.putSetting(SettingKeys.videoScanMode, 'detailed');
        await _open(tester, env, '/sources');
        expect((await env.settingsSnapshot()).adaptiveVideoSampling, isTrue);
        expect(find.byKey(const Key('video-frame-interval')), findsNothing);
        await _openSection(tester, 'library-scan-section');
        final automatic = find.byKey(const Key('adaptive-video-sampling'));
        await revealForTap(tester, automatic);
        await tester.tap(automatic);
        await _settle(tester);
        expect((await env.settingsSnapshot()).adaptiveVideoSampling, isFalse);
        expect(find.byKey(const Key('video-frame-interval')), findsOneWidget);
      },
      session: testSession,
    );
  });

  group('S24 Settings', () {
    appTest('quick faces action confirms and starts the face refresh scan', (
      tester,
      env,
    ) async {
      final caps = fixture('Capabilities.idle');
      (caps['engines'] as Map)['face_only_scan'] = true;
      env.api.capabilities_ = Capabilities.fromJson(caps);
      env.api.analyzeResult = analysis();
      await seedMedia(env.db);
      await _open(tester, env, '/settings/library');
      await _openSection(tester, 'library-matching-section');
      final tile = find.byKey(const Key('settings-quick-face-scan'));
      await revealForTap(tester, tile);
      final engine = ProviderScope.containerOf(
        tester.element(tile),
      ).read(scanEngineProvider);
      await tester.tap(tile);
      await _settle(tester);
      expect(
        find.textContaining('Short appearances between video samples'),
        findsOneWidget,
      );
      expect(env.api.analyzeCalls, isEmpty);
      await tester.tap(find.text('Start face scan'));
      for (
        var i = 0;
        i < 60 && engine.progress.phase != ScanPhase.completed;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(engine.progress.phase, ScanPhase.completed);
      expect(engine.progress.refreshingFaces, isTrue);
      expect(env.api.analyzeOptions.single.facesOnly, isTrue);
    }, session: testSession);

    appTest(
      'library repair confirms before starting the photos and videos queue',
      (tester, env) async {
        final caps = fixture('Capabilities.idle');
        (caps['engines'] as Map)['character_library_repair'] = true;
        env.api.capabilities_ = Capabilities.fromJson(caps);
        env.api.analyzeResult = analysis();
        final person = await seedPerson(env.db, name: 'Sara');
        final media = await seedMedia(env.db);
        await seedFace(env.db, mediaId: media, personId: person);
        await _open(tester, env, '/settings/library');
        await _openSection(tester, 'library-matching-section');
        final entry = find.byKey(const Key('settings-grouping-repair'));
        final tile = find.byKey(
          const Key('settings-repair-library-identities'),
        );
        await revealForTap(tester, entry);
        await tester.tap(entry);
        await _settle(tester);
        await tester.tap(tile);
        await _settle(tester);
        expect(
          find.textContaining('Detailed video analysis can take time'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await _settle(tester);
        expect(env.api.analyzeCalls, isEmpty);

        final engine = ProviderScope.containerOf(
          tester.element(entry),
        ).read(scanEngineProvider);
        await tester.tap(entry);
        await _settle(tester);
        await tester.tap(tile);
        await _settle(tester);
        await tester.tap(find.text('Start library repair'));
        for (
          var i = 0;
          i < 100 && engine.progress.phase != ScanPhase.completed;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(engine.progress.phase, ScanPhase.completed);
        expect(env.api.analyzeCalls, hasLength(1));
        await revealForTap(
          tester,
          find.byKey(const Key('scan-progress-card')),
          delta: -180,
        );
        expect(find.text('Library repair complete'), findsOneWidget);
        await tester.pump(const Duration(seconds: 11));
        await _settle(tester);
      },
      session: testSession,
    );

    appTest('regroup explains what is kept and only runs after confirmation', (
      tester,
      env,
    ) async {
      await _open(tester, env, '/settings/library');
      await _openSection(tester, 'library-matching-section');
      final entry = find.byKey(const Key('settings-grouping-repair'));
      final tile = find.byKey(const Key('settings-regroup-library'));
      final rescan = find.byKey(
        const Key('settings-repair-library-identities'),
      );
      await revealForTap(tester, entry);
      expect(tile, findsNothing);
      expect(rescan, findsNothing);
      await tester.tap(entry);
      await _settle(tester);
      expect(tile, findsOneWidget);
      expect(rescan, findsOneWidget);
      await tester.tap(find.byKey(const Key('sheet-close')));
      await _settle(tester);
      expect(env.api.groupingCalls, isEmpty);
      expect(env.api.analyzeCalls, isEmpty);

      await tester.tap(entry);
      await _settle(tester);
      await tester.tap(tile);
      await _settle(tester);
      expect(find.textContaining('Named people, Characters'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(env.api.groupingCalls, isEmpty);

      env.api.groupingHandler = (request) =>
          GroupingPlanResponse(mode: request.mode);
      await tester.tap(entry);
      await _settle(tester);
      await tester.tap(tile);
      await _settle(tester);
      await tester.tap(find.text('Regroup library'));
      await _settle(tester);
      expect(env.api.groupingCalls.map((r) => r.strictness), [
        'auto',
        'character',
      ]);
      expect(env.api.analyzeCalls, isEmpty);
      expect(find.textContaining('Grouping rebuilt.'), findsOneWidget);
    }, session: testSession);

    appTest(
      'Sort now stays visible while the PC works and can retry after a failed request',
      (tester, env) async {
        final person = await seedPerson(env.db);
        final face = await seedFace(env.db);
        final pending = Completer<GroupingPlanResponse>();
        env.api.groupingHandler = (_) => pending.future;
        await _open(tester, env, '/settings/library');
        await _openSection(tester, 'library-maintenance-section');
        final button = find.byKey(const Key('settings-sort-now'));
        await revealForTap(tester, button);
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        expect(tester.widget<ListTile>(button).onTap, isNull);
        expect(
          find.descendant(of: button, matching: find.text('Sorting faces…')),
          findsOneWidget,
        );
        expect(env.api.groupingCalls, isNotEmpty);

        env.api.groupingHandler = (request) => GroupingPlanResponse(
          mode: request.mode,
          assignments: [
            if (request.mode == 'apply' &&
                request.pending.any((f) => f.id == face))
              FaceAssignment(
                faceId: face,
                personId: person,
                score: 0.9,
                margin: 0.5,
                decision: 'auto',
              ),
          ],
        );
        pending.completeError(ApiException.timeout());
        await _settle(tester);
        expect(find.text('The PC did not answer in time.'), findsOneWidget);
        expect(tester.widget<ListTile>(button).onTap, isNotNull);

        await tester.tap(button);
        await _settle(tester);
        expect(find.textContaining('Assigned 1 faces'), findsOneWidget);
        expect(
          (await env.db.select(env.db.faces).get()).single.personId,
          person,
        );
      },
      session: testSession,
    );

    for (final scanning in [false, true]) {
      appTest(
        'missing outlines are counted and retry respects an active scan ($scanning)',
        (tester, env) async {
          final mediaId = await seedMedia(env.db);
          await env.db
              .into(env.db.mediaDetections)
              .insert(
                MediaDetectionsCompanion.insert(
                  mediaId: mediaId,
                  kind: 'b',
                  refId: 99,
                  x: 0.1,
                  y: 0.1,
                  w: 0.2,
                  h: 0.2,
                ),
              );
          await _open(
            tester,
            env,
            '/settings/library',
            progress: ScanProgress(
              phase: scanning ? ScanPhase.running : ScanPhase.idle,
            ),
          );
          await _openSection(tester, 'library-matching-section');
          final tile = find.byKey(const Key('settings-retry-outlines'));
          if (scanning) {
            await tester.scrollUntilVisible(
              tile,
              180,
              scrollable: find.byType(Scrollable).first,
            );
            await tester.pump(const Duration(milliseconds: 100));
          } else {
            await revealForTap(tester, tile);
          }
          expect(find.textContaining('1 photo waiting'), findsOneWidget);
          final button = tester.widget<TextButton>(
            find.descendant(of: tile, matching: find.byType(TextButton)),
          );
          expect(button.onPressed, scanning ? isNull : isNotNull);
        },
        session: testSession,
      );
    }

    appTest(
      'grouping is automatic (no strictness to pick) and the quality gate is saved',
      (tester, env) async {
        await _open(tester, env, '/settings/library');
        await _openSection(tester, 'library-matching-section');
        expect(
          find.textContaining('Matching adapts to each detection'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('strictness')), findsNothing);
        expect(find.text('Strict'), findsNothing);

        await tester.drag(find.byType(ListView).first, const Offset(0, 600));
        await _settle(tester);
        await _openSection(tester, 'library-scan-section');
        final slider = find.byKey(const Key('quality-gate'));
        await tester.scrollUntilVisible(
          slider,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await _settle(tester);
        await tester.drag(slider, const Offset(200, 0));
        await _settle(tester);
        final gate = (await env.settingsSnapshot()).qualityGate;
        expect(
          gate,
          greaterThan(0.40),
          reason: 'dragging right raises the minimum quality',
        );
        expect(gate, lessThanOrEqualTo(0.80));
      },
      session: testSession,
    );

    appTest('it links to Sources, to Backup and shows the paired PC', (
      tester,
      env,
    ) async {
      await _open(tester, env, '/settings');
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-pc')),
        200,
      );
      expect(find.text('RTX-PC'), findsOneWidget);
      expect(find.text('192.168.1.20:8443'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('settings-backup')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-backup')));
      await _settle(tester);
      expect(find.text('Backup & restore'), findsWidgets);
    }, session: testSession);
  });

  group('S26 Backup', () {
    appTest('an empty library has nothing to back up yet', (tester, env) async {
      await _open(tester, env, '/backup');
      expect(find.text('No backup yet'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('backup-export')))
            .onPressed,
        isNull,
      );
      await revealForTap(
        tester,
        find.text(
          'Backups are encrypted by default. Keep the password safe; it is never stored by the app. Older unencrypted backups can still be restored.',
        ),
      );
      expect(
        find.text(
          'Backups are encrypted by default. Keep the password safe; it is never stored by the app. Older unencrypted backups can still be restored.',
        ),
        findsOneWidget,
      );
    }, session: testSession);

    appTest('a library can be backed up, and the last backup time is shown', (
      tester,
      env,
    ) async {
      await seedFace(env.db, seed: 1);
      await env.db.putSetting(
        'backup.last_at',
        '${DateTime(2026, 10, 1, 9, 5).millisecondsSinceEpoch}',
      );
      await _open(tester, env, '/backup');
      expect(find.textContaining('Last backup'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('backup-export')))
            .onPressed,
        isNotNull,
      );
      expect(find.text('0 people · 1 faces · 0 photos'), findsOneWidget);
    }, session: testSession);
  });

  group('Home', () {
    appTest(
      'offers to scan, lists what needs a decision, and nags about a missing backup',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, seed: 1);
        final loose = await seedFace(env.db, seed: 2);
        await env.db
            .into(env.db.reviewMatches)
            .insert(
              ReviewMatchesCompanion.insert(
                faceId: Value(loose),
                personId: sara,
                score: 0.4,
                margin: 0.1,
                decision: 'suggest',
              ),
            );
        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/home')],
        );
        await _settle(tester);

        expect(find.byKey(const Key('scan-library')), findsOneWidget);
        expect(find.text('1 decision needs you'), findsOneWidget);
        await revealForTap(tester, find.byKey(const Key('backup-reminder')));
        expect(find.byKey(const Key('backup-reminder')), findsOneWidget);
        expect(find.text('You have never made a backup'), findsOneWidget);

        await revealForTap(
          tester,
          find.byKey(const Key('needs-review')),
          delta: -180,
        );
        await tester.tap(find.byKey(const Key('needs-review')));
        await _settle(tester);
        expect(find.text('Quick review'), findsOneWidget);
        expect(find.text('Is this Sara?'), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'a recent backup silences the reminder; an empty library never nags',
      (tester, env) async {
        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/home')],
        );
        await _settle(tester);
        expect(
          find.byKey(const Key('backup-reminder')),
          findsNothing,
          reason: 'nothing to lose yet',
        );
        expect(find.byKey(const Key('needs-review')), findsNothing);

        await seedFace(env.db, seed: 1);
        await env.db.putSetting(
          'backup.last_at',
          '${DateTime.now().millisecondsSinceEpoch}',
        );
        await _settle(tester);
        expect(find.byKey(const Key('backup-reminder')), findsNothing);
      },
      session: testSession,
    );

    appTest('"Scan library" opens Sources', (tester, env) async {
      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/home')],
      );
      await tester.tap(find.byKey(const Key('scan-library')));
      await _settle(tester);
      expect(find.text('Library & scanning'), findsWidgets);
      expect(find.text('Albums to scan'), findsOneWidget);
    }, session: testSession);
  });

  group('GlintR100 settings upgrade tile', () {
    appTest(
      'shows upgraded count, ready badge, and runs batched backfill on tap',
      (tester, env) async {
        final capsJson = Map<String, dynamic>.from(
          fixture('Capabilities.idle'),
        );
        capsJson['engines'] = {
          ...Map<String, dynamic>.from(capsJson['engines'] as Map),
          'face_glint_v2': true,
        };
        env.api.capabilities_ = Capabilities.fromJson(capsJson);

        final mId = await seedMedia(env.db);
        final f1 = await seedFace(env.db, mediaId: mId, seed: 1);
        final f2 = await seedFace(env.db, mediaId: mId, seed: 2);
        late final String p1;
        late final String p2;
        await tester.runAsync(() async {
          p1 = await env.files.writeFaceCrop(
            f1,
            Uint8List.fromList([0xFF, 0xD8, 1, 0xFF, 0xD9]),
          );
          p2 = await env.files.writeFaceCrop(
            f2,
            Uint8List.fromList([0xFF, 0xD8, 2, 0xFF, 0xD9]),
          );
        });
        await (env.db.update(env.db.faces)..where((f) => f.id.equals(f1)))
            .write(FacesCompanion(cropPath: Value(p1)));
        await (env.db.update(env.db.faces)..where((f) => f.id.equals(f2)))
            .write(FacesCompanion(cropPath: Value(p2)));

        await _open(tester, env, '/sources');
        await _openSection(tester, 'library-matching-section');

        final card = find.byKey(const Key('settings-glint-upgrade'));
        await revealForTap(tester, card);
        expect(card, findsOneWidget);
        expect(find.text('Face accuracy boost'), findsOneWidget);
        expect(
          find.descendant(of: card, matching: find.text('Ready')),
          findsOneWidget,
        );
        expect(find.text('0 / 2 upgraded'), findsOneWidget);

        final startBtn = find.byKey(const Key('settings-glint-start'));
        await revealForTap(tester, startBtn);
        await tester.tap(startBtn);
        await tester.pump();
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          final done = await tester.runAsync(() async {
            final row = await env.db
                .customSelect(
                  'SELECT COUNT(*) AS n FROM faces WHERE glint_embedding IS NOT NULL',
                  readsFrom: {env.db.faces},
                )
                .getSingle();
            return env.api.glintBatchCalls.isNotEmpty &&
                row.read<int>('n') == 2;
          });
          if (done == true) break;
        }
        await _settle(tester);

        expect(env.api.glintBatchCalls.length, 1);
        expect(env.api.glintBatchCalls.single.crops.length, 2);
        expect(find.text('All 2 faces upgraded'), findsOneWidget);
        expect(
          find.byKey(const Key('settings-glint-magic-organize')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings-magic-organize')),
          findsOneWidget,
        );
      },
      session: testSession,
    );

    appTest(
      'shows skipped hint and Retry skipped action when remaining items are permanently unavailable',
      (tester, env) async {
        final capsJson = Map<String, dynamic>.from(
          fixture('Capabilities.idle'),
        );
        capsJson['engines'] = {
          ...Map<String, dynamic>.from(capsJson['engines'] as Map),
          'face_glint_v2': true,
          'sensitive_detection': true,
          'body_embeddings': true,
        };
        env.api.capabilities_ = Capabilities.fromJson(capsJson);

        final mOk = await seedMedia(env.db, asset: 'photo-ok');
        final mSkipped = await seedMedia(env.db, asset: 'photo-skipped');
        await (env.db.update(env.db.media)..where((m) => m.id.equals(mOk)))
            .write(
              const MediaCompanion(
                sensitiveVersion: Value(1),
                bodyEmbeddingVersion: Value(bodyEmbeddingModelVersion),
              ),
            );
        await (env.db.update(env.db.media)
              ..where((m) => m.id.equals(mSkipped)))
            .write(
              const MediaCompanion(
                sensitiveVersion: Value(bodyUpgradeUnavailableVersion),
                bodyEmbeddingVersion: Value(bodyUpgradeUnavailableVersion),
              ),
            );

        final fOk = await seedFace(env.db, mediaId: mOk, seed: 1);
        final fSkipped = await seedFace(env.db, mediaId: mSkipped, seed: 2);
        await (env.db.update(env.db.faces)..where((f) => f.id.equals(fOk)))
            .write(
              FacesCompanion(
                cropPath: Value('faces/$fOk.jpg'),
                glintEmbedding: Value(Uint8List(2048)),
                glintModelId: const Value(glintModelId),
              ),
            );
        await (env.db.update(env.db.faces)..where((f) => f.id.equals(fSkipped)))
            .write(
              FacesCompanion(
                cropPath: Value('faces/$fSkipped.jpg'),
                glintModelId: const Value(glintUnavailableModelId),
              ),
            );

        await _open(tester, env, '/sources');
        await _openSection(tester, 'library-matching-section');

        final glintCard = find.byKey(const Key('settings-glint-upgrade'));
        await revealForTap(tester, glintCard);
        expect(find.text('1 / 2 upgraded'), findsOneWidget);
        expect(find.byKey(const Key('settings-glint-skipped')), findsOneWidget);
        expect(
          find.byKey(const Key('settings-glint-retry-skipped')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings-glint-magic-organize')),
          findsOneWidget,
        );

        final bodyCard = find.byKey(const Key('settings-body-upgrade'));
        await revealForTap(tester, bodyCard);
        expect(
          find.text('1 of 2 photos upgraded (includes close-ups)'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('settings-body-skipped')), findsOneWidget);
        expect(
          find.byKey(const Key('settings-body-retry-skipped')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings-body-magic-organize')),
          findsOneWidget,
        );
      },
      session: testSession,
    );
  });

  group('PoseSemantics settings upgrade card', () {
    appTest(
      'shows upgraded count, ready badge, runs batched upgrade on tap, and offers browse CTA',
      (tester, env) async {
        final capsJson = Map<String, dynamic>.from(
          fixture('Capabilities.idle'),
        );
        capsJson['engines'] = {
          ...Map<String, dynamic>.from(capsJson['engines'] as Map),
          'pose_semantics': true,
        };
        env.api.capabilities_ = Capabilities.fromJson(capsJson);

        final mId = await seedMedia(env.db);
        final b1 = await env.db
            .into(env.db.bodies)
            .insert(
              BodiesCompanion.insert(
                mediaId: Value(mId),
                bboxX: 0.1,
                bboxY: 0.1,
                bboxW: 0.3,
                bboxH: 0.6,
                score: 0.9,
                createdAt: 1,
              ),
            );
        final b2 = await env.db
            .into(env.db.bodies)
            .insert(
              BodiesCompanion.insert(
                mediaId: Value(mId),
                bboxX: 0.5,
                bboxY: 0.1,
                bboxW: 0.3,
                bboxH: 0.6,
                score: 0.9,
                createdAt: 1,
              ),
            );
        await tester.runAsync(() async {
          for (final entry in [(b1, 'b1.jpg'), (b2, 'b2.jpg')]) {
            final path = 'crops/bodies/${entry.$2}';
            final file = env.files.resolve(path);
            await file.parent.create(recursive: true);
            await file.writeAsBytes(
              Uint8List.fromList([0xFF, 0xD8, entry.$1, 0xFF, 0xD9]),
            );
            await (env.db.update(
              env.db.bodies,
            )..where((b) => b.id.equals(entry.$1)))
                .write(BodiesCompanion(cropPath: Value(path)));
          }
        });

        await _open(tester, env, '/sources');
        await _openSection(tester, 'library-matching-section');

        final card = find.byKey(const Key('settings-pose-semantics-upgrade'));
        await revealForTap(tester, card);
        expect(card, findsOneWidget);
        expect(
          find.descendant(of: card, matching: find.text('Florence-2 ready')),
          findsOneWidget,
        );
        expect(find.text('0 of 2 bodies analyzed'), findsOneWidget);

        final startBtn = find.byKey(const Key('settings-pose-semantics-start'));
        await revealForTap(tester, startBtn);
        expect(tester.widget<FilledButton>(startBtn).onPressed, isNotNull);
        await tester.tap(startBtn);
        await tester.pump();
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          final done = await tester.runAsync(() async {
            final row = await env.db
                .customSelect(
                  'SELECT COUNT(*) AS n FROM body_pose_semantics WHERE version = 1',
                  readsFrom: {env.db.bodies},
                )
                .getSingle();
            return env.api.poseSemanticsBatchCalls.isNotEmpty &&
                row.read<int>('n') == 2;
          });
          if (done == true) break;
        }
        await _settle(tester);

        expect(env.api.poseSemanticsBatchCalls.length, 1);
        expect(env.api.poseSemanticsBatchCalls.single.length, 2);
        expect(
          find.text('All 2 bodies have AI position tags & summaries.'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings-pose-semantics-browse')),
          findsOneWidget,
        );
      },
      session: testSession,
    );

    appTest(
      'shows skipped hint and Retry skipped action when remaining bodies failed crop decode',
      (tester, env) async {
        final capsJson = Map<String, dynamic>.from(
          fixture('Capabilities.idle'),
        );
        capsJson['engines'] = {
          ...Map<String, dynamic>.from(capsJson['engines'] as Map),
          'pose_semantics': true,
        };
        env.api.capabilities_ = Capabilities.fromJson(capsJson);

        final mId = await seedMedia(env.db);
        final bOk = await env.db
            .into(env.db.bodies)
            .insert(
              BodiesCompanion.insert(
                mediaId: Value(mId),
                bboxX: 0.1,
                bboxY: 0.1,
                bboxW: 0.3,
                bboxH: 0.6,
                score: 0.9,
                cropPath: const Value('crops/bodies/ok.jpg'),
                createdAt: 1,
              ),
            );
        final bSkipped = await env.db
            .into(env.db.bodies)
            .insert(
              BodiesCompanion.insert(
                mediaId: Value(mId),
                bboxX: 0.5,
                bboxY: 0.1,
                bboxW: 0.3,
                bboxH: 0.6,
                score: 0.9,
                cropPath: const Value('crops/bodies/skip.jpg'),
                createdAt: 1,
              ),
            );
        await env.db.customStatement(
          '''
          INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
          VALUES
            ($bOk, 1, '["on_bed"]', 'Lying on a bed', 100),
            ($bSkipped, -1, '[]', NULL, 100)
          ''',
        );

        await _open(tester, env, '/sources');
        await _openSection(tester, 'library-matching-section');

        final card = find.byKey(const Key('settings-pose-semantics-upgrade'));
        await revealForTap(tester, card);
        expect(find.text('1 of 2 bodies analyzed'), findsOneWidget);
        expect(
          find.byKey(const Key('settings-pose-semantics-skipped')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings-pose-semantics-retry-skipped')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('settings-pose-semantics-browse')),
          findsOneWidget,
        );
      },
      session: testSession,
    );
  });
}
