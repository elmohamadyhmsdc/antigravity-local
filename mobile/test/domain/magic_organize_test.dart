import 'dart:io';

import 'package:antigravity_mobile/data/api/dtos/grouping.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/data/repositories/review_repository.dart';
import 'package:antigravity_mobile/domain/cleanup/background_faces.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_runner.dart';
import 'package:antigravity_mobile/domain/grouping/magic_organize.dart';
import 'package:antigravity_mobile/features/review/magic_organize_flow.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed.dart';

void main() {
  late AppDatabase db;
  late Directory tmp;
  late FakeMobileApi api;
  late PeopleRepository people;
  late ReviewRepository review;
  late AppSettings settings;
  late GroupingRunner runner;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('ag_magic_');
    api = FakeMobileApi();
    people = PeopleRepository(db, FileStore(Directory('${tmp.path}/crops')));
    review = ReviewRepository(db, people);
    settings = AppSettings(db);
    runner = GroupingRunner(
      db: db,
      api: () => api,
      review: review,
      people: people,
    );
  });

  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<String?> feedbackRevision() async => (await (db.select(
    db.settings,
  )..where((s) => s.key.equals(PeopleRepository.feedbackRevisionKey)))
          .getSingleOrNull())
      ?.value;

  test(
    'GroupingRunner runs bounded multi-pass convergence until no new matches occur',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      await seedFace(db, personId: sara, seed: 1);
      final f1 = await seedFace(db, seed: 2);
      final f2 = await seedFace(db, seed: 3);
      final f3 = await seedFace(db, seed: 4);

      var round1Calls = 0;
      api.groupingHandler = (req) {
        if (req.mode == 'apply' && req.stages.contains('match')) {
          round1Calls++;
          if (round1Calls == 1) {
            return GroupingPlanResponse(
              mode: 'apply',
              assignments: [
                FaceAssignment(
                  faceId: f1,
                  personId: sara,
                  score: 0.72,
                  margin: 0.3,
                  decision: 'auto',
                ),
              ],
            );
          }
          if (round1Calls == 2) {
            // Strengthened model now recognizes f2 on pass 2.
            return GroupingPlanResponse(
              mode: 'apply',
              assignments: [
                FaceAssignment(
                  faceId: f2,
                  personId: sara,
                  score: 0.68,
                  margin: 0.25,
                  decision: 'auto',
                ),
              ],
            );
          }
          // Pass 3 finds nothing further for f3 -> loop stops.
          return const GroupingPlanResponse(mode: 'apply');
        }
        return GroupingPlanResponse(mode: req.mode);
      };

      final run = await runner.run();

      expect(round1Calls, 3);
      expect(run.assigned, 2);
      final rows = await db.select(db.faces).get();
      final byId = {for (final r in rows) r.id: r.personId};
      expect(byId[f1], sara);
      expect(byId[f2], sara);
      expect(byId[f3], isNull);
    },
  );

  test(
    'manual mergePeople/mergeMany triggers active-learning feedback while internal auto-merge does not',
    () async {
      final a = await seedPerson(db, name: 'A');
      final b = await seedPerson(db);
      final c = await seedPerson(db);
      final d = await seedPerson(db);
      await seedFace(db, personId: a, seed: 1);
      await seedFace(db, personId: b, seed: 2);
      await seedFace(db, personId: c, seed: 3);
      await seedFace(db, personId: d, seed: 4);

      // Internal auto-merge (requestFeedback: false) leaves feedbackRevision null.
      await people.mergePeople(
        sourceId: b,
        targetId: a,
        requestFeedback: false,
      );
      expect(await feedbackRevision(), isNull);

      // Manual merge sets feedbackRevisionKey so App._sortFeedback runs a cascade.
      await people.mergePeople(sourceId: c, targetId: a);
      final rev1 = await feedbackRevision();
      expect(rev1, isNotNull);

      // Clear and verify mergeMany also triggers feedback.
      await (db.delete(db.settings)
            ..where((s) => s.key.equals(PeopleRepository.feedbackRevisionKey)))
          .go();
      await people.mergeMany([d], a);
      expect(await feedbackRevision(), isNotNull);
    },
  );

  test(
    'MagicOrganizeService hides background faces, enables Focus mode, rebuilds, and reports before/after counts',
    () async {
      final sara = await seedPerson(db, name: 'Sara');
      for (var i = 0; i < 6; i++) {
        await seedFace(db, personId: sara, seed: i + 1);
      }
      // Minor unnamed person (1 face) with a pending match suggestion that Focus mode filters out.
      final minor = await seedPerson(db);
      await seedFace(db, personId: minor, seed: 20);
      final minorCandidate = await seedFace(db, seed: 21);
      await db
          .into(db.reviewMatches)
          .insert(
            ReviewMatchesCompanion.insert(
              faceId: Value(minorCandidate),
              personId: minor,
              score: 0.4,
              margin: 0.1,
              decision: 'suggest',
            ),
          );
      // Tiny background face (< 40 px) to be hidden.
      final tiny = await seedFace(db, seed: 30);
      await (db.update(db.faces)..where((f) => f.id.equals(tiny))).write(
        const FacesCompanion(facePx: Value(24)),
      );
      // Unsorted good face that rebuild assigns to Sara.
      final goodUnsorted = await seedFace(db, seed: 31);

      expect((await settings.load()).peopleFocusMode, isFalse);

      api.groupingHandler = (req) {
        if (req.mode == 'apply' && req.stages.contains('match')) {
          final hasGood = req.pending.any((f) => f.id == goodUnsorted);
          return GroupingPlanResponse(
            mode: 'apply',
            assignments: hasGood
                ? [
                    FaceAssignment(
                      faceId: goodUnsorted,
                      personId: sara,
                      score: 0.82,
                      margin: 0.4,
                      decision: 'auto',
                    ),
                  ]
                : const [],
          );
        }
        return GroupingPlanResponse(mode: req.mode);
      };

      final progress = <MagicOrganizeProgress>[];
      final service = MagicOrganizeService(
        db: db,
        settings: settings,
        review: review,
        grouping: runner,
      );

      final result = await service.run(onProgress: progress.add);

      expect(result.skipped, isFalse);
      expect(progress.map((p) => p.stage).toSet(), {
        MagicOrganizeStage.preparing,
        MagicOrganizeStage.cleaningBackground,
        MagicOrganizeStage.focusingMain,
        MagicOrganizeStage.organizingLibrary,
        MagicOrganizeStage.finishing,
      });
      expect(progress.map((p) => p.rebuildStage).nonNulls, [
        GroupingRebuildStage.waiting,
        GroupingRebuildStage.preparing,
        GroupingRebuildStage.faces,
        GroupingRebuildStage.bodies,
        GroupingRebuildStage.review,
      ]);
      expect(result.backgroundHidden, 1);
      expect(result.hiddenFaceIds, [tiny]);
      expect(result.assigned, 1);
      expect(result.reviewBefore, 1);
      expect(result.reviewAfter, 0);
      expect((await settings.load()).peopleFocusMode, isTrue);

      // Tiny face is hidden and restorable via Undo.
      final tinyRow = await (db.select(
        db.faces,
      )..where((f) => f.id.equals(tiny))).getSingle();
      expect(tinyRow.hidden, isTrue);
      await BackgroundFaces(db).restore(result.hiddenFaceIds);
      final restoredRow = await (db.select(
        db.faces,
      )..where((f) => f.id.equals(tiny))).getSingle();
      expect(restoredRow.hidden, isFalse);
    },
  );

  test(
    'MagicOrganizeService handles offline PC gracefully while keeping local cleanup',
    () async {
      final tiny = await seedFace(db, seed: 10);
      await (db.update(db.faces)..where((f) => f.id.equals(tiny))).write(
        const FacesCompanion(facePx: Value(20)),
      );
      final offlineRunner = GroupingRunner(
        db: db,
        api: () => null,
        review: review,
        people: people,
      );
      final service = MagicOrganizeService(
        db: db,
        settings: settings,
        review: review,
        grouping: offlineRunner,
      );

      final result = await service.run();

      expect(result.skipped, isTrue);
      expect(result.backgroundHidden, 1);
      expect(result.hiddenFaceIds, [tiny]);
      expect((await settings.load()).peopleFocusMode, isTrue);
    },
  );

  testWidgets(
    'CascadeLearnedBanner displays auto-learned counts and dismisses on tap',
    (tester) async {
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: CascadeLearnedBanner()),
          ),
        ),
      );

      expect(find.byKey(const Key('cascade-learned-banner')), findsNothing);

      container
          .read(groupingCascadeNoticeProvider.notifier)
          .publish(
            GroupingCascadeNotice(
              assigned: 12,
              newPeople: 0,
              peopleMerged: 2,
              bodiesLinked: 3,
              reviewReduced: 18,
              timestamp: DateTime.now(),
            ),
          );
      await tester.pump();

      expect(find.byKey(const Key('cascade-learned-banner')), findsOneWidget);
      expect(find.textContaining('Review −18'), findsOneWidget);
      expect(find.textContaining('+12 faces'), findsOneWidget);
      expect(find.textContaining('2 merged'), findsOneWidget);
      expect(find.textContaining('+3 bodies'), findsOneWidget);

      await tester.tap(find.byKey(const Key('cascade-learned-dismiss')));
      await tester.pump();

      expect(find.byKey(const Key('cascade-learned-banner')), findsNothing);
    },
  );
}
