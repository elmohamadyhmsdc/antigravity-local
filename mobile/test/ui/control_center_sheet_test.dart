import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/domain/grouping/magic_organize.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:antigravity_mobile/ui/activity/activity_state_provider.dart';
import 'package:antigravity_mobile/ui/chrome/control_center_sheet.dart';
import 'package:antigravity_mobile/ui/chrome/status_badge_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../support/fakes.dart';

void main() {
  final caps = FakeMobileApi().capabilities_;
  for (final (status, label, color) in [
    (ServerReady(caps), 'Ready', const Color(0xFF34D399)),
    (ServerBusy(caps), 'Busy', const Color(0xFFFBBF24)),
    (
      ServerOffline(ApiException.network('Offline')),
      'Offline',
      const Color(0xFF6B7280),
    ),
  ]) {
    testWidgets('Control Center shows the $label PC state and activity', (
      tester,
    ) async {
      final env = TestEnv(session: testSession);
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: StatusBadgeButton()),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, _) =>
                const Scaffold(body: Text('Settings destination')),
          ),
          GoRoute(
            path: '/activity',
            builder: (_, _) =>
                const Scaffold(body: Text('Activity destination')),
          ),
        ],
      );
      addTearDown(router.dispose);
      const task = ActivityOrganizing(
        MagicOrganizeProgress(
          stage: MagicOrganizeStage.organizingLibrary,
          step: 3,
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...env.overrides,
            serverStatusProvider.overrideWith((_) => Stream.value(status)),
            activeTasksProvider.overrideWithValue([task]),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final badge = find.byKey(const Key('tab-root-control-center'));
      expect(find.byTooltip('Control Center · $label'), findsOneWidget);
      final dot = find.descendant(
        of: badge,
        matching: find.byIcon(Icons.circle),
      );
      expect(tester.widget<Icon>(dot).color, color);

      await tester.tap(badge);
      await tester.pumpAndSettle();
      expect(find.byType(ControlCenterSheet), findsOneWidget);
      expect(find.text(label), findsOneWidget);
      expect(
        find.text('Grouping faces, linking bodies, and auditing…'),
        findsOneWidget,
      );

      final settings = find.byKey(const Key('control-center-settings'));
      await tester.ensureVisible(settings);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('Settings destination'), findsOneWidget);
      router.pop();
      await tester.pumpAndSettle();

      await tester.tap(badge);
      await tester.pumpAndSettle();
      final activity = find.byKey(const Key('control-center-activity'));
      await tester.ensureVisible(activity);
      await tester.tap(activity);
      await tester.pumpAndSettle();
      expect(find.text('Activity destination'), findsOneWidget);
      await env.dispose(tester);
    });
  }

  testWidgets('Control Center renders Analyzing positions upgrade activity', (
    tester,
  ) async {
    final env = TestEnv(session: testSession);
    final caps = FakeMobileApi().capabilities_;
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: StatusBadgeButton()),
        ),
      ],
    );
    addTearDown(router.dispose);
    const task = ActivityUpgrade(
      kind: ActivityUpgradeKind.positions,
      processed: 3,
      total: 10,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          serverStatusProvider.overrideWith((_) => Stream.value(ServerReady(caps))),
          activeTasksProvider.overrideWithValue([task]),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tab-root-control-center')));
    await tester.pumpAndSettle();
    expect(find.text('Analyzing positions · 30%'), findsOneWidget);
    await env.dispose(tester);
  });
}
