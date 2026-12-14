import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/dtos/embedding.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

Float32List _charVec(int seed) {
  final r = math.Random(seed);
  final v = Float32List(characterEmbeddingDim);
  var sum = 0.0;
  for (var i = 0; i < characterEmbeddingDim; i++) {
    final x = r.nextDouble() * 2 - 1;
    v[i] = x;
    sum += x * x;
  }
  final inv = 1.0 / math.sqrt(sum);
  for (var i = 0; i < characterEmbeddingDim; i++) {
    v[i] *= inv;
  }
  return v;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

void main() {
  group('IdentityFingerprintScreen', () {
    appTest(
      'opens from PersonDetailScreen, confirms fingerprint, and runs sweep',
      (tester, env) async {
        final vecA = unitVec(15);
        final sara = await seedPerson(env.db, name: 'Sara');
        final m1 = await seedMedia(env.db, asset: 'p_sara_1');
        final m2 = await seedMedia(env.db, asset: 'p_sara_unassigned');
        await seedFace(env.db, mediaId: m1, personId: sara, embedding: vecA);
        await seedFace(env.db, mediaId: m2, personId: null, embedding: vecA);

        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
        );
        await _settle(tester);

        await tester.tap(find.text('Identity & models'));
        await tester.pumpAndSettle();
        final entry = find.byKey(const Key('person-identity-fingerprint'));
        await tester.drag(
          find.byKey(const Key('profile-identity')),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await _settle(tester);

        expect(find.text('Verify & Fingerprint'), findsOneWidget);
        expect(find.text('Not verified yet'), findsOneWidget);

        // Scroll to and tap Confirm & build fingerprint in Step 3.
        final confirmBtn = find.byKey(const Key('fp-confirm-build'));
        await tester.drag(find.byType(ListView).first, const Offset(0, -500));
        await tester.pumpAndSettle();
        await tester.tap(confirmBtn);
        await _settle(tester);

        // Scroll back up to verify active status badge.
        await tester.drag(find.byType(ListView).first, const Offset(0, 500));
        await tester.pumpAndSettle();
        expect(find.text('Fingerprint active'), findsOneWidget);

        // Wait for the confirmation SnackBar to dismiss, then scroll to Step 4.
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        final sweepBtn = find.byKey(const Key('fp-sweep-library'));
        await tester.drag(find.byType(ListView).first, const Offset(0, -700));
        await tester.pumpAndSettle();
        await tester.tap(sweepBtn);
        await _settle(tester);

        expect(find.byKey(const Key('fp-sweep-result')), findsOneWidget);
        expect(find.text('Auto-added 1 faces & 0 bodies'), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'is also accessible from Character detail screen',
      (tester, env) async {
        final charId = await env.db
            .into(env.db.persons)
            .insert(
              PersonsCompanion.insert(
                name: const Value('Zoro'),
                createdAt: 1,
                kind: const Value('character'),
              ),
            );
        final m1 = await seedMedia(env.db, asset: 'c_zoro_1');
        await env.db
            .into(env.db.faces)
            .insert(
              FacesCompanion.insert(
                mediaId: Value(m1),
                personId: Value(charId),
                modelId: 'ccip-caformer24@1',
                embedding: embeddingToBlob(_charVec(33)),
                qualityScore: 0.8,
                qualityVersion: 2,
                detScore: 0.9,
                facePx: 100,
                sharpness: 0,
                bboxX: 0.1,
                bboxY: 0.1,
                bboxW: 0.2,
                bboxH: 0.2,
                createdAt: 1,
                kind: const Value('character'),
              ),
            );

        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/$charId')],
        );
        await _settle(tester);

        await tester.tap(find.text('Identity & models'));
        await tester.pumpAndSettle();
        final entry = find.byKey(const Key('person-identity-fingerprint'));
        await tester.drag(
          find.byKey(const Key('profile-identity')),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await _settle(tester);

        expect(find.text('Verify & Fingerprint'), findsOneWidget);
        expect(find.text('Zoro'), findsOneWidget);
      },
      session: testSession,
    );
  });
}
