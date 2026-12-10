import 'dart:async';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/organization/background_folder_sync_queue.dart';
import 'package:antigravity_mobile/domain/organization/dynamic_auto_organizer.dart';
import 'package:antigravity_mobile/domain/organization/person_media_organizer.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_media_organizer.dart';
import '../../support/seed.dart';

class _RecordingKeepAlive implements ScanKeepAlive {
  int starts = 0;
  int updates = 0;
  int stops = 0;

  @override
  Future<void> start({required String title, required String text}) async {
    starts++;
  }

  @override
  Future<void> update(String text) async {
    updates++;
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

void main() {
  late AppDatabase db;
  late FakeMediaOrganizer bridge;
  late PersonMediaOrganizer organizer;
  late DynamicAutoOrganizer autoOrganizer;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    bridge = FakeMediaOrganizer();
    organizer = PersonMediaOrganizer(db: db, bridge: bridge);
    autoOrganizer = DynamicAutoOrganizer(db: db, organizer: organizer);
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'persists pending media across simulated app restart and resumes automatically',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      final m1 = await seedMedia(db, asset: 'resume_a1');
      final m2 = await seedMedia(db, asset: 'resume_a2');
      await seedFace(db, mediaId: m1, personId: sara);
      await seedFace(db, mediaId: m2, personId: sara);
      bridge
        ..seed('resume_a1')
        ..seed('resume_a2');

      // Simulate a scan running so the first session persists the IDs without moving yet.
      var scanning = true;
      final firstSession = BackgroundFolderSyncQueue(
        db: db,
        autoOrganizer: autoOrganizer,
        isScanRunning: () => scanning,
      );

      await firstSession.enqueueMedia([m1, m2]);
      await firstSession.waitUntilIdle();
      expect(bridge.moves, isEmpty);
      expect(
        await db.setting(BackgroundFolderSyncQueue.settingKey),
        isNotNull,
        reason: 'pending media IDs must remain persisted in SQLite',
      );
      firstSession.dispose();

      // Simulate reopening the app with a brand-new queue instance.
      scanning = false;
      final keepAlive = _RecordingKeepAlive();
      final restartedSession = BackgroundFolderSyncQueue(
        db: db,
        autoOrganizer: autoOrganizer,
        keepAlive: keepAlive,
        isScanRunning: () => scanning,
        chunkSize: 1,
      );

      await restartedSession.resumeIfPending();
      await restartedSession.waitUntilIdle();

      expect(bridge.moves, hasLength(2));
      expect(
        bridge.moves.expand((b) => b).map((m) => m.asset.assetId).toSet(),
        {'resume_a1', 'resume_a2'},
      );
      expect(await db.setting(BackgroundFolderSyncQueue.settingKey), isNull);
      expect(keepAlive.starts, 1);
      expect(keepAlive.stops, 1);
      restartedSession.dispose();
    },
  );

  test(
    'retains failed chunk in SQLite on crash and finishes it after restart',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      final m1 = await seedMedia(db, asset: 'crash_a1');
      final m2 = await seedMedia(db, asset: 'crash_a2');
      await seedFace(db, mediaId: m1, personId: sara);
      await seedFace(db, mediaId: m2, personId: sara);
      bridge
        ..seed('crash_a1')
        ..seed('crash_a2')
        ..crashAfter = 1;

      final firstSession = BackgroundFolderSyncQueue(
        db: db,
        autoOrganizer: autoOrganizer,
        chunkSize: 2,
      );

      await firstSession.enqueueMedia([m1, m2]);
      await firstSession.waitUntilIdle();

      final pending = await firstSession.pendingSnapshot();
      expect(pending.mediaIds, containsAll([m1, m2]));
      firstSession.dispose();

      // Reopen app after crash: crashAfter cleared, remaining move completes.
      bridge.crashAfter = null;
      final restarted = BackgroundFolderSyncQueue(
        db: db,
        autoOrganizer: autoOrganizer,
        chunkSize: 2,
      );

      await restarted.resumeIfPending();
      await restarted.waitUntilIdle();

      expect(await db.setting(BackgroundFolderSyncQueue.settingKey), isNull);
      expect(
        bridge.originals['crash_a2']!.path,
        contains('Sara/'),
      );
      restarted.dispose();
    },
  );

  test(
    'expands queued personId in background and clears persisted state when done',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      final m1 = await seedMedia(db, asset: 'person_sync_1');
      await seedFace(db, mediaId: m1, personId: sara);
      bridge.seed('person_sync_1');

      final gate = Completer<void>();
      bridge.beforeWrite = () => gate.future;

      final queue = BackgroundFolderSyncQueue(
        db: db,
        autoOrganizer: autoOrganizer,
      );

      // Enqueue returns immediately without awaiting the slow MediaStore write.
      await queue.enqueuePerson(sara);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(bridge.moves, hasLength(1));
      expect(gate.isCompleted, isFalse);

      gate.complete();
      await queue.waitUntilIdle();
      expect(await db.setting(BackgroundFolderSyncQueue.settingKey), isNull);
      queue.dispose();
    },
  );
}
