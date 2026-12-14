import 'package:antigravity_mobile/data/media/media_library.dart';
import 'package:antigravity_mobile/data/platform/media_delete_channel.dart';
import 'package:antigravity_mobile/features/library/media_cleanup_screen.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

class _FakeCleanupBridge implements MediaDeleteBridge {
  _FakeCleanupBridge(this.sizes);

  final Map<String, int> sizes;
  final trashCalls = <List<String>>[];
  final permanentCalls = <List<String>>[];

  @override
  Future<MediaDeleteResult> trashMedia(List<MediaDeleteTarget> targets) async {
    final ids = [for (final t in targets) t.assetId];
    trashCalls.add(ids);
    return MediaDeleteResult(deletedAssetIds: ids);
  }

  @override
  Future<MediaDeleteResult> deleteMediaPermanently(
    List<MediaDeleteTarget> targets,
  ) async {
    final ids = [for (final t in targets) t.assetId];
    permanentCalls.add(ids);
    return MediaDeleteResult(deletedAssetIds: ids);
  }

  @override
  Future<Map<String, int>> queryMediaSizes(
    List<MediaDeleteTarget> targets,
  ) async => {
    for (final t in targets)
      if (sizes.containsKey(t.assetId)) t.assetId: sizes[t.assetId]!,
  };
}

void main() {
  Future<void> pumpCleanup(
    WidgetTester tester,
    TestEnv env,
    _FakeCleanupBridge bridge,
  ) async {
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => env.dispose(tester));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          mediaDeleteBridgeProvider.overrideWithValue(bridge),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaCleanupScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  TestEnv seedLibraryEnv() {
    final env = TestEnv();
    const a1 = AssetInfo(
      id: 'a1',
      width: 1000,
      height: 800,
      modifiedAt: 3000,
      takenAt: 3000,
      kind: 'photo',
    );
    const a2 = AssetInfo(
      id: 'a2',
      width: 1920,
      height: 1080,
      modifiedAt: 2000,
      takenAt: 2000,
      kind: 'video',
      durationMs: 12000,
    );
    const a3 = AssetInfo(
      id: 'a3',
      width: 1200,
      height: 900,
      modifiedAt: 1000,
      takenAt: 1000,
      kind: 'photo',
    );
    env.library.addAlbum(
      const AlbumInfo(id: 'all', name: 'All', count: 3, isAll: true),
      const [a1, a2, a3],
    );
    env.library.bytes['a1'] = tinyPng;
    env.library.bytes['a2'] = tinyPng;
    env.library.bytes['a3'] = tinyPng;
    return env;
  }

  testWidgets(
    'filters Photos vs Videos, sorts Largest first, computes freed MB, and removes trashed items',
    (tester) async {
      final env = seedLibraryEnv();
      final bridge = _FakeCleanupBridge({
        'a1': 2 * 1048576,
        'a2': 15 * 1048576,
        'a3': 5 * 1048576,
      });
      await pumpCleanup(tester, env, bridge);

      expect(find.byKey(const Key('cleanup-item-a1')), findsOneWidget);
      expect(find.byKey(const Key('cleanup-item-a2')), findsOneWidget);
      expect(find.byKey(const Key('cleanup-item-a3')), findsOneWidget);
      expect(find.text('15.0 MB'), findsOneWidget);
      expect(find.text('5.0 MB'), findsOneWidget);
      expect(find.text('2.0 MB'), findsOneWidget);

      // Filter Videos
      await tester.tap(find.byKey(const Key('cleanup-filter-videos')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cleanup-item-a2')), findsOneWidget);
      expect(find.byKey(const Key('cleanup-item-a1')), findsNothing);
      expect(find.byKey(const Key('cleanup-item-a3')), findsNothing);

      // Filter Photos
      await tester.tap(find.byKey(const Key('cleanup-filter-photos')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cleanup-item-a1')), findsOneWidget);
      expect(find.byKey(const Key('cleanup-item-a3')), findsOneWidget);
      expect(find.byKey(const Key('cleanup-item-a2')), findsNothing);

      // Back to All and sort Largest first
      await tester.tap(find.byKey(const Key('cleanup-filter-all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cleanup-sort-largest')));
      await tester.pumpAndSettle();

      final yA2 = tester.getTopLeft(find.byKey(const Key('cleanup-item-a2'))).dy;
      final xA2 = tester.getTopLeft(find.byKey(const Key('cleanup-item-a2'))).dx;
      final yA3 = tester.getTopLeft(find.byKey(const Key('cleanup-item-a3'))).dy;
      final xA3 = tester.getTopLeft(find.byKey(const Key('cleanup-item-a3'))).dx;
      final yA1 = tester.getTopLeft(find.byKey(const Key('cleanup-item-a1'))).dy;
      final xA1 = tester.getTopLeft(find.byKey(const Key('cleanup-item-a1'))).dx;
      expect(yA2, equals(yA3));
      expect(yA3, equals(yA1));
      expect(xA2, lessThan(xA3));
      expect(xA3, lessThan(xA1));

      // Select a2 (15 MB) and a3 (5 MB) -> Free 20.0 MB
      await tester.tap(find.byKey(const Key('cleanup-item-a2')));
      await tester.tap(find.byKey(const Key('cleanup-item-a3')));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Text>(find.byKey(const Key('cleanup-selection-summary')))
            .data,
        '2 selected · Free 20.0 MB',
      );

      // Move to Trash via confirmation dialog
      await tester.tap(find.byKey(const Key('cleanup-trash-button')));
      await tester.pumpAndSettle();
      expect(find.text('Delete 2 items?'), findsOneWidget);

      await tester.tap(find.byKey(const Key('delete-media-confirm')));
      await tester.pumpAndSettle();

      expect(bridge.trashCalls, [
        ['a2', 'a3'],
      ]);
      expect(find.text('Moved 2 items to Trash'), findsOneWidget);
      expect(find.byKey(const Key('cleanup-item-a2')), findsNothing);
      expect(find.byKey(const Key('cleanup-item-a3')), findsNothing);
      expect(find.byKey(const Key('cleanup-item-a1')), findsOneWidget);
    },
  );

  testWidgets('permanent option triggers deleteMediaPermanently', (
    tester,
  ) async {
    final env = seedLibraryEnv();
    final bridge = _FakeCleanupBridge({
      'a1': 2 * 1048576,
      'a2': 15 * 1048576,
      'a3': 5 * 1048576,
    });
    await pumpCleanup(tester, env, bridge);

    await tester.tap(find.byKey(const Key('cleanup-item-a1')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('cleanup-permanent-button')));
    await tester.pumpAndSettle();
    expect(find.text('Delete permanently'), findsOneWidget);

    await tester.tap(find.byKey(const Key('delete-media-confirm')));
    await tester.pumpAndSettle();

    expect(bridge.permanentCalls, [
      ['a1'],
    ]);
    expect(find.text('Deleted 1 item permanently'), findsOneWidget);
    expect(find.byKey(const Key('cleanup-item-a1')), findsNothing);
  });
}
