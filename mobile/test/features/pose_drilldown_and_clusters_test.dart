import 'dart:convert';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/pose/pose_auto_clusterer.dart';
import 'package:antigravity_mobile/domain/pose/pose_index.dart';
import 'package:antigravity_mobile/features/bodies/pose_cluster_screen.dart';
import 'package:antigravity_mobile/features/bodies/pose_family_screen.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

const _standing = <List<double>>[
  [500, 300],
  [530, 280],
  [470, 280],
  [560, 290],
  [440, 290],
  [650, 400],
  [350, 400],
  [670, 550],
  [330, 550],
  [680, 700],
  [320, 700],
  [560, 800],
  [440, 800],
  [560, 1050],
  [440, 1050],
  [560, 1300],
  [440, 1300],
];

List<List<double>> _withArmsUp() => [
  for (var i = 0; i < 17; i++)
    if (i == 9)
      [680, 220]
    else if (i == 10)
      [320, 220]
    else
      _standing[i],
];

List<List<double>> _rotated(List<List<double>> pts) => [
  for (final p in pts) [1500 - p[1], p[0]],
];

String _kpts(List<List<double>> pts) => jsonEncode([
  for (final p in pts) [p[0] / 1000, p[1] / 1500, 0.9],
]);

Future<int> _seedPoseBody(
  AppDatabase db,
  int media,
  List<List<double>> pts,
) async {
  final id = await seedBody(db, mediaId: media, cropPath: 'bodies/x.jpg');
  await (db.update(db.bodies)..where((b) => b.id.equals(id))).write(
    BodiesCompanion(kpts: Value(_kpts(pts)), extent: const Value('full')),
  );
  return id;
}

Future<void> _settleReal(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 500)),
  );
  await tester.pumpAndSettle();
}

void main() {
  appTest(
    'BodiesScreen supports multi-tag AND filter and paginates past 60 items without 400 cap',
    (tester, env) async {
      final media = await seedMedia(
        env.db,
        asset: 'm',
        width: 1000,
        height: 1500,
      );
      final armsUpIds = <int>[];
      for (var i = 0; i < 65; i++) {
        await _seedPoseBody(env.db, media, _standing);
      }
      for (var i = 0; i < 5; i++) {
        armsUpIds.add(await _seedPoseBody(env.db, media, _withArmsUp()));
      }
      final lyingId = await _seedPoseBody(env.db, media, _rotated(_standing));
      await tester.runAsync(() async {
        await PoseIndex(env.db).rebuild();
        await PoseAutoClusterer(env.db).rebuild();
      });

      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/bodies')],
      );
      await _settleReal(tester);

      // Total = 71, initially page 1 shows 60 ("Showing 60 of 71 bodies")
      expect(find.text('Showing 60 of 71 bodies'), findsOneWidget);

      // Scroll down to trigger infinite pagination past 60
      final scroll = find.byKey(const PageStorageKey('body-results'));
      await tester.drag(scroll, const Offset(0, -10000));
      await _settleReal(tester);
      await tester.drag(scroll, const Offset(0, -10000));
      await _settleReal(tester);
      await tester.drag(scroll, const Offset(0, 10000));
      await _settleReal(tester);
      await tester.drag(scroll, const Offset(0, 10000));
      await _settleReal(tester);
      expect(find.text('Showing 71 of 71 bodies'), findsNothing);

      // Multi-tag AND filter: standing + arms_up -> only the 5 armsUpIds
      await tester.ensureVisible(find.byKey(const Key('pose-chip-standing')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pose-chip-standing')));
      await _settleReal(tester);
      await tester.ensureVisible(find.byKey(const Key('pose-chip-arms_up')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pose-chip-arms_up')));
      await _settleReal(tester);

      await tester.ensureVisible(find.byKey(Key('body-${armsUpIds.last}')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('body-${armsUpIds.last}')), findsOneWidget);
      expect(find.byKey(Key('body-$lyingId')), findsNothing);
    },
    session: testSession,
  );

  appTest(
    'Poses tab drills into PoseFamilyScreen, PoseClusterScreen, and 1-tap names an unnamed cluster',
    (tester, env) async {
      final media = await seedMedia(
        env.db,
        asset: 'm',
        width: 1000,
        height: 1500,
      );
      for (var i = 0; i < 4; i++) {
        await _seedPoseBody(env.db, media, _withArmsUp());
      }
      await tester.runAsync(() async {
        await PoseIndex(env.db).rebuild();
        await PoseAutoClusterer(env.db).rebuild();
      });

      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/bodies')],
      );
      await _settleReal(tester);

      await tester.tap(find.byKey(const Key('bodies-tab-poses')));
      await _settleReal(tester);

      expect(find.byKey(const Key('see-all-unnamed-poses')), findsOneWidget);
      expect(find.byKey(const Key('pose-family-standing')), findsOneWidget);

      // Open Standing family screen
      await tester.ensureVisible(find.byKey(const Key('pose-family-standing')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pose-family-standing')));
      await _settleReal(tester);

      expect(find.byType(PoseFamilyScreen), findsOneWidget);
      expect(find.byKey(const Key('family-subtag-standing_straight')), findsOneWidget);

      final cluster = (await env.db.customSelect('SELECT id FROM pose_auto_clusters').get()).single;
      final clusterId = cluster.read<int>('id');

      // Tap cluster card to open PoseClusterScreen
      await tester.tap(find.byKey(Key('cluster-card-$clusterId')));
      await _settleReal(tester);
      expect(find.byType(PoseClusterScreen), findsOneWidget);

      // Name this pose from PoseClusterScreen
      await tester.tap(find.byKey(const Key('cluster-screen-name')));
      await _settleReal(tester);
      await tester.enterText(find.byKey(const Key('category-name')), 'Victory Arms');
      await tester.pump();
      await tester.tap(find.byKey(const Key('category-name-ok')));
      await _settleReal(tester);

      final cats = await env.db.select(env.db.poseCategories).get();
      expect(cats.map((c) => c.name), contains('Victory Arms'));
    },
    session: testSession,
  );

  appTest(
    'PoseFamilyScreen honors initialSearchQuery and PoseFilterBar Clear filters empties the text field',
    (tester, env) async {
      final media = await seedMedia(
        env.db,
        asset: 'm_search',
        width: 1000,
        height: 1500,
      );
      final bedId = await _seedPoseBody(env.db, media, _standing);
      final beachId = await _seedPoseBody(env.db, media, _withArmsUp());
      await tester.runAsync(() async {
        await env.db.customStatement(
          '''INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
             VALUES (?, 1, '["on_bed"]', 'woman resting on bed', 100)''',
          [bedId],
        );
        await env.db.customStatement(
          '''INSERT INTO body_pose_semantics (body_id, version, tags_json, summary, updated_at)
             VALUES (?, 1, '["outdoors"]', 'person standing on beach', 100)''',
          [beachId],
        );
        await PoseIndex(env.db).rebuild();
      });

      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/bodies')],
      );
      await _settleReal(tester);

      final ctx = tester.element(find.byType(Navigator).last);
      Navigator.of(ctx).push(
        MaterialPageRoute<void>(
          builder: (_) => const PoseFamilyScreen(initialSearchQuery: 'bed'),
        ),
      );
      await _settleReal(tester);

      // Search box pre-populated and filtered to bedId only
      final field = tester.widget<TextField>(
        find.byKey(const Key('pose-search-field')),
      );
      expect(field.controller?.text, 'bed');
      expect(find.byKey(Key('family-body-$bedId')), findsOneWidget);
      expect(find.byKey(Key('family-body-$beachId')), findsNothing);

      // Tapping Clear filters clears the TextField controller and restores both bodies
      await tester.tap(find.byKey(const Key('pose-clear-filters')));
      await _settleReal(tester);
      expect(field.controller?.text, isEmpty);
      expect(find.byKey(Key('family-body-$beachId')), findsOneWidget);
    },
    session: testSession,
  );
}
