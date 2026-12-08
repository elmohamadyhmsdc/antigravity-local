// S10 quick review (one question at a time), words vs numbers, the People banner, the album
// "Review N photos" grid and the Remove-from-person sheet.

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, TestEnv env, String location) async {
  await env.pump(
    tester,
    extra: [initialLocationProvider.overrideWithValue(location)],
  );
  await _settle(tester);
}

Future<void> _match(AppDatabase db, int face, int person, double score) => db
    .into(db.reviewMatches)
    .insert(
      ReviewMatchesCompanion.insert(
        faceId: Value(face),
        personId: person,
        score: score,
        margin: 0.1,
        decision: 'suggest',
      ),
      mode: InsertMode.insertOrReplace,
    );

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(find.byKey(Key(key)));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(Key(key)));
  await _settle(tester);
}

String _question(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('quick-question'))).data!;

String _likelihood(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('quick-likelihood'))).data!;

String _progress(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('quick-progress'))).data!;

class _Matches {
  late int sara, anna, sure, unsure, other;
}

/// Sara and Anna with one face each, plus three unsorted faces the PC is more or less sure about.
Future<_Matches> _seedMatches(AppDatabase db) async {
  final m = _Matches();
  m.sara = await seedPerson(db, name: 'Sara');
  m.anna = await seedPerson(db, name: 'Anna');
  await seedFace(db, personId: m.sara, seed: 1);
  await seedFace(db, personId: m.anna, seed: 2);
  m.sure = await seedFace(db, seed: 3);
  m.unsure = await seedFace(db, seed: 4);
  m.other = await seedFace(db, seed: 5);
  await _match(db, m.sure, m.sara, 0.45); // very likely
  await _match(db, m.unsure, m.sara, 0.33); // maybe
  await _match(db, m.other, m.anna, 0.35); // likely
  return m;
}

void main() {
  group('Quick review', () {
    appTest('match batches show every member and allow exclusions', (
      tester,
      env,
    ) async {
      final person = await seedPerson(env.db, name: 'Sara');
      final ids = [
        for (var i = 0; i < 26; i++) await seedFace(env.db, seed: 500 + i),
      ];
      for (final id in ids) {
        await _match(env.db, id, person, 0.45);
      }
      await _open(tester, env, '/review');
      expect(_progress(tester), '1 of 2');
      expect(_question(tester), 'Do these 24 appearances belong to Sara?');
      await _tap(tester, 'quick-doubtful-${ids.first}');
      await _tap(tester, 'quick-yes');
      final rows = await env.db.select(env.db.faces).get();
      expect(rows.where((f) => f.personId == person), hasLength(23));
      expect(
        (await env.db.select(env.db.faceRejections).get()).single.faceId,
        ids.first,
      );
      expect(
        rows
            .where((f) => ids.skip(24).contains(f.id))
            .every((f) => f.personId == null),
        isTrue,
      );
    }, session: testSession);

    appTest('a session stops after 20 decisions without changing the rest', (
      tester,
      env,
    ) async {
      for (var i = 0; i < 21; i++) {
        final p = await seedPerson(env.db, name: 'Person $i');
        final f = await seedFace(env.db, seed: 700 + i);
        await _match(env.db, f, p, 0.45);
      }
      await _open(tester, env, '/review');
      expect(_progress(tester), '1 of 20');
      for (var i = 0; i < 20; i++) {
        await _tap(tester, 'quick-unsure');
      }
      expect(find.byKey(const Key('quick-session-done')), findsOneWidget);
      expect(
        (await env.db.select(env.db.faces).get()).every(
          (f) => f.personId == null,
        ),
        isTrue,
      );
      await tester.tap(find.text('Review next 20'));
      await _settle(tester);
      expect(_progress(tester), '1 of 1');
    }, session: testSession);

    appTest('weak suggestions remain in details without demanding a decision', (
      tester,
      env,
    ) async {
      final p = await seedPerson(env.db, name: 'Sara');
      final f = await seedFace(env.db);
      await _match(env.db, f, p, 0.28);
      await _open(tester, env, '/review');
      expect(find.byKey(const Key('quick-all-done')), findsOneWidget);
      expect(await env.db.select(env.db.reviewMatches).get(), hasLength(1));
      expect((await env.db.select(env.db.faces).get()).single.personId, isNull);
      expect(find.byKey(const Key('quick-see-all')), findsOneWidget);
    }, session: testSession);
    appTest(
      'yes, no and not sure, most certain first, each stored as the usual correction',
      (tester, env) async {
        final m = await _seedMatches(env.db);
        await _open(tester, env, '/review');

        expect(find.text('Quick review'), findsOneWidget);
        expect(_progress(tester), '1 of 3');
        expect(_question(tester), 'Is this Sara?');
        expect(_likelihood(tester), 'Very likely');
        expect(find.textContaining('%'), findsNothing);

        await _tap(tester, 'quick-yes');
        expect(
          (await (env.db.select(
            env.db.faces,
          )..where((f) => f.id.equals(m.sure))).getSingle()).personId,
          m.sara,
        );

        expect(_progress(tester), '2 of 3');
        expect(_question(tester), 'Is this Anna?');
        expect(_likelihood(tester), 'Likely');
        await _tap(tester, 'quick-no');
        final rejection =
            (await env.db.select(env.db.faceRejections).get()).single;
        expect((rejection.faceId, rejection.personId), (m.other, m.anna));

        expect(_progress(tester), '3 of 3');
        expect(_likelihood(tester), 'Likely');
        await _tap(tester, 'quick-unsure');
        final snooze = (await env.db.select(env.db.reviewSnoozes).get()).single;
        expect(snooze.questionKey, 'm:${m.unsure}:${m.sara}');
        expect(
          (await (env.db.select(
            env.db.faces,
          )..where((f) => f.id.equals(m.unsure))).getSingle()).personId,
          isNull,
          reason: '"Not sure" decides nothing',
        );
        expect(find.byKey(const Key('quick-all-done')), findsOneWidget);
        expect(
          find.textContaining("1 suggestions remain in detailed review"),
          findsOneWidget,
          reason: 'the snoozed question is still in the full lists',
        );
      },
      session: testSession,
    );

    appTest('"Not sure" stays parked until the score rises, then comes back', (
      tester,
      env,
    ) async {
      final m = await _seedMatches(env.db);
      await env.db.delete(env.db.reviewMatches).go();
      await _match(env.db, m.unsure, m.sara, 0.33);
      await _open(tester, env, '/review');
      await _tap(tester, 'quick-unsure');
      expect(find.byKey(const Key('quick-all-done')), findsOneWidget);

      // the next grouping run brings the same evidence: still parked
      await _match(env.db, m.unsure, m.sara, 0.34);
      await _settle(tester);
      expect(find.byKey(const Key('quick-all-done')), findsOneWidget);

      // new photos made the PC surer: asked again
      await _match(env.db, m.unsure, m.sara, 0.42);
      await _settle(tester);
      expect(_question(tester), 'Is this Sara?');
      expect(_likelihood(tester), 'Very likely');
    }, session: testSession);

    appTest('a parked new group returns once it has more faces', (
      tester,
      env,
    ) async {
      final a = await seedFace(env.db, seed: 11);
      final b = await seedFace(env.db, seed: 12);
      final c = await seedFace(env.db, seed: 13);
      await env.db
          .into(env.db.reviewGroups)
          .insert(
            ReviewGroupsCompanion.insert(
              faceIds: '[$a,$b]',
              cohesion: 0.5,
              quality: 0.7,
            ),
          );
      await _open(tester, env, '/review');
      expect(_question(tester), 'Who is this?');
      await _tap(tester, 'quick-unsure');
      expect(find.byKey(const Key('quick-all-done')), findsOneWidget);

      await env.db.delete(env.db.reviewGroups).go();
      await env.db
          .into(env.db.reviewGroups)
          .insert(
            ReviewGroupsCompanion.insert(
              faceIds: '[$a,$b,$c]',
              cohesion: 0.5,
              quality: 0.7,
            ),
          );
      await _settle(tester);
      expect(_question(tester), 'Who is this?');
      expect(find.text('3 photos of this face'), findsOneWidget);
    }, session: testSession);

    appTest('swiping right says yes, swiping left says no', (
      tester,
      env,
    ) async {
      final m = await _seedMatches(env.db);
      await _open(tester, env, '/review');
      await tester.drag(
        find.byKey(const Key('quick-card')),
        const Offset(400, 0),
      );
      await _settle(tester);
      expect(
        (await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(m.sure))).getSingle()).personId,
        m.sara,
      );
      await tester.drag(
        find.byKey(const Key('quick-card')),
        const Offset(-400, 0),
      );
      await _settle(tester);
      expect(
        (await env.db.select(env.db.faceRejections).get()).single.faceId,
        m.other,
      );
    }, session: testSession);

    appTest(
      'a face with no suggestion opens Unsorted directly from quick review',
      (tester, env) async {
        await seedFace(env.db);
        await _open(tester, env, '/review');

        expect(find.textContaining('face is still unsorted'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Unsorted'));
        await _settle(tester);
        expect(find.byKey(const Key('unsorted-auto-sort')), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      '"Who is this?" adds a group to an existing person or names a new one',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, seed: 1);
        final g1 = await seedFace(env.db, seed: 6, quality: 0.9);
        final g2 = await seedFace(env.db, seed: 7);
        final h1 = await seedFace(env.db, seed: 8);
        final h2 = await seedFace(env.db, seed: 9);
        for (final ids in ['[$g1,$g2]', '[$h1,$h2]']) {
          await env.db
              .into(env.db.reviewGroups)
              .insert(
                ReviewGroupsCompanion.insert(
                  faceIds: ids,
                  cohesion: 0.6,
                  quality: 0.7,
                ),
              );
        }
        await _open(tester, env, '/review');
        expect(_question(tester), 'Who is this?');
        expect(find.byKey(const Key('quick-group-faces')), findsOneWidget);

        await tester.enterText(find.byKey(const Key('quick-group-name')), 'Sa');
        await _settle(tester);
        await tester.tap(find.byKey(Key('quick-group-option-$sara')));
        await _settle(tester);
        expect(find.text('Adds these faces to Sara'), findsOneWidget);
        expect(find.text('Add to Sara'), findsOneWidget);
        await _tap(tester, 'quick-yes');
        final faces = {
          for (final f in await env.db.select(env.db.faces).get())
            f.id: f.personId,
        };
        expect((faces[g1], faces[g2]), (sara, sara));

        expect(_progress(tester), '2 of 2');
        await tester.enterText(
          find.byKey(const Key('quick-group-name')),
          'sara',
        );
        await _settle(tester);
        expect(
          find.text('Adds these faces to Sara'),
          findsOneWidget,
          reason: 'an exact existing name is the same as picking it',
        );
        await tester.enterText(
          find.byKey(const Key('quick-group-name')),
          'Lina',
        );
        await _settle(tester);
        await _tap(tester, 'quick-yes');
        final lina = (await env.db.select(env.db.persons).get()).singleWhere(
          (p) => p.name == 'Lina',
        );
        final after = {
          for (final f in await env.db.select(env.db.faces).get())
            f.id: f.personId,
        };
        expect((after[h1], after[h2]), (lina.id, lina.id));
        expect(await env.db.select(env.db.reviewGroups).get(), isEmpty);
      },
      session: testSession,
    );

    appTest(
      '"Same person?" merges; "Is this Sara? Recognised by a face" links the body',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        final unnamed = await seedPerson(env.db);
        await seedFace(env.db, personId: sara, seed: 1);
        await seedFace(env.db, personId: sara, seed: 2);
        final moved = await seedFace(env.db, personId: unnamed, seed: 3);
        await env.db
            .into(env.db.reviewDuplicates)
            .insert(
              ReviewDuplicatesCompanion.insert(
                personA: sara,
                personB: unnamed,
                score: 0.5,
              ),
            );
        final body = await seedBody(env.db, appearance: outfit(1));
        await env.db
            .into(env.db.reviewBodyLinks)
            .insert(
              ReviewBodyLinksCompanion.insert(
                bodyId: Value(body),
                personId: sara,
                method: 'weak_face',
                confidence: 0.35,
              ),
            );
        await _open(tester, env, '/review');

        expect(_question(tester), 'Same person?');
        expect(_likelihood(tester), 'Likely');
        expect(find.byKey(Key('quick-pair-$sara')), findsOneWidget);
        await _tap(tester, 'quick-yes');
        expect((await env.db.select(env.db.persons).get()).single.id, sara);
        expect(
          (await (env.db.select(
            env.db.faces,
          )..where((f) => f.id.equals(moved))).getSingle()).personId,
          sara,
        );

        expect(_question(tester), 'Is this Sara?');
        expect(
          _likelihood(tester),
          'Recognised by a small or blurry face · Likely',
        );
        await _tap(tester, 'quick-yes');
        final row = await (env.db.select(
          env.db.bodies,
        )..where((b) => b.id.equals(body))).getSingle();
        expect(row.personId, sara);
        expect(find.byKey(const Key('quick-all-done')), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'Advanced details shows percentages and makes the four tabs the default',
      (tester, env) async {
        await _seedMatches(env.db);
        await _open(tester, env, '/review');
        expect(_likelihood(tester), 'Very likely');

        await tester.tap(find.byKey(const Key('quick-menu')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('quick-advanced')));
        await _settle(tester);
        expect(await env.db.setting('review.advanced'), '1');
        expect(
          _likelihood(tester),
          '45% alike',
          reason: 'numbers right away, still on the quick review',
        );
        expect(find.byKey(const Key('quick-question')), findsOneWidget);

        await tester.tap(find.byKey(const Key('quick-see-all')));
        await _settle(tester);
        expect(find.byKey(const Key('review-tab-matches')), findsOneWidget);
      },
      session: testSession,
    );

    appTest('with Advanced details on, /review opens the four tabs', (
      tester,
      env,
    ) async {
      await _seedMatches(env.db);
      await env.db.putSetting('review.advanced', '1');
      await _open(tester, env, '/review');
      expect(find.byKey(const Key('review-tab-matches')), findsOneWidget);
      expect(find.byKey(const Key('quick-question')), findsNothing);
      await tester.tap(find.byKey(const Key('review-open-quick')));
      await _settle(tester);
      expect(find.byKey(const Key('quick-question')), findsOneWidget);
    }, session: testSession);
  });

  group('Entry points', () {
    appTest('People shows how many questions wait and opens the quick review', (
      tester,
      env,
    ) async {
      await _seedMatches(env.db);
      await _open(tester, env, '/people');
      expect(find.text('Review (3)'), findsOneWidget);
      await tester.tap(find.byKey(const Key('people-review-banner')));
      await _settle(tester);
      expect(find.text('Choose type to review'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'People'));
      await _settle(tester);
      expect(find.byKey(const Key('quick-question')), findsOneWidget);
    }, session: testSession);

    appTest('album review saves only the tiles selected for each decision', (
      tester,
      env,
    ) async {
      final m = await _seedMatches(env.db);
      final body = await seedBody(env.db, appearance: outfit(2));
      await env.db
          .into(env.db.reviewBodyLinks)
          .insert(
            ReviewBodyLinksCompanion.insert(
              bodyId: Value(body),
              personId: m.sara,
              method: 'weak_face',
              confidence: 0.8,
            ),
          );
      await _open(tester, env, '/people/${m.sara}');
      expect(find.text('Review 3 photos'), findsOneWidget);
      await tester.tap(find.byKey(const Key('album-review-banner')));
      await _settle(tester);

      expect(find.byKey(const Key('album-review-grid')), findsOneWidget);
      final summary = find.byKey(const Key('album-review-summary'));
      final selectShown = find.byKey(const Key('album-review-select-visible'));
      await tester.tap(find.byKey(const Key('album-review-filter-b')));
      await tester.pump();
      await tester.tap(selectShown);
      await tester.pump();
      expect(tester.widget<Text>(summary).data, '1 selected');
      await tester.tap(find.byKey(const Key('album-review-filter-f')));
      await tester.pump();
      await tester.tap(selectShown);
      await tester.pump();
      expect(tester.widget<Text>(summary).data, '3 selected');
      await tester.tap(find.byKey(const Key('album-review-clear-selection')));
      await tester.tap(find.byKey(const Key('album-review-filter-all')));
      await tester.pump();
      final add = find.byKey(const Key('album-review-done'));
      final reject = find.byKey(const Key('album-review-reject'));
      expect(tester.widget<FilledButton>(add).onPressed, isNull);
      expect(tester.widget<TextButton>(reject).onPressed, isNull);
      await tester.tap(find.byKey(Key('album-review-f-${m.unsure}')));
      await _settle(tester);
      await tester.tap(reject);
      await _settle(tester);
      expect(tester.widget<FilledButton>(add).onPressed, isNull);
      expect(await env.db.select(env.db.faceConfirmations).get(), isEmpty);

      await tester.tap(find.byKey(Key('album-review-f-${m.sure}')));
      await tester.tap(find.byKey(Key('album-review-b-$body')));
      await _settle(tester);
      await tester.tap(add);
      await _settle(tester);
      final faces = {
        for (final f in await env.db.select(env.db.faces).get())
          f.id: f.personId,
      };
      expect(faces[m.sure], m.sara);
      expect(faces[m.unsure], isNull);
      expect(
        (await env.db.select(env.db.faceRejections).get()).map(
          (r) => (r.faceId, r.personId),
        ),
        [(m.unsure, m.sara)],
      );
      final linked = await (env.db.select(
        env.db.bodies,
      )..where((b) => b.id.equals(body))).getSingle();
      expect(linked.personId, m.sara);
      expect(faces[m.other], isNull, reason: "Anna's suggestion untouched");
      expect(find.byKey(const Key('album-review-banner')), findsNothing);
    }, session: testSession);

    appTest('Remove from person: "This is someone else" records a rejection', (
      tester,
      env,
    ) async {
      final sara = await seedPerson(env.db, name: 'Sara');
      final face = await seedFace(env.db, personId: sara, seed: 1);
      await seedFace(env.db, personId: sara, seed: 2);
      await _open(tester, env, '/people/$sara');
      await tester.ensureVisible(find.byKey(const Key('tab-faces')));
      await tester.tap(find.byKey(const Key('tab-faces')));
      await _settle(tester);
      await tester.tap(find.byKey(Key('face-menu-$face')));
      await _settle(tester);
      await expandActionSections(tester);
      await tester.ensureVisible(find.byKey(const Key('people-action-remove')));
      await tester.tap(find.byKey(const Key('people-action-remove')));
      await _settle(tester);
      expect(find.byKey(const Key('people-action-notAFace')), findsOneWidget);
      expect(find.byKey(const Key('people-action-moveTo')), findsOneWidget);
      await tester.tap(find.byKey(const Key('people-action-someoneElse')));
      await _settle(tester);
      final row = (await env.db.select(env.db.faceRejections).get()).single;
      expect((row.faceId, row.personId), (face, sara));
      expect(
        (await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(face))).getSingle()).personId,
        isNull,
      );
    }, session: testSession);

    appTest('Remove from person: "Not a face" hides it', (tester, env) async {
      final sara = await seedPerson(env.db, name: 'Sara');
      final face = await seedFace(env.db, personId: sara, seed: 1);
      await seedFace(env.db, personId: sara, seed: 2);
      await _open(tester, env, '/people/$sara');
      await tester.ensureVisible(find.byKey(const Key('tab-faces')));
      await tester.tap(find.byKey(const Key('tab-faces')));
      await _settle(tester);
      await tester.tap(find.byKey(Key('face-menu-$face')));
      await _settle(tester);
      await expandActionSections(tester);
      await tester.ensureVisible(find.byKey(const Key('people-action-remove')));
      await tester.tap(find.byKey(const Key('people-action-remove')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('people-action-notAFace')));
      await _settle(tester);
      final row = await (env.db.select(
        env.db.faces,
      )..where((f) => f.id.equals(face))).getSingle();
      expect(row.hidden, isTrue);
    }, session: testSession);

    appTest('the photo viewer lists every face with a pencil to reassign it', (
      tester,
      env,
    ) async {
      final sara = await seedPerson(env.db, name: 'Sara');
      final anna = await seedPerson(env.db, name: 'Anna');
      final photo = await seedMedia(env.db, asset: 'a');
      final face = await seedFace(
        env.db,
        mediaId: photo,
        personId: sara,
        seed: 1,
      );
      final stranger = await seedFace(env.db, mediaId: photo, seed: 2, x: 0.5);
      await _open(tester, env, '/media/$photo');
      await tester.tap(find.text('Details'));
      await _settle(tester);
      expect(find.byKey(Key('who-edit-$face')), findsOneWidget);
      expect(find.byKey(Key('who-edit-$stranger')), findsOneWidget);
      expect(find.text('Unknown'), findsOneWidget);

      final correct = find.byKey(Key('who-edit-$face'));
      await tester.drag(
        find.byKey(const Key('inspector-peek-bar')),
        const Offset(0, -220),
      );
      await _settle(tester);
      await tester.ensureVisible(correct);
      await tester.tap(correct);
      await _settle(tester);
      await tester.tap(find.byKey(Key('person-picker-$anna')));
      await _settle(tester);
      expect(
        (await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(face))).getSingle()).personId,
        anna,
      );
    }, session: testSession);
    appTest(
      '"Are you sure these are Sara?": tap the wrong ones, one answer settles the batch',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        final fine = [
          for (var i = 0; i < 3; i++)
            await seedFace(env.db, personId: sara, seed: 1 + i),
        ];
        final odd = await seedFace(env.db, personId: sara, seed: 50);
        for (final id in [...fine, odd]) {
          await env.db
              .into(env.db.reviewDoubtful)
              .insert(
                ReviewDoubtfulCompanion.insert(
                  faceId: Value(id),
                  personId: sara,
                  score: id == odd ? 0.1 : 0.3,
                ),
              );
        }
        await _open(tester, env, '/review');

        expect(_question(tester), 'Are you sure these are Sara?');
        expect(find.byKey(const Key('quick-doubtful-faces')), findsOneWidget);

        await tester.tap(find.byKey(Key('quick-doubtful-$odd')));
        await _settle(tester);
        await _tap(tester, 'quick-yes'); // "Remove 1, keep 3"

        final faces = {
          for (final f in await env.db.select(env.db.faces).get()) f.id: f,
        };
        expect(faces[odd]!.personId, isNull);
        expect(faces[fine.first]!.personId, sara);
        expect(
          (await env.db.select(env.db.faceConfirmations).get())
              .map((c) => c.faceId)
              .toSet(),
          fine.toSet(),
        );
        expect(
          (await env.db.select(env.db.faceRejections).get()).single.faceId,
          odd,
        );
        expect(find.byKey(const Key('quick-all-done')), findsOneWidget);
      },
      session: testSession,
    );
    appTest(
      '"Ignore": a group nobody cares about never comes back - and Undo brings it back',
      (tester, env) async {
        final faces = [
          for (var i = 0; i < 3; i++) await seedFace(env.db, seed: 70 + i),
        ];
        await env.db
            .into(env.db.reviewGroups)
            .insert(
              ReviewGroupsCompanion.insert(
                faceIds: '[${faces.join(',')}]',
                cohesion: 0.7,
                quality: 0.8,
              ),
            );
        await _open(tester, env, '/review');
        expect(_question(tester), 'Who is this?');

        await _tap(tester, 'quick-ignore');

        final rows = await env.db.select(env.db.faces).get();
        expect(
          rows.every((f) => f.reviewDismissed && f.personId == null),
          isTrue,
        );
        expect(find.byKey(const Key('quick-all-done')), findsOneWidget);
        expect(find.widgetWithText(FilledButton, 'Unsorted'), findsNothing);
        expect(find.textContaining('Ignored 3 faces'), findsOneWidget);

        await tester.tap(find.text('Undo'));
        await _settle(tester);
        final back = await env.db.select(env.db.faces).get();
        expect(back.every((f) => !f.reviewDismissed), isTrue);
      },
      session: testSession,
    );

    appTest(
      '"Ignore" on a face the PC thinks is Sara: the face is dismissed, nothing is assigned or rejected',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, seed: 1);
        final stray = await seedFace(env.db, seed: 3);
        await _match(env.db, stray, sara, 0.45);
        await _open(tester, env, '/review');
        expect(_question(tester), 'Is this Sara?');

        await _tap(tester, 'quick-ignore');

        final row = await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.equals(stray))).getSingle();
        expect(row.reviewDismissed, isTrue);
        expect(row.personId, isNull);
        expect(await env.db.select(env.db.faceRejections).get(), isEmpty);
        expect(await env.db.select(env.db.reviewMatches).get(), isEmpty);
      },
      session: testSession,
    );

    appTest(
      '"Ignore" on the doubtful faces of a person takes them off her for good',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        final odd = [
          for (var i = 0; i < 2; i++)
            await seedFace(env.db, personId: sara, seed: 40 + i),
        ];
        for (final id in odd) {
          await env.db
              .into(env.db.reviewDoubtful)
              .insert(
                ReviewDoubtfulCompanion.insert(
                  faceId: Value(id),
                  personId: sara,
                  score: 0.1,
                ),
              );
        }
        await _open(tester, env, '/review');

        await _tap(tester, 'quick-ignore');

        final rows = await (env.db.select(
          env.db.faces,
        )..where((f) => f.id.isIn(odd))).get();
        expect(
          rows.every((f) => f.personId == null && f.reviewDismissed),
          isTrue,
        );
        expect((await env.db.select(env.db.faceRejections).get()).length, 2);
      },
      session: testSession,
    );
    appTest(
      'one tap moves the suggested face and leaves the other decision open',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        final omar = await seedPerson(env.db, name: 'Omar');
        final strayed = await seedFace(env.db, personId: sara, seed: 60);
        final other = await seedFace(env.db, personId: sara, seed: 61);
        await env.db
            .into(env.db.reviewDoubtful)
            .insert(
              ReviewDoubtfulCompanion.insert(
                faceId: Value(strayed),
                personId: sara,
                score: 0.1,
                suggestedPersonId: Value(omar),
                suggestedScore: const Value(0.6),
              ),
            );
        await env.db
            .into(env.db.reviewDoubtful)
            .insert(
              ReviewDoubtfulCompanion.insert(
                faceId: Value(other),
                personId: sara,
                score: 0.2,
              ),
            );
        await _open(tester, env, '/review');
        expect(find.byKey(const Key('quick-doubtful-move')), findsOneWidget);

        expect(find.text('Move 1 to Omar'), findsOneWidget);
        await _tap(tester, 'quick-doubtful-move');

        final rows = {
          for (final f in await env.db.select(env.db.faces).get()) f.id: f,
        };
        expect(rows[strayed]!.personId, omar, reason: 'it had a better home');
        expect(
          rows[other]!.personId,
          sara,
          reason: 'this face is still waiting for a decision',
        );
        expect(_question(tester), 'Is this Sara?');
        expect(find.byKey(const Key('quick-doubtful-move')), findsNothing);
        expect(
          (await env.db.select(env.db.faceConfirmations).get()).single.personId,
          omar,
        );
        expect(
          (await env.db.select(env.db.faceRejections).get()).single.personId,
          sara,
        );
      },
      session: testSession,
    );
  });
}
