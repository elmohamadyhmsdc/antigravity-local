import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

Float32List _ortho(Float32List basis, int seed) {
  final raw = unitVec(seed);
  final proj = dot(raw, basis);
  final out = Float32List(embeddingDim);
  var sum = 0.0;
  for (var i = 0; i < embeddingDim; i++) {
    out[i] = raw[i] - proj * basis[i];
    sum += out[i] * out[i];
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < embeddingDim; i++) {
    out[i] *= inv;
  }
  return out;
}

Float32List _withCosine(Float32List a, Float32List b, double sim) {
  final ortho = math.sqrt(math.max(0.0, 1.0 - sim * sim));
  final out = Float32List(embeddingDim);
  var sum = 0.0;
  for (var i = 0; i < embeddingDim; i++) {
    out[i] = sim * a[i] + ortho * b[i];
    sum += out[i] * out[i];
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < embeddingDim; i++) {
    out[i] *= inv;
  }
  return out;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

void main() {
  group('PuritySplitScreen', () {
    appTest(
      'navigates from PersonDetailScreen, shows Core + intruder groups, and splits mix-up',
      (tester, env) async {
        final vecA = unitVec(10);
        final vecB = _ortho(vecA, 20);
        final vecC = _ortho(vecB, 30);
        final vecD = _ortho(vecA, 40);

        final sara = await seedPerson(env.db, name: 'Sara');
        final repo = PeopleRepository(env.db, FileStore(env.tmp));
        final a1 = await seedFace(env.db, personId: sara, embedding: vecA);
        await seedFace(
          env.db,
          personId: sara,
          embedding: _withCosine(vecA, vecC, 0.92),
        );
        await seedFace(
          env.db,
          personId: sara,
          embedding: _withCosine(vecA, vecC, 0.90),
        );
        await repo.confirmFaces([a1], sara);

        final b1 = await seedFace(env.db, personId: sara, embedding: vecB);
        final b2 = await seedFace(
          env.db,
          personId: sara,
          embedding: _withCosine(vecB, vecD, 0.94),
        );

        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
        );
        await _settle(tester);

        await tester.tap(find.text('Identity & models'));
        await tester.pumpAndSettle();
        final purity = find.byKey(const Key('person-identity-purity'));
        await tester.ensureVisible(purity);
        await tester.tap(purity);
        await _settle(tester);

        expect(find.byKey(const Key('purity-core-card')), findsOneWidget);
        expect(find.text('3 faces · 1 confirmed'), findsOneWidget);
        expect(find.byKey(const Key('purity-intruder-0')), findsOneWidget);

        await tester.tap(find.byKey(const Key('purity-split-0')));
        await _settle(tester);

        // After splitting, no mix-ups remain -> clean empty state!
        expect(find.byKey(const Key('purity-clean-state')), findsOneWidget);
        expect(find.text('No mix-ups detected'), findsOneWidget);

        final people = await env.db.select(env.db.persons).get();
        expect(people, hasLength(2));
        final splitId = people.firstWhere((p) => p.id != sara).id;
        final faces = {
          for (final f in await env.db.select(env.db.faces).get())
            f.id: f.personId,
        };
        expect(faces[b1], splitId);
        expect(faces[b2], splitId);
      },
      session: testSession,
    );

    appTest('supports Not this person and Keep actions on intruder groups', (
      tester,
      env,
    ) async {
      final vecA = unitVec(70);
      final vecB = _ortho(vecA, 80);
      final vecC = _ortho(vecB, 90);
      final vecD = _ortho(vecA, 95);
      final sara = await seedPerson(env.db, name: 'Sara');
      final repo = PeopleRepository(env.db, FileStore(env.tmp));

      final a1 = await seedFace(env.db, personId: sara, embedding: vecA);
      await seedFace(
        env.db,
        personId: sara,
        embedding: _withCosine(vecA, vecC, 0.93),
      );
      await repo.confirmFaces([a1], sara);

      final b1 = await seedFace(env.db, personId: sara, embedding: vecB);
      final b2 = await seedFace(
        env.db,
        personId: sara,
        embedding: _withCosine(vecB, vecD, 0.94),
      );

      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/people/$sara/purity'),
        ],
      );
      await _settle(tester);

      expect(find.byKey(const Key('purity-intruder-0')), findsOneWidget);
      await tester.tap(find.byKey(const Key('purity-reject-0')));
      await _settle(tester);

      expect(find.byKey(const Key('purity-clean-state')), findsOneWidget);
      final rejections = await env.db.select(env.db.faceRejections).get();
      expect(rejections.map((r) => r.faceId).toSet(), {b1, b2});
    }, session: testSession);

    appTest(
      'Pick photos applies Split only to the selected faces of an intruder group',
      (tester, env) async {
        final vecA = unitVec(110);
        final vecB = _ortho(vecA, 120);
        final vecC = _ortho(vecB, 130);
        final vecD = _ortho(vecA, 140);
        final sara = await seedPerson(env.db, name: 'Sara');
        final repo = PeopleRepository(env.db, FileStore(env.tmp));

        final a1 = await seedFace(env.db, personId: sara, embedding: vecA);
        await seedFace(
          env.db,
          personId: sara,
          embedding: _withCosine(vecA, vecC, 0.93),
        );
        await repo.confirmFaces([a1], sara);

        final b1 = await seedFace(env.db, personId: sara, embedding: vecB);
        final b2 = await seedFace(
          env.db,
          personId: sara,
          embedding: _withCosine(vecB, vecD, 0.94),
        );

        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$sara/purity'),
          ],
        );
        await _settle(tester);

        expect(find.byKey(const Key('purity-pick-0')), findsOneWidget);
        await tester.tap(find.byKey(const Key('purity-pick-0')));
        await _settle(tester);

        expect(find.byKey(Key('purity-face-$b1')), findsOneWidget);
        expect(find.byKey(Key('purity-face-$b2')), findsOneWidget);

        // Pick only b1 and split it to a new person; b2 remains on Sara.
        await tester.tap(find.byKey(Key('purity-face-$b1')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('purity-pick-split')));
        await _settle(tester);

        final people = await env.db.select(env.db.persons).get();
        expect(people, hasLength(2));
        final splitId = people.firstWhere((p) => p.id != sara).id;
        final faces = {
          for (final f in await env.db.select(env.db.faces).get())
            f.id: f.personId,
        };
        expect(faces[b1], splitId);
        expect(faces[b2], sara);
      },
      session: testSession,
    );
  });
}
