import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/api/studio_api.dart';
import 'data/db/app_database.dart';
import 'data/platform/foreground_keep_alive.dart';
import 'data/platform/studio_notifications.dart';
import 'dart:ui';
import 'l10n/app_localizations.dart';
import 'data/repositories/studio_repository.dart';
import 'data/repositories/lora_repository.dart';
import 'data/repositories/dfm_repository.dart';
import 'data/repositories/identity_repository.dart';
import 'domain/jobs/auto_train_coordinator.dart';
import 'domain/jobs/job_tracker.dart';
import 'domain/scan/scan_state.dart';
import 'library_providers.dart';
import 'providers.dart';

final studioApiProvider = Provider<StudioApi?>((ref) {
  final api = ref.watch(mobileApiProvider);
  return api is StudioApi ? api as StudioApi : null;
});
final studioRepositoryProvider = Provider<StudioRepository>(
  (ref) => StudioRepository(
    ref.watch(databaseProvider),
    ref.watch(fileStoreProvider),
  ),
);
final identityRepositoryProvider = Provider<IdentityRepository>(
  (ref) => IdentityRepository(ref.watch(databaseProvider)),
);
final identitySetsProvider = StreamProvider<List<IdentitySetRow>>(
  (ref) => ref.watch(identityRepositoryProvider).watch(),
);
final studioKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => const ForegroundServiceKeepAlive(
    channelName: 'Studio jobs',
    channelDescription: 'Uploads and private results',
  ),
);
final autoTrainCoordinatorProvider = Provider<AutoTrainCoordinator>(
  (ref) => AutoTrainCoordinator(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    studio: ref.watch(studioRepositoryProvider),
    lora: ref.watch(loraRepositoryProvider),
  ),
);
final jobTrackerProvider = Provider<JobTracker>((ref) {
  late final JobTracker tracker;
  tracker = JobTracker(
    repository: ref.watch(studioRepositoryProvider),
    api: () => ref.read(studioApiProvider),
    keepAlive: ref.watch(studioKeepAliveProvider),
    onCompleted: (id) async {
      try {
        final chained = await ref
            .read(autoTrainCoordinatorProvider)
            .handleCompletedJob(id);
        if (chained != null) {
          tracker.start();
          return;
        }
      } on Object {
        // The prepared faceset/dataset is already saved locally; do not block ACK.
      }
      final l10n = lookupAppLocalizations(const Locale('en'));
      await StudioNotifications.completed(
        id,
        title: l10n.privateResults,
        body: l10n.studioResultReady,
      );
    },
  );
  ref.onDispose(tracker.dispose);
  return tracker;
});
final jobsProvider = StreamProvider<List<JobRow>>(
  (ref) => ref.watch(studioRepositoryProvider).watchJobs(),
);
final jobProvider = StreamProvider.autoDispose.family<JobRow?, String>(
  (ref, id) => ref.watch(studioRepositoryProvider).watchJob(id),
);
final jobEventsProvider = StreamProvider.autoDispose
    .family<List<JobEventRow>, String>(
      (ref, id) => ref.watch(studioRepositoryProvider).watchEvents(id),
    );
final resultsProvider = StreamProvider<List<ResultRow>>(
  (ref) => ref.watch(studioRepositoryProvider).watchResults(),
);
final resultProvider = StreamProvider.autoDispose.family<ResultRow?, String>(
  (ref, id) => ref.watch(studioRepositoryProvider).watchResult(id),
);
final loraRepositoryProvider = Provider<LoraRepository>(
  (ref) =>
      LoraRepository(ref.watch(databaseProvider), ref.watch(fileStoreProvider)),
);
final datasetsProvider = StreamProvider<List<DatasetRow>>(
  (ref) => ref.watch(loraRepositoryProvider).watchDatasets(),
);
final lorasProvider = StreamProvider<List<LoraRow>>(
  (ref) => ref.watch(loraRepositoryProvider).watchLoras(),
);
final datasetItemsProvider = StreamProvider.autoDispose
    .family<List<DatasetItemRow>, String>(
      (ref, id) => ref.watch(loraRepositoryProvider).watchItems(id),
    );
final dfmRepositoryProvider = Provider<DfmRepository>(
  (ref) =>
      DfmRepository(ref.watch(databaseProvider), ref.watch(fileStoreProvider)),
);
final dfmModelsProvider = StreamProvider<List<DfmModelRecord>>(
  (ref) => ref.watch(dfmRepositoryProvider).watchModels(),
);
final dfmFacesetsForPersonProvider = StreamProvider.autoDispose
    .family<List<DfmFacesetRecord>, int>(
      (ref, personId) =>
          ref.watch(dfmRepositoryProvider).watchFacesetsForPerson(personId),
    );
