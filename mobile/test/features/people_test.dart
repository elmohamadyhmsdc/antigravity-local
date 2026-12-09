// S07 People, S08 Person detail and S09 Face picker.

import 'dart:async';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/repositories/media_queries.dart';
import 'package:antigravity_mobile/data/repositories/review_repository.dart';
import 'package:antigravity_mobile/features/people/person_detail_screen.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

class _DelayedCountQueries extends MediaQueries {
  _DelayedCountQueries(super.db);

  final total = Completer<int>();

  @override
  Future<int> count(MediaFilter filter) => total.future;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pumpAndSettle();
}

Future<void> _selectFace(WidgetTester tester, int id) async {
  final faces = find.byKey(const Key('tab-faces'));
  if (faces.evaluate().isNotEmpty) {
    await tester.ensureVisible(faces);
    await tester.tap(faces);
    await _settle(tester);
  }
  await tester.longPress(find.byKey(Key('face-$id')));
  await _settle(tester);
  await tester.tap(find.byKey(const Key('people-action-select')));
  await _settle(tester);
}

void main() {
  group('S07 People', () {
    appTest('an empty library says so and points to scanning', (
      tester,
      env,
    ) async {
      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/people')],
      );
      expect(find.text('No people yet'), findsOneWidget);
      expect(find.text('Scan library'), findsOneWidget);
    }, session: testSession);

    appTest(
      'people show their name, face count and the unsorted card; search and sort work',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara', createdAt: 1);
        final omar = await seedPerson(env.db, name: 'Omar', createdAt: 2);
        final unnamed = await seedPerson(
          env.db,
          name: null,
          createdAt: 3,
        ); // unnamed -> "Person 3"
        await env.db.customUpdate(
          'UPDATE persons SET pinned = 1 WHERE id = $unnamed',
        );
        for (var i = 0; i < 3; i++) {
          await seedFace(env.db, personId: sara, seed: i + 1);
        }
        await seedFace(env.db, personId: omar, seed: 10);
        await seedFace(env.db, seed: 20);
        await seedFace(env.db, seed: 21);

        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people')],
        );
        await _settle(tester);

        expect(find.text('Sara'), findsOneWidget);
        expect(find.text('3 faces'), findsOneWidget);
        expect(find.text('Omar'), findsOneWidget);
        expect(
          find.text('Person 3'),
          findsOneWidget,
          reason: 'an unnamed person still has a name on screen',
        );
        expect(find.byKey(const Key('unsorted-card')), findsOneWidget);
        expect(
          find.text('2 faces'),
          findsOneWidget,
          reason: 'the unsorted card counts the faces nobody owns',
        );

        // the most faces come first
        final saraAt = tester.getTopLeft(find.byKey(Key('person-$sara')));
        final omarAt = tester.getTopLeft(find.byKey(Key('person-$omar')));
        final saraFirst =
            saraAt.dy < omarAt.dy ||
            (saraAt.dy == omarAt.dy && saraAt.dx < omarAt.dx);
        expect(saraFirst, isTrue, reason: 'Sara has 3 faces, Omar 1');
        final unnamedAt = tester.getTopLeft(find.byKey(Key('person-$unnamed')));
        expect(
          omarAt.dy < unnamedAt.dy ||
              (omarAt.dy == unnamedAt.dy && omarAt.dx < unnamedAt.dx),
          isTrue,
          reason: 'a named person comes before a pinned unnamed person',
        );

        await tester.enterText(find.byKey(const Key('people-search')), 'om');
        await tester.pumpAndSettle();
        expect(find.text('Omar'), findsOneWidget);
        expect(find.text('Sara'), findsNothing);
        expect(
          find.byKey(const Key('unsorted-card')),
          findsNothing,
          reason: 'a search shows people only',
        );
      },
      session: testSession,
    );

    appTest(
      'tapping a person opens their page; the unsorted card opens the unsorted faces',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, seed: 1);
        await seedFace(env.db, seed: 2);
        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people')],
        );
        await _settle(tester);

        await tester.tap(find.byKey(const Key('unsorted-card')));
        await _settle(tester);
        expect(find.text('Unsorted'), findsWidgets);
        expect(find.byKey(const Key('face-grid')), findsOneWidget);
        await tester.pageBack();
        await _settle(tester);

        await tester.tap(find.byKey(Key('person-$sara')));
        await _settle(tester);
        expect(find.text('Media'), findsOneWidget);
        expect(find.byType(TabBar), findsOneWidget);
        expect(find.text('Identity & models'), findsOneWidget);
        expect(find.byKey(const Key('tab-faces')), findsOneWidget);
        expect(find.text('Faces (1)'), findsOneWidget);
        expect(find.text('Bodies'), findsOneWidget);
        await tester.tap(find.text('Identity & models'));
        await _settle(tester);
        expect(find.text('Suggestions'), findsOneWidget);
      },
      session: testSession,
    );
  });

  group('S08 Person detail', () {
    appTest('shows album media while the total is still loading', (
      tester,
      env,
    ) async {
      final person = await seedPerson(env.db, name: 'Sara');
      int? newest;
      for (var i = 1; i <= 91; i++) {
        newest = await seedMedia(env.db, asset: 'photo-$i', takenAt: i);
        await env.db
            .into(env.db.mediaAlbumLinks)
            .insert(
              MediaAlbumLinksCompanion.insert(
                mediaId: newest,
                personId: person,
              ),
            );
      }
      final queries = _DelayedCountQueries(env.db);
      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/people/$person'),
          mediaQueriesProvider.overrideWithValue(queries),
        ],
      );
      expect(find.byKey(Key('media-$newest')), findsOneWidget);
      expect(queries.total.isCompleted, isFalse);
      queries.total.complete(91);
      await _settle(tester);
      expect(
        tester
            .widget<GridView>(find.byKey(const Key('media-grid')))
            .childrenDelegate
            .estimatedChildCount,
        91,
      );
    }, session: testSession);
    appTest('rename, then delete (the faces survive, unsorted)', (
      tester,
      env,
    ) async {
      final p = await seedPerson(env.db, name: null);
      final face = await seedFace(env.db, personId: p, seed: 1);
      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/people/$p')],
      );
      await _settle(tester);
      expect(find.text('Person $p'), findsWidgets);

      await tester.tap(find.byKey(const Key('person-title')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('rename-field')), 'Lina');
      await tester.tap(find.byKey(const Key('rename-save')));
      await _settle(tester);
      expect(find.text('Lina'), findsWidgets);
      expect((await env.db.select(env.db.persons).get()).single.name, 'Lina');

      await tester.tap(find.byKey(const Key('person-menu')));
      await _settle(tester);
      await expandActionSections(tester);
      await tester.ensureVisible(find.text('Delete person'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete person'));
      await _settle(tester);
      expect(find.text('Delete Lina?'), findsOneWidget);
      await tester.tap(find.text('Delete').last);
      await _settle(tester);

      expect(await env.db.select(env.db.persons).get(), isEmpty);
      final f = (await env.db.select(env.db.faces).get()).single;
      expect(
        (f.id, f.personId),
        (face, null),
        reason: 'deleting a person never deletes their faces',
      );
    }, session: testSession);

    appTest(
      'a person that no longer exists shows a message instead of crashing',
      (tester, env) async {
        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/999')],
        );
        await _settle(tester);
        expect(find.text('This person no longer exists.'), findsOneWidget);
      },
      session: testSession,
    );

    appTest(
      'Suggestions: faces the PC thinks are this person can be added or rejected',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        await seedFace(env.db, personId: sara, seed: 1);
        final a = await seedFace(env.db, seed: 2);
        final b = await seedFace(env.db, seed: 3);
        for (final f in [a, b]) {
          await env.db
              .into(env.db.reviewMatches)
              .insert(
                ReviewMatchesCompanion.insert(
                  faceId: Value(f),
                  personId: sara,
                  score: 0.45,
                  margin: 0.1,
                  decision: 'suggest',
                ),
              );
        }
        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
        );
        await _settle(tester);
        await tester.tap(find.text('Identity & models'));
        await _settle(tester);
        await tester.ensureVisible(find.byKey(const Key('tab-suggestions')));

        expect(find.text('2 faces may be Sara'), findsOneWidget);
        expect(find.byKey(const Key('album-review-banner')), findsOneWidget);
        await tester.tap(find.byKey(const Key('suggestions-open-album')));
        await _settle(tester);
        await tester.tap(find.byKey(Key('album-review-f-$a')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('album-review-done')));
        await _settle(tester);
        await tester.tap(find.byKey(Key('album-review-f-$b')));
        await _settle(tester);
        await tester.tap(find.byKey(const Key('album-review-reject')));
        await _settle(tester);

        final faces = {
          for (final f in await env.db.select(env.db.faces).get())
            f.id: f.personId,
        };
        expect(faces[a], sara);
        expect(faces[b], isNull);
        expect(
          (await env.db.select(env.db.faceRejections).get()).map(
            (r) => (r.faceId, r.personId),
          ),
          [(b, sara)],
        );
        expect(find.byKey(const Key('album-review-grid')), findsNothing);
        expect(find.byKey(const Key('album-review-banner')), findsNothing);
      },
      session: testSession,
    );

    appTest(
      'character Suggestions displays saved matches while duplicates load',
      (tester, env) async {
        final id = await seedPerson(env.db, name: 'Riko');
        final face = await seedFace(env.db);
        await (env.db.update(env.db.persons)..where((p) => p.id.equals(id)))
            .write(const PersonsCompanion(kind: Value('character')));
        await (env.db.update(env.db.faces)..where((f) => f.id.equals(face)))
            .write(const FacesCompanion(kind: Value('character')));
        await env.db
            .into(env.db.reviewMatches)
            .insert(
              ReviewMatchesCompanion.insert(
                faceId: Value(face),
                personId: id,
                score: .60,
                margin: .2,
                decision: 'suggest',
              ),
            );
        final duplicates = Completer<List<ReviewDuplicateItem>>();
        await env.pump(
          tester,
          extra: [
            initialLocationProvider.overrideWithValue('/people/$id'),
            personDuplicatesProvider((
              id,
              'character',
            )).overrideWith((ref) => duplicates.future.asStream()),
          ],
        );
        await _settle(tester);
        await tester.tap(find.text('Identity & models'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        expect(find.text('1 face may be Riko'), findsOneWidget);
        expect(find.text('Loading saved suggestions…'), findsOneWidget);
        duplicates.complete([]);
        await _settle(tester);
        expect(find.text('1 face may be Riko'), findsOneWidget);
        expect(find.text('Loading saved suggestions…'), findsNothing);
      },
      session: testSession,
    );
  });

  group('S09 Face picker', () {
    appTest('long-press selects faces, "Assign to" a new person moves them', (
      tester,
      env,
    ) async {
      final a = await seedFace(env.db, seed: 1);
      final b = await seedFace(env.db, seed: 2);
      await seedFace(env.db, seed: 3);
      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/people/unsorted')],
      );
      await _settle(tester);

      await _selectFace(tester, a);
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await tester.tap(find.byKey(Key('face-$b')));
      await tester.pumpAndSettle();
      expect(find.text('2 selected'), findsOneWidget);

      await tester.tap(find.byKey(const Key('selection-assign')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('person-picker-new')));
      await _settle(tester);
      await tester.enterText(find.byKey(const Key('new-person-name')), 'Sara');
      await tester.tap(find.text('Create'));
      await _settle(tester);

      final person = (await env.db.select(env.db.persons).get()).single;
      expect(person.name, 'Sara');
      final owners = {
        for (final f in await env.db.select(env.db.faces).get())
          f.id: f.personId,
      };
      expect((owners[a], owners[b]), (person.id, person.id));
      expect(
        owners.values.where((v) => v == null).length,
        1,
        reason: 'the third face was not selected',
      );
      expect(
        find.text('2 selected'),
        findsNothing,
        reason: 'the selection is cleared',
      );
    }, session: testSession);

    appTest(
      '"Not this person" removes the faces from the person and remembers it',
      (tester, env) async {
        final sara = await seedPerson(env.db, name: 'Sara');
        final a = await seedFace(env.db, personId: sara, seed: 1);
        await seedFace(env.db, personId: sara, seed: 2);
        await env.pump(
          tester,
          extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
        );
        await _settle(tester);

        await _selectFace(tester, a);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('selection-reject')));
        await _settle(tester);

        expect(
          (await env.db.select(env.db.faces).get())
              .where((f) => f.personId == sara)
              .length,
          1,
        );
        final rejections = await env.db.select(env.db.faceRejections).get();
        expect(rejections.single.faceId, a);
      },
      session: testSession,
    );

    appTest('deleting selected faces asks first', (tester, env) async {
      final sara = await seedPerson(env.db, name: 'Sara');
      final a = await seedFace(env.db, personId: sara, seed: 1);
      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
      );
      await _settle(tester);
      await _selectFace(tester, a);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('selection-delete')));
      await _settle(tester);
      expect(find.text('Delete this face?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(await env.db.select(env.db.faces).get(), hasLength(1));

      await tester.tap(find.byKey(const Key('selection-delete')));
      await _settle(tester);
      await tester.tap(find.text('Delete').last);
      await _settle(tester);
      expect(await env.db.select(env.db.faces).get(), isEmpty);
    }, session: testSession);

    appTest('a single selected face can become the cover', (tester, env) async {
      final sara = await seedPerson(env.db, name: 'Sara');
      await seedFace(env.db, personId: sara, seed: 1, quality: 0.9);
      final low = await seedFace(env.db, personId: sara, seed: 2, quality: 0.3);
      await env.pump(
        tester,
        extra: [initialLocationProvider.overrideWithValue('/people/$sara')],
      );
      await _settle(tester);
      await _selectFace(tester, low);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('selection-cover')));
      await _settle(tester);
      expect(
        (await env.db.select(env.db.persons).get()).single.avatarFaceId,
        low,
      );
    }, session: testSession);
  });
}
