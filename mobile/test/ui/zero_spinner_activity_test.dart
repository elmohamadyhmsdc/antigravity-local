import 'dart:async';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/domain/grouping/grouping_runner.dart';
import 'package:antigravity_mobile/domain/grouping/magic_organize.dart';
import 'package:antigravity_mobile/domain/scan/glint_backfill.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/domain/sensitive/embedding_backfill.dart';
import 'package:antigravity_mobile/features/review/magic_organize_flow.dart';
import 'package:antigravity_mobile/l10n/app_localizations.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/studio_providers.dart';
import 'package:antigravity_mobile/ui/activity/activity_presentation.dart';
import 'package:antigravity_mobile/ui/activity/activity_state_provider.dart';
import 'package:antigravity_mobile/ui/feedback/tonal_skeleton.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

const _organizing = MagicOrganizeProgress(
  stage: MagicOrganizeStage.organizingLibrary,
  step: 3,
);

class _HeldOrganize implements MagicOrganizeService {
  final result = Completer<MagicOrganizeResult>();

  @override
  Future<MagicOrganizeResult> run({
    void Function(MagicOrganizeProgress)? onProgress,
    GroupingCancelToken? cancel,
  }) {
    onProgress?.call(_organizing);
    return result.future;
  }
}

void main() {
  test(
    'activity combines organize, upgrades, scan and readable jobs',
    () async {
      final faces = StreamController<GlintBackfillProgress>(sync: true);
      final bodies = StreamController<BodyBackfillProgress>(sync: true);
      final jobs = StreamController<List<JobRow>>(sync: true);
      final scan = StreamController<ScanProgress>(sync: true);
      final container = ProviderContainer(
        overrides: [
          glintBackfillProgressProvider.overrideWith((_) => faces.stream),
          bodyBackfillProgressProvider.overrideWith((_) => bodies.stream),
          jobsProvider.overrideWith((_) => jobs.stream),
          scanProgressProvider.overrideWith((_) => scan.stream),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await Future.wait([
          faces.close(),
          bodies.close(),
          jobs.close(),
          scan.close(),
        ]);
      });
      final subscription = container.listen(activityStateProvider, (_, _) {});
      final organize = container.read(magicOrganizeProgressProvider.notifier);

      expect(subscription.read(), isA<ActivityIdle>());
      organize.update(_organizing);
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      expect(subscription.read(), isA<ActivityOrganizing>());

      organize.update(null);
      faces.add(
        const GlintBackfillProgress(running: true, processed: 3, total: 4),
      );
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      expect(
        subscription.read(),
        isA<ActivityUpgrade>()
            .having((task) => task.kind, 'kind', ActivityUpgradeKind.faces)
            .having((task) => task.progress, 'progress', 0.75),
      );

      faces.add(const GlintBackfillProgress());
      bodies.add(
        const BodyBackfillProgress(running: true, processed: 1, total: 4),
      );
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      expect(
        subscription.read(),
        isA<ActivityUpgrade>().having(
          (task) => task.kind,
          'kind',
          ActivityUpgradeKind.bodies,
        ),
      );

      bodies.add(const BodyBackfillProgress());
      jobs.add(const [
        JobRow(
          id: 'job',
          serverId: 'pc',
          type: 'edit_image',
          requestJson: '{}',
          inputFiles: '[]',
          detailsJson: '{}',
          targetPath: '',
          targetSha: '',
          targetSize: 0,
          status: 'running',
          progress: 0.5,
          acknowledged: false,
          createdAt: 0,
          updatedAt: 0,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      final job = subscription.read();
      expect(job, isA<ActivityJob>());
      expect(
        activityLabel(lookupAppLocalizations(const Locale('en')), job),
        'AI Photo Edit 50%',
      );

      organize.update(_organizing);
      scan.add(const ScanProgress(phase: ScanPhase.running));
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      faces.add(const GlintBackfillProgress(running: true));
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      bodies.add(const BodyBackfillProgress(running: true));
      await Future<void>.delayed(Duration.zero);
      await container.pump();
      expect(
        subscription.read(),
        isA<ActivityMultiple>().having(
          (task) => task.extraCount,
          'additional tasks',
          4,
        ),
      );
    },
  );

  testWidgets('Magic Organize stays interactive and offers Undo', (
    tester,
  ) async {
    final env = TestEnv();
    final service = _HeldOrganize();
    var otherActionTapped = false;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...env.overrides,
          magicOrganizeServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, child) {
                return Column(
                  children: [
                    TextButton(
                      onPressed: () => runMagicOrganize(context, ref),
                      child: const Text('Organize'),
                    ),
                    TextButton(
                      onPressed: () => otherActionTapped = true,
                      child: const Text('Browse'),
                    ),
                    const MagicOrganizeStatus(),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Organize'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(
      find.text('Grouping faces, linking bodies, and auditing…'),
      findsOneWidget,
    );
    expect(find.text('Step 3 of 4'), findsOneWidget);
    await tester.tap(find.text('Browse'));
    expect(otherActionTapped, isTrue);

    service.result.complete(
      const MagicOrganizeResult(backgroundHidden: 1, hiddenFaceIds: [42]),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('magic-organize-status')), findsNothing);
    final summary = find.byKey(const Key('magic-organize-summary'));
    expect(summary, findsOneWidget);
    expect(tester.widget<SnackBar>(summary).action?.label, 'Undo');
    await env.dispose(tester);
  });

  testWidgets('all tonal skeleton layouts settle without animation', (
    tester,
  ) async {
    for (final skeleton in const <TonalSkeleton>[
      TonalSkeleton.grid(),
      TonalSkeleton.avatarGrid(),
      TonalSkeleton.list(),
      TonalSkeleton.heroHeader(),
    ]) {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: skeleton)));
      await tester.pumpAndSettle();
      expect(find.byType(TonalSkeleton), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
