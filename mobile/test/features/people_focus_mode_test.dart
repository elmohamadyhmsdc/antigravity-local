import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/people_repository.dart';
import 'package:antigravity_mobile/data/repositories/review_questions.dart';
import 'package:antigravity_mobile/data/repositories/review_repository.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

void main() {
  group('Focus Mode on PeopleScreen', () {
    appTest(
      'toggles Focus Mode, hides low-count unnamed strangers, keeps named/pinned/favorite/high-count, and reveals via minor pill',
      (tester, env) async {
        final named = await seedPerson(env.db, name: 'Sara', createdAt: 1);
        await seedFace(env.db, personId: named, seed: 1);

        final pinnedMinor = await seedPerson(env.db, name: null, createdAt: 2);
        await env.db.customUpdate(
          'UPDATE persons SET pinned = 1 WHERE id = $pinnedMinor',
        );
        await seedFace(env.db, personId: pinnedMinor, seed: 2);

        final favMinor = await seedPerson(env.db, name: null, createdAt: 3);
        await env.db.customUpdate(
          'UPDATE persons SET favorite = 1 WHERE id = $favMinor',
        );
        await seedFace(env.db, personId: favMinor, seed: 3);

        final mainCastUnnamed = await seedPerson(
          env.db,
          name: null,
          createdAt: 4,
        );
        for (var i = 0; i < 5; i++) {
          await seedFace(env.db, personId: mainCastUnnamed, seed: 10 + i);
        }

        final minor1 = await seedPerson(env.db, name: null, createdAt: 5);
        await seedFace(env.db, personId: minor1, seed: 20);
        final minor2 = await seedPerson(env.db, name: null, createdAt: 6);
        await seedFace(env.db, personId: minor2, seed: 21);

        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people')],
        );
        await _settle(tester);

        // Initially Focus Mode is OFF: all 6 people are visible, no minor pill.
        expect(find.byKey(Key('person-$named')), findsOneWidget);
        expect(find.byKey(Key('person-$minor1')), findsOneWidget);
        expect(find.byKey(Key('person-$minor2')), findsOneWidget);
        expect(find.byKey(const Key('people-minor-pill')), findsNothing);

        // Focus mode lives in the filter sheet.
        await tester.tap(find.byKey(const Key('people-filters')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('people-focus-toggle')));
        await _settle(tester);

        expect(find.byKey(Key('person-$named')), findsOneWidget);
        expect(find.byKey(Key('person-$pinnedMinor')), findsOneWidget);
        expect(find.byKey(Key('person-$favMinor')), findsOneWidget);
        expect(find.byKey(Key('person-$mainCastUnnamed')), findsOneWidget);
        expect(find.byKey(Key('person-$minor1')), findsNothing);
        expect(find.byKey(Key('person-$minor2')), findsNothing);
        expect(find.byKey(const Key('people-minor-pill')), findsOneWidget);
        expect(find.text('Other & background (2)'), findsOneWidget);

        // Setting is persisted.
        expect((await AppSettings(env.db).load()).peopleFocusMode, isTrue);

        // Tapping the minor pill toggles minor people inline.
        final background = find.byKey(const Key('people-minor-pill'));
        await tester.ensureVisible(background);
        await tester.tap(background);
        await _settle(tester);
        expect(find.byKey(Key('person-$minor1')), findsOneWidget);
        expect(find.byKey(Key('person-$minor2')), findsOneWidget);
        expect(find.text('Other & background (2)'), findsOneWidget);
      },
      session: testSession,
    );
  });

  group('Focus Mode on Review questions', () {
    test(
      'filters low-count unnamed stranger groups, matches, and stranger-only duplicates while preserving main cast',
      () {
        final now = DateTime(2026);
        final sara = PersonSummary(
          id: 1,
          name: 'Sara',
          faceCount: 2,
          avatarCropPath: null,
          createdAt: now,
        );
        final mainUnnamed = PersonSummary(
          id: 2,
          name: null,
          faceCount: 6,
          avatarCropPath: null,
          createdAt: now,
        );
        final minorA = PersonSummary(
          id: 3,
          name: null,
          faceCount: 2,
          avatarCropPath: null,
          createdAt: now,
        );
        final minorB = PersonSummary(
          id: 4,
          name: null,
          faceCount: 1,
          avatarCropPath: null,
          createdAt: now,
        );

        final matches = [
          ReviewMatchGroup(
            person: sara,
            faces: const [
              ReviewMatchFace(
                faceId: 10,
                cropPath: null,
                score: 0.45,
                decision: 'suggest',
              ),
            ],
          ),
          ReviewMatchGroup(
            person: minorA,
            faces: const [
              ReviewMatchFace(
                faceId: 11,
                cropPath: null,
                score: 0.45,
                decision: 'suggest',
              ),
            ],
          ),
        ];
        final groups = [
          const ReviewGroupItem(
            id: 1,
            faces: [
              ReviewGroupFace(faceId: 20, cropPath: null, quality: 0.8),
              ReviewGroupFace(faceId: 21, cropPath: null, quality: 0.8),
            ],
            cohesion: 0.6,
            quality: 0.8,
          ),
          ReviewGroupItem(
            id: 2,
            faces: [
              for (var i = 0; i < 5; i++)
                ReviewGroupFace(faceId: 30 + i, cropPath: null, quality: 0.8),
            ],
            cohesion: 0.6,
            quality: 0.8,
          ),
        ];
        final duplicates = [
          ReviewDuplicateItem(a: minorA, b: minorB, score: 0.56),
          ReviewDuplicateItem(a: mainUnnamed, b: minorB, score: 0.56),
        ];

        final allQuestions = buildQuestions(
          matches: matches,
          groups: groups,
          duplicates: duplicates,
          outfits: const [],
        );
        expect(allQuestions, hasLength(6));

        final focused = buildQuestions(
          matches: matches,
          groups: groups,
          duplicates: duplicates,
          outfits: const [],
          focusMode: true,
          focusMinFaces: 5,
        );
        expect(focused.map((q) => q.key).toSet(), {
          'm:10:1', // Sara match kept
          'g:30', // 5-face group kept
          'd:2:4', // mainUnnamed + minorB duplicate kept
        });
      },
    );

    appTest(
      'reviewCountsProvider and reviewCountsByKindProvider update total when peopleFocusMode changes while preserving rawTotal',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, seed: 1);
        final minor = await seedPerson(env.db, name: null);
        await seedFace(env.db, personId: minor, seed: 2);

        final mSara = await seedFace(env.db, seed: 3);
        final mMinor = await seedFace(env.db, seed: 4);
        final g1 = await seedFace(env.db, seed: 5);
        final g2 = await seedFace(env.db, seed: 6);

        await env.db
            .into(env.db.reviewMatches)
            .insert(
              ReviewMatchesCompanion.insert(
                faceId: Value(mSara),
                personId: sara,
                score: 0.45,
                margin: 0.1,
                decision: 'suggest',
              ),
            );
        await env.db
            .into(env.db.reviewMatches)
            .insert(
              ReviewMatchesCompanion.insert(
                faceId: Value(mMinor),
                personId: minor,
                score: 0.45,
                margin: 0.1,
                decision: 'suggest',
              ),
            );
        await env.db
            .into(env.db.reviewGroups)
            .insert(
              ReviewGroupsCompanion.insert(
                faceIds: '[$g1,$g2]',
                cohesion: 0.6,
                quality: 0.8,
              ),
            );

        ReviewCounts? counts;
        ReviewCounts? countsByKind;
        await tester.pumpWidget(
          ProviderScope(
            overrides: env.overrides,
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  counts = ref.watch(reviewCountsProvider).value;
                  countsByKind = ref
                      .watch(reviewCountsByKindProvider('person'))
                      .value;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await _settle(tester);

        expect(counts?.total, 3);
        expect(counts?.rawTotal, 3);
        expect(countsByKind?.total, 3);

        await AppSettings(env.db).setPeopleFocusMode(true);
        await _settle(tester);

        expect(counts?.total, 1);
        expect(counts?.decisions, 1);
        expect(counts?.rawTotal, 3);
        expect(countsByKind?.total, 1);
        expect(countsByKind?.rawTotal, 3);
      },
      session: testSession,
    );
  });
}
