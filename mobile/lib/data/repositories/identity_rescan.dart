import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/app_database.dart';
import '../../domain/grouping/identity_constraints.dart';

/// Durable re-scan scopes for individual identities and for all assigned media.
class IdentityRescan {
  IdentityRescan(this.db);

  final AppDatabase db;
  static const prefix = 'scan.identity_rescan.media.';
  static const _personKey = 'scan.identity_rescan.person';
  static const _queueKey = 'scan.identity_rescan.queue';
  static const _libraryKey = 'scan.identity_rescan.library';
  static const pendingSql =
      "EXISTS (SELECT 1 FROM settings s "
      "WHERE s.key = '$prefix' || media.id AND s.value = 'pending')";
  static const _pendingScanSql =
      "media.kind IN ('photo', 'video') AND media.ai_origin IS NULL AND $pendingSql";

  Future<int?> personId() async =>
      int.tryParse(await db.setting(_personKey) ?? '');

  Future<bool> pending(int mediaId) async =>
      await db.setting('$prefix$mediaId') == 'pending';

  Future<void> finish(int mediaId) async {
    if (await pending(mediaId)) await db.putSetting('$prefix$mediaId', 'done');
  }

  Future<void> endSession() => db.putSetting(_personKey, '');

  Future<bool> libraryActive() async =>
      await db.setting(_libraryKey) == 'active';

  Stream<bool> watchLibraryRequested() =>
      (db.select(db.settings)..where((s) => s.key.equals(_libraryKey)))
          .watchSingleOrNull()
          .map((row) => row != null && row.value.isNotEmpty)
          .distinct();

  static const _smartBodyRefreshSql = '''
    SELECT DISTINCT m.id FROM media m
    WHERE m.kind = 'photo'
      AND m.illustrated = 0
      AND m.ai_origin IS NULL
      AND m.scan_status = 'done'
      AND (
        (SELECT COUNT(*) FROM bodies b
         WHERE b.media_id = m.id AND b.kind = 'person' AND b.hidden = 0
           AND (b.ownership IS NULL OR b.ownership != 'none')) >= 2
        OR EXISTS (
          SELECT 1 FROM bodies b
          WHERE b.media_id = m.id AND b.kind = 'person' AND b.hidden = 0
            AND (b.ownership IS NULL OR b.ownership != 'none')
            AND (b.chest_embedding IS NOT NULL OR b.buttocks_embedding IS NOT NULL)
        )
        OR EXISTS (
          SELECT 1 FROM bodies b
          WHERE b.media_id = m.id AND b.kind = 'person' AND b.hidden = 0
            AND (b.ownership IS NULL OR b.ownership != 'none')
            AND (
              b.extent = 'partial'
              OR (b.face_id IS NULL AND EXISTS (
                SELECT 1 FROM faces f
                WHERE f.media_id = m.id AND f.kind = 'person' AND f.hidden = 0
                  AND (f.ownership IS NULL OR f.ownership != 'none')
              ))
            )
        )
      )
  ''';

  Future<int> countSmartBodyRefreshPhotos() async =>
      (await db
              .customSelect(
                'SELECT COUNT(*) AS n FROM ($_smartBodyRefreshSql)',
                readsFrom: {db.media, db.bodies, db.faces},
              )
              .getSingle())
          .read<int>('n');

  Future<void> queueSmartBodyRefresh() => db.transaction(() async {
    if ((await db.setting(_libraryKey) ?? '').isEmpty) {
      await db.putSetting(_libraryKey, 'queued_bodies');
    }
  });

  Future<void> queueLibrary() => db.transaction(() async {
    if ((await db.setting(_libraryKey) ?? '').isEmpty) {
      await db.putSetting(_libraryKey, 'queued');
    }
  });

  Future<void> endLibrary() => db.transaction(() async {
    await _clearScope();
    await db.putSetting(_libraryKey, '');
  });

  Future<int> libraryCompletedCount() async =>
      (await db
              .customSelect(
                "SELECT COUNT(*) AS n FROM settings WHERE key LIKE '$prefix%' AND value = 'done'",
                readsFrom: {db.settings},
              )
              .getSingle())
          .read<int>('n');

  Future<List<({int personId, List<int> mediaIds})>> _queued() async {
    final saved = await db.setting(_queueKey);
    if (saved == null || saved.isEmpty) return [];
    return [
      for (final item in jsonDecode(saved) as List)
        (
          personId: (item['personId'] as num).toInt(),
          mediaIds: (item['mediaIds'] as List).cast<int>(),
        ),
    ];
  }

  Future<void> _saveQueue(List<({int personId, List<int> mediaIds})> queue) =>
      db.putSetting(
        _queueKey,
        jsonEncode([
          for (final item in queue)
            {'personId': item.personId, 'mediaIds': item.mediaIds},
        ]),
      );

  Future<bool> hasQueued() async {
    final lib = await db.setting(_libraryKey);
    return lib == 'queued' || lib == 'queued_bodies' || (await _queued()).isNotEmpty;
  }

  Future<Set<int>> reservedPersonIds() async => {
    if (await personId() case final int id) id,
    for (final item in await _queued()) item.personId,
  };

  Stream<int> watchQueuedCount() =>
      (db.select(
        db.settings,
      )..where((s) => s.key.equals(_queueKey))).watchSingleOrNull().map(
        (row) => row == null ? 0 : (jsonDecode(row.value) as List).length,
      );

  /// Snapshot now, without touching the active scan or any video checkpoints.
  /// Repeated taps on an active/waiting identity join its existing request.
  Future<void> queue(int personId) => db.transaction(() async {
    final queued = await _queued();
    if (await this.personId() == personId ||
        queued.any((item) => item.personId == personId)) {
      return;
    }
    queued.add((personId: personId, mediaIds: await _snapshot(personId)));
    await _saveQueue(queued);
  });

  /// Only one request owns the media markers at a time.
  Future<void> activateNext() => db.transaction(() async {
    if (await personId() != null || await libraryActive()) return;
    final libState = await db.setting(_libraryKey);
    if (libState == 'queued' || libState == 'queued_bodies') {
      await _clearScope();
      if (libState == 'queued_bodies') {
        await db.customInsert(
          "INSERT INTO settings (key, value) "
          "SELECT '$prefix' || id, 'pending' FROM ($_smartBodyRefreshSql)",
          updates: {db.settings},
        );
      } else {
        await db.customInsert(
          "INSERT INTO settings (key, value) "
          "SELECT '$prefix' || id, 'pending' FROM (${_scopeSql('IS NOT NULL')} "
          "UNION SELECT m.id FROM media m JOIN bodies b ON b.media_id = m.id "
          "WHERE m.kind IN ('photo', 'video') AND m.ai_origin IS NULL AND b.kind = 'person' "
          "AND b.hidden = 0 AND b.ownership IS NOT 'none' AND b.osnet_v1 IS NULL)",
          updates: {db.settings},
        );
      }
      final count = await _resetScope();
      await db.putSetting(_libraryKey, count > 0 ? 'active' : '');
      return;
    }
    final queued = await _queued();
    while (queued.isNotEmpty) {
      final next = queued.removeAt(0);
      final person = await (db.select(
        db.persons,
      )..where((p) => p.id.equals(next.personId))).getSingleOrNull();
      if (person == null) continue;
      await _activate(next.personId, next.mediaIds);
      break;
    }
    await _saveQueue(queued);
  });

  Future<void> retarget(int sourceId, int targetId) => db.transaction(() async {
    if (await personId() == sourceId) {
      await db.putSetting(_personKey, '$targetId');
    }
    final merged = <int, Set<int>>{};
    for (final item in await _queued()) {
      final id = item.personId == sourceId ? targetId : item.personId;
      (merged[id] ??= <int>{}).addAll(item.mediaIds);
    }
    await _saveQueue([
      for (final entry in merged.entries)
        (personId: entry.key, mediaIds: entry.value.toList()),
    ]);
  });

  Future<bool> hasPending() async =>
      (await db
              .customSelect(
                'SELECT 1 FROM media WHERE $_pendingScanSql LIMIT 1',
                readsFrom: {db.media, db.settings},
              )
              .get())
          .isNotEmpty;

  Future<void> retryIncomplete() => db.transaction(() async {
    await db.customUpdate(
      '''DELETE FROM settings WHERE key IN (
        SELECT 'video.job.' || media.id FROM media WHERE scan_status = 'done' AND $_pendingScanSql
        UNION ALL SELECT 'video.local.' || media.id FROM media WHERE scan_status = 'done' AND $_pendingScanSql
      )''',
      updates: {db.settings},
    );
    await db.customUpdate(
      '''UPDATE media SET last_scanned_frame = CASE WHEN scan_status = 'done' THEN 0 ELSE last_scanned_frame END,
        scan_status = 'pending', scan_attempts = 0, scan_error = NULL
        WHERE scan_status IN ('failed', 'done', 'skipped') AND $_pendingScanSql''',
      updates: {db.media},
    );
  });

  /// Explicitly starting again resets video cursors once. Resuming uses the
  /// saved scope and checkpoints without calling this method.
  Future<int> enqueue(int personId) => db.transaction(() async {
    if (await libraryActive()) throw StateError('A library repair is active.');
    return _activate(personId, await _snapshot(personId));
  });

  Future<List<int>> _snapshot(int personId) async {
    final person = await (db.select(
      db.persons,
    )..where((p) => p.id.equals(personId))).getSingleOrNull();
    if (person == null) throw StateError('This identity no longer exists.');
    final rows = await db
        .customSelect(
          _scopeSql('= ?1'),
          variables: [Variable.withInt(personId)],
          readsFrom: {db.media, db.faces, db.bodies, db.mediaDetections},
        )
        .get();
    return [for (final row in rows) row.read<int>('id')];
  }

  static String _scopeSql(String ownerFilter) =>
      '''
      SELECT m.id FROM media m
      WHERE m.kind IN ('photo', 'video') AND m.ai_origin IS NULL AND m.id IN (
        SELECT media_id FROM faces WHERE person_id $ownerFilter AND hidden = 0
        UNION SELECT b.media_id FROM bodies b LEFT JOIN faces f ON f.id = b.face_id
          WHERE ${bodyOwner('b', 'f')} $ownerFilter AND b.hidden = 0
        UNION SELECT d.media_id FROM media_detections d JOIN faces f
          ON d.kind = 'f' AND f.id = d.ref_id WHERE f.person_id $ownerFilter AND f.hidden = 0
        UNION SELECT d.media_id FROM media_detections d JOIN bodies b
          ON d.kind = 'b' AND b.id = d.ref_id LEFT JOIN faces f ON f.id = b.face_id
          WHERE ${bodyOwner('b', 'f')} $ownerFilter AND b.hidden = 0
      )''';

  Future<int> _clearScope() =>
      (db.delete(db.settings)..where((s) => s.key.like('$prefix%'))).go();

  Future<int> _activate(int personId, List<int> mediaIds) async {
    await _clearScope();
    // Chunk implicitly through individual settings writes: a large identity must
    // not exceed SQLite's bind-variable limit.
    for (final id in mediaIds) {
      await db.putSetting('$prefix$id', 'pending');
    }
    final count = await _resetScope();
    await db.putSetting(_personKey, '$personId');
    return count;
  }

  Future<int> _resetScope() async {
    await db.customUpdate(
      '''DELETE FROM settings WHERE key IN (
        SELECT 'video.job.' || media.id FROM media WHERE $_pendingScanSql
        UNION ALL SELECT 'video.local.' || media.id FROM media WHERE $_pendingScanSql
      )''',
      updates: {db.settings},
    );
    return db.customUpdate(
      '''UPDATE media SET scan_status = 'pending', scan_attempts = 0,
         scan_error = NULL, last_scanned_frame = 0 WHERE $_pendingScanSql''',
      updates: {db.media},
    );
  }
}
