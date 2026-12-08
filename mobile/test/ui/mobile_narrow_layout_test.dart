import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/domain/grouping/magic_organize.dart';
import 'package:antigravity_mobile/ui/activity/activity_state_provider.dart';
import 'package:antigravity_mobile/ui/chrome/control_center_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/harness.dart';
import '../support/seed.dart';

void _narrowScreen(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 568);
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void main() {
  appTest('People grid and selection fit 320×568 at 1.3×', (tester, env) async {
    _narrowScreen(tester);
    final person = await seedPerson(env.db, name: 'Mariam Abdelrahman');
    await seedFace(env.db, personId: person, seed: 1);
    await env.pump(
      tester,
      extra: [initialLocationProvider.overrideWithValue('/people')],
    );

    final portrait = find.byKey(Key('person-$person'));
    expect(portrait.hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('people-select')));
    await tester.pumpAndSettle();
    await tester.tap(portrait);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, session: testSession);

  appTest('Person Detail header and both tabs fit 320×568 at 1.3×', (
    tester,
    env,
  ) async {
    _narrowScreen(tester);
    final person = await seedPerson(env.db, name: 'Mariam Abdelrahman Khalil');
    final media = await seedMedia(env.db);
    await seedFace(env.db, mediaId: media, personId: person);
    await env.pump(
      tester,
      extra: [initialLocationProvider.overrideWithValue('/people/$person')],
    );

    expect(find.byKey(const Key('person-title')).hitTestable(), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);
    final faces = find.byKey(const Key('tab-faces'));
    await tester.ensureVisible(faces);
    await tester.tap(faces);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('face-grid')), findsOneWidget);
    await tester.tap(find.text('Identity & models'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tab-suggestions')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, session: testSession);

  appTest('Studio tools, inline collections and chooser fit 320×568 at 1.3×', (
    tester,
    env,
  ) async {
    _narrowScreen(tester);
    await env.pump(
      tester,
      extra: [initialLocationProvider.overrideWithValue('/studio')],
    );
    expect(
      find.byKey(const Key('studio-reface')).hitTestable(),
      findsOneWidget,
    );
    final training = find.byKey(const Key('studio-lora'));
    await tester.ensureVisible(training);
    await tester.tap(training);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('train-model-face')).hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    Navigator.of(
      tester.element(find.byKey(const Key('train-model-face'))),
    ).pop();
    await tester.pumpAndSettle();
    final models = find.byKey(const Key('studio-library-models'));
    await revealForTap(tester, models);
    await tester.tap(models);
    await tester.pumpAndSettle();
    expect(find.text('No trained models yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, session: testSession);

  appTest('Search collections and person results fit 320×568 at 1.3×', (
    tester,
    env,
  ) async {
    _narrowScreen(tester);
    final person = await seedPerson(env.db, name: 'Mariam Abdelrahman');
    final media = await seedMedia(env.db);
    await seedBody(env.db, mediaId: media, personId: person);
    await env.pump(
      tester,
      extra: [initialLocationProvider.overrideWithValue('/explore')],
    );

    expect(find.text('Poses & movement'), findsOneWidget);
    final search = find.byKey(const Key('search-bar'));
    await tester.enterText(search, 'Mariam');
    await tester.pumpAndSettle();
    expect(find.text('Mariam Abdelrahman').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Mariam Abdelrahman'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('person-title')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, session: testSession);

  appTest('Control Center active work and history fit 320×568 at 1.3×', (
    tester,
    env,
  ) async {
    _narrowScreen(tester);
    const work = [
      ActivityScanning(done: 9, total: 15),
      ActivityOrganizing(
        MagicOrganizeProgress(
          stage: MagicOrganizeStage.organizingLibrary,
          step: 3,
        ),
      ),
      ActivityUpgrade(kind: ActivityUpgradeKind.bodies, processed: 4, total: 5),
      ActivityJob(id: 'queued-editor', type: 'edit_image', progress: 0.5),
    ];
    await env.pump(
      tester,
      extra: [
        initialLocationProvider.overrideWithValue('/studio'),
        activeTasksProvider.overrideWithValue(work),
      ],
    );
    await tester.tap(find.byKey(const Key('tab-root-control-center')));
    await tester.pumpAndSettle();
    expect(find.byType(ControlCenterSheet), findsOneWidget);
    expect(
      find.byKey(const Key('control-center-settings')).hitTestable(),
      findsOneWidget,
    );
    final history = find.byKey(const Key('control-center-activity'));
    await tester.scrollUntilVisible(
      history,
      160,
      scrollable: find.descendant(
        of: find.byType(ControlCenterSheet),
        matching: find.byType(Scrollable),
      ),
    );
    expect(history.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, session: testSession);
}
