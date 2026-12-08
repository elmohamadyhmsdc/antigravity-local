import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/identity/doubt_audit.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/seed.dart';

Float32List _basis(int axis) {
  final v = Float32List(embeddingDim);
  v[axis] = 1.0;
  return v;
}

Float32List _mix(int a, double wa, int b, double wb) {
  final v = Float32List(embeddingDim);
  v[a] = wa;
  v[b] = wb;
  final norm = math.sqrt(wa * wa + wb * wb);
  v[a] /= norm;
  v[b] /= norm;
  return v;
}

Future<int> _insertGlintFace(
  AppDatabase db, {
  required int personId,
  required Float32List v1,
  Float32List? v2,
  bool confirmed = false,
}) async {
  final id = await seedFace(db, personId: personId, quality: 0.9);
  await (db.update(db.faces)..where((f) => f.id.equals(id))).write(
    FacesCompanion(
      embedding: Value(embeddingToBlob(v1)),
      glintEmbedding: v2 == null
          ? const Value.absent()
          : Value(embeddingToBlob(v2)),
      glintModelId: v2 == null
          ? const Value.absent()
          : const Value('glintr100@1'),
      facePx: const Value(120),
      sharpness: const Value(80),
      detScore: const Value(0.95),
    ),
  );
  if (confirmed) {
    await db
        .into(db.faceConfirmations)
        .insert(
          FaceConfirmationsCompanion.insert(
            faceId: Value(id),
            personId: personId,
            confirmedAt: 1,
          ),
        );
  }
  return id;
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  test(
    'GlintR100 rescues a legitimate profile whose v1 score is borderline',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      for (var i = 0; i < 4; i++) {
        await _insertGlintFace(
          db,
          personId: sara,
          v1: _basis(0),
          v2: _basis(10),
          confirmed: true,
        );
      }
      // Side profile: v1 cosine = 0.28 (< floor 0.35, above veto 0.25), GlintR100 cosine = 0.96.
      // Dual nearest = 0.45 * 0.28 + 0.55 * 0.96 = 0.654 >= 0.45 -> rescued!
      final profile = await _insertGlintFace(
        db,
        personId: sara,
        v1: _mix(0, 0.28, 1, math.sqrt(1 - 0.28 * 0.28)),
        v2: _mix(10, 0.96, 11, math.sqrt(1 - 0.96 * 0.96)),
      );

      final result = await DoubtAudit(db).run();
      final flagged = await db.select(db.reviewDoubtful).get();

      expect(result.faces, 0);
      expect(flagged.map((r) => r.faceId), isNot(contains(profile)));
    },
  );

  test(
    'GlintR100 flags a look-alike intruder even when v1 similarity is high',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      for (var i = 0; i < 4; i++) {
        await _insertGlintFace(
          db,
          personId: sara,
          v1: _basis(0),
          v2: _basis(10),
          confirmed: true,
        );
      }
      // Look-alike: v1 cosine = 0.85 (fooled v1), GlintR100 is orthogonal (0.0 < 0.25).
      final intruder = await _insertGlintFace(
        db,
        personId: sara,
        v1: _mix(0, 0.85, 2, math.sqrt(1 - 0.85 * 0.85)),
        v2: _basis(20),
      );

      final result = await DoubtAudit(db).run();
      final flagged = await db.select(db.reviewDoubtful).get();

      expect(result.faces, 1);
      expect(flagged.map((r) => r.faceId), [intruder]);
    },
  );

  test(
    'dual-model suggestion picks the person supported by GlintR100 and skips vetoed look-alike',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      final omar = await seedPerson(db, name: 'Omar');
      final twin = await seedPerson(db, name: 'Twin');

      for (var i = 0; i < 4; i++) {
        await _insertGlintFace(
          db,
          personId: sara,
          v1: _basis(0),
          v2: _basis(10),
          confirmed: true,
        );
        await _insertGlintFace(
          db,
          personId: omar,
          v1: _basis(3),
          v2: _basis(13),
          confirmed: true,
        );
        // Twin matches the intruder in v1 (basis 4) but disagrees in GlintR100 (basis 30).
        await _insertGlintFace(
          db,
          personId: twin,
          v1: _basis(4),
          v2: _basis(30),
          confirmed: true,
        );
      }

      // Misplaced face on Sara: orthogonal to Sara in both spaces;
      // v1 has 0.55 to Omar and 0.90 to Twin, while GlintR100 has 0.98 to Omar and 0.0 to Twin!
      // Dual score to Omar: 0.45*0.55 + 0.55*0.98 = 0.7865; Dual score to Twin: vetoed to 0.0.
      final misplaced = await _insertGlintFace(
        db,
        personId: sara,
        v1: _mix(3, 0.55, 4, 0.835),
        v2: _basis(13),
      );

      final result = await DoubtAudit(db).run();
      final rows = await db.select(db.reviewDoubtful).get();

      expect(result.faces, 1);
      expect(rows.single.faceId, misplaced);
      expect(rows.single.suggestedPersonId, omar);
    },
  );
}
