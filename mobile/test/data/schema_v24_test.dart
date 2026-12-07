import 'dart:io';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('ag_v24_test_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('fresh schema v24 has nullable glint_embedding and glint_model_id', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final version = (await db.customSelect('PRAGMA user_version').getSingle())
        .read<int>('user_version');
    expect(version, 24);
    expect(AppDatabase.currentSchemaVersion, 24);

    final cols = (await db.customSelect('PRAGMA table_info(faces)').get())
        .map((r) => r.read<String>('name'))
        .toSet();
    expect(cols, containsAll(['glint_embedding', 'glint_model_id']));

    final id = await db
        .into(db.faces)
        .insert(
          FacesCompanion.insert(
            modelId: 'buffalo_l@1',
            embedding: Uint8List(2048),
            qualityScore: 0.8,
            qualityVersion: 2,
            detScore: 0.9,
            facePx: 120,
            sharpness: 300,
            bboxX: 0.1,
            bboxY: 0.1,
            bboxW: 0.2,
            bboxH: 0.2,
            createdAt: 1,
          ),
        );
    final row = await (db.select(db.faces)..where((f) => f.id.equals(id)))
        .getSingle();
    expect(row.glintEmbedding, isNull);
    expect(row.glintModelId, isNull);
  });

  test('v23 -> v24 migration adds glint columns, keeps rows, and is idempotent', () async {
    final file = File(p.join(dir.path, 'v23.db'));
    final before = AppDatabase(NativeDatabase(file));
    final personId = await before
        .into(before.persons)
        .insert(PersonsCompanion.insert(name: const Value('Sara'), createdAt: 1));
    final faceId = await before
        .into(before.faces)
        .insert(
          FacesCompanion.insert(
            personId: Value(personId),
            modelId: 'buffalo_l@1',
            embedding: Uint8List(2048),
            qualityScore: 0.85,
            qualityVersion: 2,
            detScore: 0.95,
            facePx: 140,
            sharpness: 250,
            bboxX: 0.2,
            bboxY: 0.2,
            bboxW: 0.3,
            bboxH: 0.3,
            createdAt: 1,
          ),
        );
    await before.close();

    // Downgrade schema to v23 by dropping the two v24 columns and their indexes
    final legacy = raw.sqlite3.open(file.path);
    legacy.execute('''
      DROP INDEX IF EXISTS faces_glint_pending;
      DROP INDEX IF EXISTS faces_glint_eligible;
      ALTER TABLE faces DROP COLUMN glint_embedding;
      ALTER TABLE faces DROP COLUMN glint_model_id;
      PRAGMA user_version = 23;
    ''');
    legacy.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    final cols = (await upgraded.customSelect('PRAGMA table_info(faces)').get())
        .map((r) => r.read<String>('name'))
        .toSet();
    expect(cols, containsAll(['glint_embedding', 'glint_model_id']));
    final kept = await (upgraded.select(upgraded.faces)
          ..where((f) => f.id.equals(faceId)))
        .getSingle();
    expect(kept.personId, personId);
    expect(kept.glintEmbedding, isNull);
    expect(kept.glintModelId, isNull);
    expect(
      (await upgraded.customSelect('PRAGMA user_version').getSingle())
          .read<int>('user_version'),
      24,
    );
    expect(
      await upgraded.customSelect('PRAGMA foreign_key_check').get(),
      isEmpty,
    );

    // Populate v24 columns and simulate idempotent re-run of v23 -> v24
    final glintVec = Uint8List(2048)..[0] = 42;
    await (upgraded.update(upgraded.faces)..where((f) => f.id.equals(faceId)))
        .write(
          FacesCompanion(
            glintEmbedding: Value(glintVec),
            glintModelId: const Value('glintr100@1'),
          ),
        );
    await upgraded.close();

    final rawDb = raw.sqlite3.open(file.path);
    rawDb.execute('PRAGMA user_version = 23;');
    rawDb.close();

    final reopened = AppDatabase(NativeDatabase(file));
    addTearDown(reopened.close);
    final persisted = await (reopened.select(reopened.faces)
          ..where((f) => f.id.equals(faceId)))
        .getSingle();
    expect(persisted.glintEmbedding, glintVec);
    expect(persisted.glintModelId, 'glintr100@1');
  });
}
