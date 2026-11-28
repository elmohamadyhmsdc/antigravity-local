import 'dart:convert';
import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/features/media/media_screen.dart';
import 'package:antigravity_mobile/features/review/review_media_viewer.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

final _photo = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAWElEQVRIDbXBAQEAAAABIF433wpV5KnIU5GnIk9Fnoo8FXkq8lTkqchTkaciT0WeijwVeSryVOSpyFORpyJPRZ6KPBV5KvJU5KnIU5GnIk9Fnoo8FXkq8jThJy0h7YJJqAAAAABJRU5ErkJggg==',
);

Future<void> _open(WidgetTester tester, TestEnv env) => env.pump(
  tester,
  extra: [initialLocationProvider.overrideWithValue('/review?view=all')],
);

Future<void> _viewerSettle(WidgetTester tester) async {
  // Codec creation and frame decoding each cross the real engine event loop.
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }
  await tester.pumpAndSettle();
}

void main() {
  appTest('a new group can be assigned from its photo viewer', (
    tester,
    env,
  ) async {
    final person = await seedPerson(env.db, name: 'Sara');
    final faces = [
      await seedFace(env.db, seed: 1),
      await seedFace(env.db, seed: 2),
    ];
    final group = await env.db
        .into(env.db.reviewGroups)
        .insert(
          ReviewGroupsCompanion.insert(
            faceIds: jsonEncode(faces),
            cohesion: .8,
            quality: .8,
          ),
        );
    await _open(tester, env);
    await tester.tap(find.byKey(const Key('review-tab-groups')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('group-view-all-$group')));
    await _viewerSettle(tester);
    await tester.tap(find.byKey(const Key('review-viewer-yes')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('person-picker-$person')));
    await _viewerSettle(tester);
    expect(find.byKey(const Key('review-photo-pages')), findsNothing);
    expect(
      (await env.db.select(env.db.faces).get()).map((face) => face.personId),
      [person, person],
    );
  }, session: testSession);

  appTest(
    'dismissed face can be inspected and returned to Unsorted from its detail',
    (tester, env) async {
      final media = await seedMedia(env.db);
      final face = await seedFace(env.db, mediaId: media);
      await (env.db.update(env.db.faces)..where((row) => row.id.equals(face)))
          .write(const FacesCompanion(reviewDismissed: Value(true)));
      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/review?queue=excluded'),
        ],
      );
      await tester.tap(find.byKey(const Key('excluded-facesDismissed')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('excluded-entry-$face')), findsOneWidget);
      await tester.tap(find.text('Source photo'));
      await _viewerSettle(tester);
      expect(find.byKey(const Key('review-open-in-gallery')), findsOneWidget);
      await tester.tap(find.byKey(const Key('review-open-in-gallery')));
      await _viewerSettle(tester);
      expect(find.byType(MediaScreen), findsOneWidget);
      await tester.pageBack();
      await _viewerSettle(tester);
      await tester.tap(find.byKey(const Key('review-viewer-yes')));
      await _viewerSettle(tester);
      expect(find.text('No items in this category'), findsOneWidget);
      expect(
        (await env.db.select(env.db.faces).get()).single.reviewDismissed,
        isFalse,
      );
    },
    session: testSession,
  );

  appTest(
    'an unsorted face can be assigned from its photo without leaving review',
    (tester, env) async {
      final person = await seedPerson(env.db, name: 'Sara');
      final face = await seedFace(env.db);
      await env.pump(
        tester,
        extra: [
          initialLocationProvider.overrideWithValue('/review?queue=unsorted'),
        ],
      );
      await tester.tap(find.byKey(Key('face-$face')));
      await _viewerSettle(tester);
      await tester.tap(find.byKey(const Key('review-viewer-yes')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('person-picker-$person')));
      await _viewerSettle(tester);
      expect((await env.db.select(env.db.faces).get()).single.personId, person);
      expect(find.byKey(const Key('review-photo-pages')), findsNothing);
    },
    session: testSession,
  );

  appTest('assignment comparison applies both the kept and excluded faces', (
    tester,
    env,
  ) async {
    final person = await seedPerson(env.db, name: 'Sara');
    final keep = await seedFace(env.db, personId: person, seed: 1);
    final remove = await seedFace(env.db, personId: person, seed: 2);
    for (final (face, score) in [(keep, .4), (remove, .1)]) {
      await env.db
          .into(env.db.reviewDoubtful)
          .insert(
            ReviewDoubtfulCompanion.insert(
              faceId: Value(face),
              personId: person,
              score: score,
            ),
          );
    }
    await env.pump(
      tester,
      extra: [
        initialLocationProvider.overrideWithValue('/review?queue=doubtful'),
      ],
    );
    await tester.tap(find.byKey(Key('doubtful-view-$remove')));
    await _viewerSettle(tester);
    await tester.tap(find.byKey(const Key('review-viewer-include')));
    await tester.pumpAndSettle();
    expect(find.text('1 to keep · 1 to remove'), findsOneWidget);
    await tester.tap(find.byKey(const Key('review-viewer-yes')));
    await _viewerSettle(tester);
    expect(
      (await env.db.select(env.db.faceRejections).get()).single.faceId,
      remove,
    );
    expect(
      (await env.db.select(env.db.faceConfirmations).get()).single.faceId,
      keep,
    );
  }, session: testSession);

  appTest('comparison keeps the chosen reference while deciding a batch', (
    tester,
    env,
  ) async {
    final person = await seedPerson(env.db, name: 'Sara');
    final media = await seedMedia(env.db, asset: 'comparison-source');
    env.library.bytes['comparison-source'] = _photo;
    await seedFace(env.db, personId: person, mediaId: media, seed: 1);
    await seedFace(env.db, personId: person, mediaId: media, seed: 2);
    final first = await seedFace(env.db, mediaId: media, seed: 3, quality: .9);
    final second = await seedFace(env.db, mediaId: media, seed: 4, quality: .8);
    for (final (face, score) in [(first, .9), (second, .8)]) {
      await env.db
          .into(env.db.reviewMatches)
          .insert(
            ReviewMatchesCompanion.insert(
              faceId: Value(face),
              personId: person,
              score: score,
              margin: .1,
              decision: 'suggest',
            ),
          );
    }
    await _open(tester, env);
    await tester.tap(find.byKey(Key('match-compare-$person')));
    await _viewerSettle(tester);
    final reference = find.byKey(const Key('review-reference-pane'));
    final previousReference = find.descendant(
      of: reference,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is IconButton && widget.tooltip == 'Previous known photo',
      ),
    );
    await tester.tap(find.byTooltip('Next known photo'));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(previousReference).onPressed, isNotNull);

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('1 / 2'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '2');
    await tester.tap(find.widgetWithText(FilledButton, 'Go to photo'));
    await _viewerSettle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(tester.widget<IconButton>(previousReference).onPressed, isNotNull);

    await tester.tap(find.byKey(const Key('review-open-photo-grid')));
    await tester.pumpAndSettle();
    final secondCheck = find.byKey(const Key('review-grid-select-1'));
    await tester.tap(find.byKey(const Key('review-grid-deselect-all')));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(secondCheck).value, isFalse);
    await tester.tap(find.byKey(const Key('review-grid-select-all')));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(secondCheck).value, isTrue);
    await tester.tap(secondCheck);
    await tester.tap(find.byKey(const Key('review-grid-photo-1')));
    await _viewerSettle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(tester.widget<IconButton>(previousReference).onPressed, isNotNull);
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const Key('review-viewer-include')),
          )
          .value,
      isFalse,
    );
    await tester.tap(find.byKey(const Key('review-viewer-yes')));
    await _viewerSettle(tester);
    expect(reference, findsNothing);
    expect(
      (await env.db.select(env.db.faceRejections).get()).single.faceId,
      second,
    );
    final kept = await (env.db.select(
      env.db.faces,
    )..where((f) => f.id.equals(first))).getSingle();
    expect(kept.personId, person);
  }, session: testSession);

  appTest('album review automatically shows context for a small video face', (
    tester,
    env,
  ) async {
    final person = await seedPerson(env.db, name: 'Sara');
    final video = await seedMedia(env.db, asset: 'review-video', kind: 'video');
    final face = await seedFace(
      env.db,
      mediaId: video,
      quality: .43,
      frameNumber: 8,
    );
    await (env.db.update(env.db.faces)..where((f) => f.id.equals(face))).write(
      const FacesCompanion(facePx: Value(48), timestampMs: Value(800)),
    );
    await env.db
        .into(env.db.reviewMatches)
        .insert(
          ReviewMatchesCompanion.insert(
            faceId: Value(face),
            personId: person,
            score: .4,
            margin: .1,
            decision: 'suggest',
          ),
        );
    const channel = MethodChannel('antigravity/video_scan');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final frameRequests = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'frames') return null;
      frameRequests.add(call.arguments);
      return [_photo];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await env.pump(
      tester,
      extra: [initialLocationProvider.overrideWithValue('/people/$person')],
    );
    await tester.tap(find.byKey(const Key('album-review-banner')));
    await _viewerSettle(tester);
    expect(frameRequests, [
      {
        'assetId': 'review-video',
        'timesMs': [800],
        'maxSide': 512,
      },
    ]);
    expect(find.byKey(Key('highlight-f-$face')), findsOneWidget);
    expect(find.byTooltip('Show full photo'), findsOneWidget);
  }, session: testSession);

  appTest('full original photos can be swiped without changing selection', (
    tester,
    env,
  ) async {
    final person = await seedPerson(env.db, name: 'Sara');
    final media = await seedMedia(env.db, asset: 'swipe-source');
    env.library.bytes['swipe-source'] = _photo;
    final ids = [
      await seedFace(env.db, mediaId: media, seed: 1),
      await seedFace(env.db, mediaId: media, seed: 2),
    ];
    for (final id in ids) {
      await env.db
          .into(env.db.reviewMatches)
          .insert(
            ReviewMatchesCompanion.insert(
              faceId: Value(id),
              personId: person,
              score: .8,
              margin: .1,
              decision: 'suggest',
            ),
          );
    }
    await _open(tester, env);
    await tester.tap(find.byKey(Key('match-face-${ids.first}')));
    await _viewerSettle(tester);
    await tester.drag(
      find.byKey(const Key('review-photo-pages')),
      const Offset(-350, 0),
    );
    await _viewerSettle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('review-photo-previous')));
    await _viewerSettle(tester);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Add 2 faces'), findsOneWidget);
  }, session: testSession);
  appTest(
    'a photo opens full size with exactly the suggested face highlighted; selection is separate',
    (tester, env) async {
      final person = await seedPerson(env.db, name: 'Sara');
      final media = await seedMedia(env.db, asset: 'source');
      env.library.bytes['source'] = _photo;
      final face = await seedFace(
        env.db,
        mediaId: media,
        x: .6,
        y: .2,
        w: .2,
        h: .3,
      );
      await seedFace(env.db, mediaId: media, x: .1, y: .1);
      await env.db
          .into(env.db.reviewMatches)
          .insert(
            ReviewMatchesCompanion.insert(
              faceId: Value(face),
              personId: person,
              score: .7,
              margin: .1,
              decision: 'suggest',
            ),
          );
      await _open(tester, env);
      await tester.tap(find.byKey(Key('match-face-$face')));
      await _viewerSettle(tester);
      expect(find.byKey(const Key('review-photo-pages')), findsOneWidget);
      expect(
        find.text('Review the face inside the yellow box'),
        findsOneWidget,
      );
      final overlay =
          tester
                  .widget<CustomPaint>(
                    find.byKey(const Key('review-target-highlight')),
                  )
                  .painter!
              as ReviewHighlightPainter;
      expect(overlay.box, const Rect.fromLTWH(.6, .2, .2, .3));
      expect(find.byType(InteractiveViewer), findsWidgets);
      await tester.tap(find.byKey(const Key('review-viewer-include')));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(Key('match-accept-$person')))
            .onPressed,
        isNotNull,
      );
      expect(
        (await env.db.select(env.db.faces).get()).where(
          (f) => f.personId != null,
        ),
        isEmpty,
      );
      await tester.tap(find.byKey(Key('match-accept-$person')));
      await tester.pumpAndSettle();
      expect(
        (await env.db.select(env.db.faceRejections).get()).single.faceId,
        face,
      );
      expect(find.byKey(Key('match-card-$person')), findsNothing);
    },
    session: testSession,
  );

  appTest(
    'every group photo can be reviewed beyond the old 14-photo limit and excluded before creating',
    (tester, env) async {
      final faces = <int>[];
      for (var i = 0; i < 22; i++) {
        faces.add(await seedFace(env.db, seed: i + 1));
      }
      final group = await env.db
          .into(env.db.reviewGroups)
          .insert(
            ReviewGroupsCompanion.insert(
              faceIds: jsonEncode(faces),
              cohesion: .8,
              quality: .8,
            ),
          );
      await _open(tester, env);
      await tester.tap(find.byKey(const Key('review-tab-groups')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key('group-view-all-$group')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('group-view-all-$group')));
      await tester.pumpAndSettle();
      expect(find.text('1 / 22'), findsOneWidget);
      expect(
        find.text('The original is unavailable. This is the saved crop only.'),
        findsWidgets,
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('review-photo-thumb-20')),
        260,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byKey(const Key('review-photo-thumb-20')));
      await tester.pumpAndSettle();
      expect(find.text('21 / 22'), findsOneWidget);
      await tester.tap(find.byKey(const Key('review-viewer-include')));
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        find.text('21 selected · 1 marked as someone else'),
        findsOneWidget,
      );
      await tester.ensureVisible(find.byKey(Key('group-create-$group')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('group-create-$group')));
      await tester.pumpAndSettle();
      final saved = await env.db.select(env.db.faces).get();
      expect(saved.where((f) => f.personId != null), hasLength(21));
      expect(saved.firstWhere((f) => f.id == faces[20]).personId, isNull);
      expect(
        (await env.db.select(env.db.faceRejections).get()).single.faceId,
        faces[20],
      );
    },
    session: testSession,
  );

  appTest(
    'body review highlights the body and records a rejection from the full photo',
    (tester, env) async {
      final person = await seedPerson(env.db, name: 'Sara');
      final media = await seedMedia(env.db, asset: 'body-photo');
      env.library.bytes['body-photo'] = _photo;
      await seedFace(env.db, mediaId: media);
      final body = await seedBody(env.db, mediaId: media);
      await env.db
          .into(env.db.reviewBodyLinks)
          .insert(
            ReviewBodyLinksCompanion.insert(
              bodyId: Value(body),
              personId: person,
              method: 'weak_face',
              confidence: .7,
            ),
          );
      await _open(tester, env);
      await tester.ensureVisible(find.byKey(const Key('review-tab-outfits')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('review-tab-outfits')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key('outfit-view-$body')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('outfit-view-$body')));
      await _viewerSettle(tester);
      expect(
        find.text('Review the body inside the yellow box'),
        findsOneWidget,
      );
      final overlay =
          tester
                  .widget<CustomPaint>(
                    find.byKey(const Key('review-target-highlight')),
                  )
                  .painter!
              as ReviewHighlightPainter;
      expect(overlay.box, const Rect.fromLTWH(.2, .1, .4, .8));
      await tester.tap(find.byKey(const Key('review-viewer-no')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('review-photo-pages')), findsNothing);
      expect(
        (await env.db.select(env.db.bodyRejections).get()).single.bodyId,
        body,
      );
    },
    session: testSession,
  );
}
