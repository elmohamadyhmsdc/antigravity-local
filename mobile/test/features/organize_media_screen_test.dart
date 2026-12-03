import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/platform/media_organizer.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/domain/organization/person_media_organizer.dart';
import 'package:antigravity_mobile/features/people/organize_media_screen.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_media_organizer.dart';
import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

class _HighScaleFakeOrganizer extends PersonMediaOrganizer {
  _HighScaleFakeOrganizer({
    required super.db,
    required super.bridge,
    required this.itemsCount,
  }) : super(sharedFolderPolicy: SharedFolderPolicy.smartShared);

  final int itemsCount;

  @override
  Future<Set<int>> namedPersonIds() async => {1, 2};

  @override
  Future<List<PersonOrganizeItem>> pending() async => const [];

  @override
  Future<List<PersonOrganizeItem>> plan(
    Set<int> personIds, {
    Map<int, int?> choices = const {},
    Set<int>? mediaIds,
    SharedFolderPolicy? policyOverride,
    bool? keepOriginalFilenamesOverride,
    Map<int, Map<int, double>> faceAreasByMedia = const {},
  }) async {
    return List<PersonOrganizeItem>.generate(itemsCount, (i) {
      final id = i + 1;
      final isShared = i.isEven;
      final path = isShared
          ? 'DCIM/Your Gallery/Shared/Ahmed & Sara/'
          : 'DCIM/Your Gallery/Ahmed/';
      final source = OriginalMediaInfo(
        assetId: 'asset_$id',
        name: 'IMG_$id.jpg',
        path: 'DCIM/Camera/',
        modifiedAt: 1000,
        size: 100,
        mimeType: 'image/jpeg',
      );
      return PersonOrganizeItem(
        media: MediaRow(
          id: id,
          assetId: 'asset_$id',
          kind: 'photo',
          sizeBytes: 100,
          modifiedAt: 1000,
          scanStatus: 'done',
          scanVersion: 5,
          lastScannedFrame: 0,
          scanAttempts: 0,
          illustrated: false,
          isSensitive: false,
          sensitiveVersion: 0,
          bodyEmbeddingVersion: 0,
          garmentVersion: 0,
        ),
        owners: const [],
        source: source,
        ownerId: isShared ? null : 1,
        sequence: id,
        request: OriginalMediaMove(
          asset: OrganizeAsset('asset_$id', 'photo'),
          source: source,
          targetName: 'photo_$id.jpg',
          targetPath: path,
        ),
        status: i % 10 == 0 ? 'already' : 'ready',
      );
    });
  }
}

void main() {
  group('OrganizePersonMediaScreen Phase 3', () {
    appTest(
      'Summary Dashboard shows counts, switches policies inline, and filters by destination folder and status',
      (tester, env) async {
        final ahmed = await seedPerson(env.db, name: 'Ahmed');
        final sara = await seedPerson(env.db, name: 'Sara');
        final bridge = FakeMediaOrganizer();

        // 3 shared photos (Ahmed & Sara) -> smartShared puts them in Shared/Ahmed & Sara/
        final sharedIds = <int>[];
        for (var i = 1; i <= 3; i++) {
          final mid = await seedMedia(env.db, asset: 'shared_$i');
          sharedIds.add(mid);
          await seedFace(env.db, mediaId: mid, personId: ahmed);
          await seedFace(env.db, mediaId: mid, personId: sara);
          bridge.seed('shared_$i');
        }

        // 1 solo photo already in Ahmed's folder
        final alreadyId = await seedMedia(env.db, asset: 'already_1');
        await seedFace(env.db, mediaId: alreadyId, personId: ahmed);
        bridge.seed(
          'already_1',
          name: 'Ahmed_image_0001.jpg',
          path: 'DCIM/Your Gallery/Ahmed/',
        );

        await env.pump(
          tester,
          extra: [
            mediaOrganizerBridgeProvider.overrideWithValue(bridge),
            initialLocationProvider.overrideWithValue('/people/$ahmed/files'),
          ],
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('organize-summary-dashboard')), findsOneWidget);
        expect(find.text('3 ready'), findsOneWidget);
        expect(find.text('1 already'), findsOneWidget);

        // Expand folder destinations breakdown
        await tester.tap(
          find.byKey(const Key('organize-folder-breakdown-toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('DCIM/Your Gallery/Shared/Ahmed & Sara/'),
          findsWidgets,
        );
        expect(find.text('DCIM/Your Gallery/Ahmed/'), findsWidgets);

        // Tap Ahmed's folder to filter down to the 1 'already' photo
        final ahmedFolderEntry = find.byKey(
          const Key('organize-folder-entry-1'),
        );
        await tester.ensureVisible(ahmedFolderEntry);
        await tester.pumpAndSettle();
        await tester.tap(ahmedFolderEntry);
        await tester.pumpAndSettle();
        expect(find.byKey(Key('organize-media-$alreadyId')), findsOneWidget);
        expect(
          find.byKey(Key('organize-media-${sharedIds.first}')),
          findsNothing,
        );

        // Clear folder filter
        final clearFolder = find.byKey(
          const Key('organize-clear-folder-filter'),
        );
        await tester.ensureVisible(clearFolder);
        await tester.pumpAndSettle();
        await tester.tap(clearFolder);
        await tester.pumpAndSettle();

        // Switch inline policy to Single Shared -> re-plans to DCIM/Your Gallery/Shared/
        final singlePolicy = find.byKey(
          const Key('organize-policy-singleShared'),
        );
        await tester.ensureVisible(singlePolicy);
        await tester.pumpAndSettle();
        await tester.tap(singlePolicy);
        await tester.pumpAndSettle();
        expect(find.text('DCIM/Your Gallery/Shared/'), findsWidgets);
        expect(
          (await env.settingsSnapshot()).sharedFolderPolicy,
          SharedFolderPolicy.singleShared,
        );

        // Switch inline policy to Ask -> shared photos become choose_owner
        final askPolicy = find.byKey(const Key('organize-policy-askManually'));
        await tester.ensureVisible(askPolicy);
        await tester.pumpAndSettle();
        await tester.tap(askPolicy);
        await tester.pumpAndSettle();
        expect(find.text('3 choose'), findsOneWidget);
        expect(find.text('0 ready'), findsOneWidget);

        // Filter to Already
        final alreadyFilter = find.byKey(const Key('organize-filter-already'));
        await tester.ensureVisible(alreadyFilter);
        await tester.pumpAndSettle();
        await tester.tap(alreadyFilter);
        await tester.pumpAndSettle();
        expect(find.byKey(Key('organize-media-$alreadyId')), findsOneWidget);
        expect(
          find.byKey(Key('organize-media-${sharedIds.first}')),
          findsNothing,
        );
      },
      session: testSession,
    );

    testWidgets(
      'renders 20,000 items lazily with SliverList.builder without overflowing on 320dp',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 1.8;
        addTearDown(() {
          tester.platformDispatcher.clearTextScaleFactorTestValue();
          tester.view.reset();
        });

        final fakeOrganizer = _HighScaleFakeOrganizer(
          db: AppDatabase(NativeDatabase.memory()),
          bridge: FakeMediaOrganizer(),
          itemsCount: 20000,
        );
        addTearDown(fakeOrganizer.db.close);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(fakeOrganizer.db),
              personMediaOrganizerProvider.overrideWithValue(fakeOrganizer),
              mediaLibraryProvider.overrideWithValue(FakeMediaLibrary()),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: OrganizePersonMediaScreen(personIds: {1}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('18000 ready'), findsOneWidget);
        expect(find.text('2000 already'), findsOneWidget);
        expect(find.text('2 destination folders'), findsOneWidget);

        // Scroll lazily down the 20,000-item CustomScrollView without building all rows.
        await tester.drag(
          find.byType(CustomScrollView),
          const Offset(0, -1200),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('organize-media-20000')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
