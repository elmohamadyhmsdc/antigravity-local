import 'data/api/action_api.dart';
import 'data/api/dtos/system.dart';
import 'dart:async';
import 'dart:io' show Directory, File, Platform;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'data/db/open_database.dart' show databaseFileName;
import 'data/files/crop_cache.dart';
import 'data/files/crop_cutter.dart';
import 'data/files/file_store.dart';
import 'data/index/embedding_index.dart';
import 'data/index/index_loader.dart';
import 'data/media/media_library.dart';
import 'data/media/thumbnail_service.dart';
import 'data/platform/foreground_keep_alive.dart';
import 'data/platform/backup_crypto.dart';
import 'data/platform/media_delete_channel.dart';
import 'data/platform/video_frames.dart';
import 'data/repositories/app_settings.dart';
import 'data/repositories/library_repository.dart';
import 'data/repositories/ai_media_repository.dart';
import 'data/repositories/media_queries.dart';
import 'data/repositories/media_action_source.dart';
import 'data/repositories/video_actions_repository.dart';
import 'data/repositories/people_repository.dart';
import 'data/repositories/video_scan_coverage.dart';
import 'data/db/app_database.dart' show MediaRow, SettingsCompanion;
import 'data/repositories/identity_groups.dart';
import 'data/platform/media_organizer.dart';
import 'domain/organization/person_media_organizer.dart';
import 'domain/organization/dynamic_auto_organizer.dart';
import 'domain/organization/background_folder_sync_queue.dart';
import 'data/repositories/character_repository.dart';
import 'data/repositories/kind_corrections.dart';
import 'data/repositories/review_questions.dart';
import 'data/repositories/review_repository.dart';
import 'domain/backup/backup_service.dart';
import 'data/api/dtos/external_backup.dart';
import 'data/api/external_backup_api.dart';
import 'data/api/mobile_api.dart' show HttpMobileApi;
import 'domain/backup/external_backup_engine.dart';
import 'domain/corrections/body_link_guard.dart';
import 'domain/corrections/correction_service.dart';
import 'domain/corrections/corrections_queries.dart';
import 'domain/corrections/targeted_detection_service.dart';

export 'domain/corrections/targeted_detection_service.dart';
import 'domain/grouping/grouping_runner.dart';
import 'domain/grouping/library_update_state.dart';
import 'domain/grouping/magic_organize.dart';
import 'domain/grouping/person_collector_service.dart';
import 'domain/grouping/verified_body_matcher.dart';
import 'domain/identity/identity_fingerprint_service.dart';
import 'domain/scan/active_scan_state.dart';
import 'domain/scan/clean_rescan_service.dart';
import 'domain/scan/drawn_face_sweep.dart';
import 'domain/scan/glint_backfill.dart';
import 'domain/scan/outline_backfill.dart';
import 'domain/scan/redetect.dart';
import 'domain/library_action.dart';
import 'domain/media/media_delete_service.dart';
import 'domain/scan/photo_result_store.dart';
import 'domain/scan/video_compactor.dart';
import 'domain/marks/body_marks.dart';
import 'domain/marks/patch_cutter.dart';
import 'domain/pose/body_categories.dart';
import 'domain/pose/group_pose_matcher.dart';
import 'domain/queue/pc_task_queue.dart';
import 'ui/activity/activity_state_provider.dart' show magicOrganizeProgressProvider;
import 'domain/pose/equipment_library.dart';
import 'domain/pose/exposed_matching.dart';
import 'domain/pose/pose_auto_clusterer.dart';
import 'domain/pose/pose_index.dart';
import 'domain/pose/pose_semantics_backfill.dart';
import 'domain/garments/garment_backfill.dart';
import 'domain/sensitive/embedding_backfill.dart';
import 'domain/sensitive/sensitive_backfill.dart';
import 'domain/storage/storage_sweeper.dart';
import 'domain/scan/scan_engine.dart';
import 'domain/scan/scan_state.dart';
import 'domain/scan/video_scan.dart';
import 'l10n/app_localizations.dart';
import 'providers.dart';

// Providers of the library features (P2): scan, people, review, backup. The data layer
// (`data/`, `domain/`) knows nothing about Riverpod; this file is the only glue.

AppLocalizations get _en => lookupAppLocalizations(const Locale('en'));

// ---- files, settings ----------------------------------------------------------------

/// Face / body crops. Overridden in main.dart (and in tests).
final fileStoreProvider = Provider<FileStore>(
  (ref) => throw UnimplementedError('fileStoreProvider must be overridden'),
);

/// Measures the phone's storage and removes files nothing refers to any more.
final storageSweeperProvider = FutureProvider<StorageSweeper>((ref) async {
  final support = await getApplicationSupportDirectory();
  return StorageSweeper(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    databaseFile: File(p.join(support.path, databaseFileName)),
    tempDirs: [await getTemporaryDirectory(), Directory.systemTemp],
  );
});

/// Face/body thumbnails as a size-capped cache, cut again from the originals when needed.
final cropCacheProvider = Provider<CropCache>((ref) {
  final cache = CropCache(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    loadOriginal: originalLoader(
      ref.watch(mediaLibraryProvider),
      Platform.isAndroid ? const AndroidVideoFrames() : null,
    ),
    cut: cutCrop,
  );
  // start-up trim; a failure only leaves more thumbnails on disk
  unawaited(cache.evict().then((_) {}, onError: (_) {}));
  return cache;
});

final appSettingsProvider = Provider<AppSettings>(
  (ref) => AppSettings(ref.watch(databaseProvider)),
);

final settingsProvider = StreamProvider<SettingsSnapshot>(
  (ref) => ref.watch(appSettingsProvider).watch(),
);
final backupCryptoProvider = Provider<BackupCrypto>(
  (ref) => const AndroidBackupCrypto(),
);

// ---- the phone's photo library ---------------------------------------------------------

final mediaLibraryProvider = Provider<MediaLibrary>(
  (ref) => PhotoManagerLibrary(),
);

final mediaLocationProvider = FutureProvider.autoDispose
    .family<MediaLocation?, String>((ref, assetId) async {
      final library = ref.watch(mediaLibraryProvider);
      if (library is! MediaLocationLibrary) return null;
      try {
        return await (library as MediaLocationLibrary).location(assetId);
      } on Object {
        return null; // The viewer remains usable after access was revoked.
      }
    });

final thumbnailServiceProvider = Provider<ThumbnailService>(
  (ref) => ThumbnailService(ref.watch(mediaLibraryProvider)),
);

/// The albums to choose from on the Sources screen.
final albumsProvider = FutureProvider.autoDispose<List<AlbumInfo>>((ref) async {
  final library = ref.watch(mediaLibraryProvider);
  if (!await library.requestAccess()) return const [];
  return library.albums();
});

// ---- identity index --------------------------------------------------------------------

final embeddingIndexProvider = Provider<EmbeddingIndex>((ref) {
  final db = ref.watch(databaseProvider);
  final index = LazyEmbeddingIndex(() async {
    final real = await IsolateEmbeddingIndex.spawn();
    await loadFacesIntoIndex(db, real);
    return real;
  });
  ref.onDispose(index.dispose);
  return index;
});

// ---- repositories ------------------------------------------------------------------------

final videoActionsRepositoryProvider = Provider<VideoActionsRepository>(
  (ref) => VideoActionsRepository(
    ref.watch(databaseProvider),
    remoteMatcher: () {
      final status = ref.read(serverStatusProvider).value;
      final caps = status is ServerReady
          ? status.capabilities
          : status is ServerBusy
          ? status.capabilities
          : null;
      final api = ref.read(mobileApiProvider);
      return caps?.supportsOperation('action_match', 'person') == true &&
              api is ActionMatchApi
          ? api as ActionMatchApi
          : null;
    },
  ),
);

final aiMediaRepositoryProvider = Provider<AiMediaRepository>(
  (ref) => AiMediaRepository(
    ref.watch(databaseProvider),
    ref.watch(embeddingIndexProvider),
  ),
);

final libraryRepositoryProvider = Provider<LibraryRepository>(
  (ref) => LibraryRepository(
    ref.watch(databaseProvider),
    aiMedia: ref.watch(aiMediaRepositoryProvider),
  ),
);

final mediaQueriesProvider = Provider<MediaQueries>(
  (ref) => MediaQueries(ref.watch(databaseProvider)),
);

final mediaActionSourceProvider = Provider<MediaActionSource>(
  (ref) => MediaActionSource(
    repository: ref.watch(libraryRepositoryProvider),
    queries: ref.watch(mediaQueriesProvider),
    library: ref.watch(mediaLibraryProvider),
  ),
);

/// "This is a person / a character" corrections (files, faces, bodies, whole people).
final kindCorrectionsProvider = Provider<KindCorrections>(
  (ref) => KindCorrections(
    ref.watch(databaseProvider),
    ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
  ),
);

final peopleRepositoryProvider = Provider<PeopleRepository>(
  (ref) => PeopleRepository(
    ref.watch(databaseProvider),
    ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
    autoOrganizer: ref.watch(dynamicAutoOrganizerProvider),
  ),
);

final videoScanCoverageProvider = Provider<VideoScanCoverage>(
  (ref) => VideoScanCoverage(ref.watch(databaseProvider)),
);

final videoCoverageModeProvider = StreamProvider.autoDispose
    .family<VideoScanMode?, MediaRow>(
      (ref, media) => ref.watch(videoScanCoverageProvider).watch(media),
    );

// Refresh the native gallery's badges once per completed file, rather than
// adding a database subscription per visible tile or per analyzed frame.
final quickVideoAssetsProvider = FutureProvider.autoDispose<Set<String>>((ref) {
  ref.watch(
    scanProgressProvider.select((p) => (p.value?.done, p.value?.phase)),
  );
  return ref.watch(videoScanCoverageProvider).quickAssets();
});

final characterRepositoryProvider = Provider<CharacterRepository>(
  (ref) => CharacterRepository(
    ref.watch(databaseProvider),
    ref.watch(fileStoreProvider),
  ),
);

/// The same repository as people, scoped to drawn characters (kind = 'character').
final characterPeopleRepositoryProvider = Provider<PeopleRepository>(
  (ref) => PeopleRepository(
    ref.watch(databaseProvider),
    ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
    kind: 'character',
    autoOrganizer: ref.watch(dynamicAutoOrganizerProvider),
  ),
);

/// People or characters, by kind ('person' | 'character').
final peopleRepositoryByKindProvider =
    Provider.family<PeopleRepository, String>(
      (ref, kind) => ref.watch(
        kind == 'character'
            ? characterPeopleRepositoryProvider
            : peopleRepositoryProvider,
      ),
    );

/// The review plan of one kind.
final reviewRepositoryByKindProvider =
    Provider.family<ReviewRepository, String>(
      (ref, kind) => ref.watch(
        kind == 'character'
            ? characterReviewRepositoryProvider
            : reviewRepositoryProvider,
      ),
    );

PeopleRepository peopleRepositoryFor(WidgetRef ref, String kind) =>
    ref.read(peopleRepositoryByKindProvider(kind));

ReviewRepository reviewRepositoryFor(WidgetRef ref, String kind) =>
    ref.read(reviewRepositoryByKindProvider(kind));

/// Pending review decisions / unsorted faces / questions of one kind.
final reviewCountsByKindProvider = StreamProvider.family<ReviewCounts, String>((
  ref,
  kind,
) {
  final settings = ref.watch(settingsProvider).value;
  return ref
      .watch(reviewRepositoryByKindProvider(kind))
      .watchCounts(
        focusMode: settings?.peopleFocusMode ?? false,
        focusMinFaces: settings?.focusMinFaces ?? 5,
      );
});

final reviewQuestionsByKindProvider =
    StreamProvider.family<List<ReviewQuestion>, String>((ref, kind) {
      final settings = ref.watch(settingsProvider).value;
      return ref
          .watch(reviewRepositoryByKindProvider(kind))
          .watchQuestions(
            focusMode: settings?.peopleFocusMode ?? false,
            focusMinFaces: settings?.focusMinFaces ?? 5,
          );
    });

final reviewUnsortedCountByKindProvider = StreamProvider.family<int, String>(
  (ref, kind) => ref
      .watch(peopleRepositoryByKindProvider(kind))
      .watchUnsortedCount(includeDismissed: false),
);

final charactersProvider = StreamProvider<List<PersonSummary>>(
  (ref) => ref.watch(characterPeopleRepositoryProvider).watchPeople(),
);

final characterUnsortedCountProvider = StreamProvider<int>(
  (ref) => ref.watch(characterPeopleRepositoryProvider).watchUnsortedCount(),
);

final reviewRepositoryProvider = Provider<ReviewRepository>(
  (ref) => ReviewRepository(
    ref.watch(databaseProvider),
    ref.watch(peopleRepositoryProvider),
  ),
);

final peopleProvider = StreamProvider<List<PersonSummary>>(
  (ref) => ref.watch(peopleRepositoryProvider).watchPeople(),
);

final allIdentitiesProvider = StreamProvider<List<PersonSummary>>(
  (ref) => ref.watch(peopleRepositoryProvider).watchIdentities(),
);

final unsortedCountProvider = StreamProvider<int>(
  (ref) => ref.watch(peopleRepositoryProvider).watchUnsortedCount(),
);

final reviewCountsProvider = StreamProvider<ReviewCounts>((ref) {
  final settings = ref.watch(settingsProvider).value;
  return ref
      .watch(reviewRepositoryProvider)
      .watchCounts(
        focusMode: settings?.peopleFocusMode ?? false,
        focusMinFaces: settings?.focusMinFaces ?? 5,
      );
});

/// The quick review's queue (snoozed questions left out), highest impact first.
final reviewQuestionsProvider = StreamProvider<List<ReviewQuestion>>((ref) {
  final settings = ref.watch(settingsProvider).value;
  return ref
      .watch(reviewRepositoryProvider)
      .watchQuestions(
        focusMode: settings?.peopleFocusMode ?? false,
        focusMinFaces: settings?.focusMinFaces ?? 5,
      );
});

final scanCountsProvider = StreamProvider<ScanCounts>(
  (ref) => ref.watch(libraryRepositoryProvider).watchScanCounts(),
);

// ---- grouping + scan ---------------------------------------------------------------------

final characterReviewRepositoryProvider = Provider<ReviewRepository>(
  (ref) => ReviewRepository(
    ref.watch(databaseProvider),
    ref.watch(characterPeopleRepositoryProvider),
  ),
);

Capabilities? _cachedServerCapabilities(Ref ref) {
  final status = ref.read(serverStatusProvider).asData?.value;
  if (status is ServerReady) return status.capabilities;
  if (status is ServerBusy) return status.capabilities;
  return null;
}

final characterGroupingRunnerProvider = Provider<GroupingRunner>(
  (ref) => GroupingRunner(
    db: ref.watch(databaseProvider),
    api: () => ref.read(mobileApiProvider),
    review: ref.watch(characterReviewRepositoryProvider),
    kind: 'character',
    people: ref.watch(characterPeopleRepositoryProvider),
    capabilities: () => _cachedServerCapabilities(ref),
  ),
);

/// Sorts people, then drawn characters with the same steps and their own thresholds.
final groupingRunnerProvider = Provider<GroupingRunner>(
  (ref) => GroupingRunner(
    db: ref.watch(databaseProvider),
    api: () => ref.read(mobileApiProvider),
    review: ref.watch(reviewRepositoryProvider),
    then: ref.watch(characterGroupingRunnerProvider),
    people: ref.watch(peopleRepositoryProvider),
    capabilities: () => _cachedServerCapabilities(ref),
  ),
);

final groupingFeedbackProvider = StreamProvider<String?>((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.settings)
        ..where((s) => s.key.equals(PeopleRepository.feedbackRevisionKey)))
      .watchSingleOrNull()
      .map((row) => row?.value)
      .distinct();
});

final scanKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: _en.scanChannelName,
    channelDescription: _en.scanChannelDescription,
  ),
);

final photoResultStoreProvider = Provider<PhotoResultStore>(
  (ref) => PhotoResultStore(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
    autoOrganizer: ref.watch(dynamicAutoOrganizerProvider),
  ),
);

/// "Detect faces/bodies again" for one photo or every photo of a person.
final redetectorProvider = Provider<Redetector>(
  (ref) => Redetector(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
    store: ref.watch(photoResultStoreProvider),
    media: ref.watch(mediaLibraryProvider),
    settings: ref.watch(appSettingsProvider),
    api: () => ref.read(mobileApiProvider),
    runExclusive: _libraryActionRunner(ref),
  ),
);

final videoCompactorProvider = Provider<VideoCompactor>(
  (ref) => VideoCompactor(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
  ),
);

/// Removes the drawn (anime/cartoon) faces older scans put in People; runs once at start-up.
final drawnFaceSweepProvider = Provider<DrawnFaceSweep>(
  (ref) => DrawnFaceSweep(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
  ),
);

/// Scanned videos that still keep a face/body row per frame (scanned before tracking).
final videosToCompactProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(videoCompactorProvider).watchPendingCount(),
);

// ignore: omit_obvious_property_types - an explicit type breaks the inference cycle through afterRun
final Provider<ScanEngine> scanEngineProvider = Provider<ScanEngine>((ref) {
  final link = ref.read(scanEngineLinkProvider);
  final engine = ScanEngine(
    library: ref.watch(libraryRepositoryProvider),
    media: ref.watch(mediaLibraryProvider),
    api: () => ref.read(mobileApiProvider),
    settings: ref.watch(appSettingsProvider),
    store: ref.watch(photoResultStoreProvider),
    grouping: ref.watch(groupingRunnerProvider),
    videoScan: VideoScan(
      db: ref.watch(databaseProvider),
      store: ref.watch(photoResultStoreProvider),
      settings: ref.watch(appSettingsProvider),
      localFrames: Platform.isAndroid ? const AndroidVideoFrames() : null,
    ),
    describeVideo: (stage, progress) => switch (stage) {
      'prepare' => _en.videoPreparing((progress * 100).floor()),
      'upload' => _en.videoUploading((progress * 100).floor()),
      'analyze' => _en.videoAnalyzing((progress * 100).floor()),
      'download' => _en.videoDownloading,
      'queue' => _en.videoWaiting,
      'verify' => _en.videoVerifying,
      'finish' => _en.videoFinishing,
      _ => _en.videoImporting,
    },
    keepAlive: ref.watch(scanKeepAliveProvider),
    keepAliveTitle: _en.scanNotificationTitle,
    photoActionMessage: _en.scanPhotoActionRunning,
    onBeforeStart: () => ref.read(libraryUpdateProvider.notifier).preempt(),
    describe: (p) {
      if (p.pausing) return 'Stopping scan…';
      if (p.phase == ScanPhase.preparing) {
        return p.found > 0
            ? 'Listing albums · ${p.found} found'
            : 'Preparing scan…';
      }
      if (p.phase == ScanPhase.waiting) {
        final base = p.message ?? 'Waiting for PC…';
        return p.total > 0 ? '$base · ${p.done + p.failed}/${p.total}' : base;
      }
      if (p.grouping) {
        return p.message ?? _en.scanSorting;
      }
      if (p.video != null) {
        return '${p.message ?? _en.scanRunning} · ${_en.scanNotificationText(p.done + p.failed, p.total, p.facesFound + p.video!.facesFound)}';
      }
      return _en.scanNotificationText(p.done + p.failed, p.total, p.facesFound);
    },
    afterRun: () async {
      await ref.read(cropCacheProvider).evict();
      if (ref.mounted) {
        unawaited(
          ref
              .read(backgroundFolderSyncQueueProvider)
              .resumeIfPending()
              .then((_) {}, onError: (_) {}),
        );
      }
      // Roadmap section 8.3: photos scanned before the feature get their regions in the background,
      // only while no scan runs, the user did not pause, and the PC is ready.
      Future<void>.delayed(const Duration(seconds: 10), () async {
        final scan = link.engine;
        if (!ref.mounted || scan == null) return;
        // pose descriptors of the bodies this pass added (cheap, local, no PC involved)
        await ref
            .read(poseIndexProvider)
            .rebuild(shouldContinue: () => !scan.isRunning);
        // saved pose / outfit categories look at the new bodies (a body the user removed stays removed)
        final categories = ref.read(bodyCategoriesProvider);
        await categories.rescoreAllPoses();
        await categories.rescoreAllOutfits();
        var backfillCancelled = false;
        bool idle() =>
            !backfillCancelled &&
            !scan.isRunning &&
            scan.progress.phase != ScanPhase.paused &&
            ref.read(serverStatusProvider).value is ServerReady;
        final activeScans = ref.read(activeScanProvider.notifier);

        Future<void> runTrackedBackfill({
          required String id,
          required String title,
          required String detail,
          required Future<int> Function() countPending,
          required Future<int> Function(
            bool Function() shouldContinue,
            void Function(int done) onProgress,
          )
          run,
        }) async {
          if (!ref.mounted || !idle()) return;
          final total = await countPending();
          if (!ref.mounted || !idle() || total <= 0) return;
          activeScans.start(
            id: id,
            title: title,
            detail: detail,
            total: total,
            onCancel: () => backfillCancelled = true,
          );
          try {
            await run(idle, (done) {
              if (!ref.mounted) return;
              activeScans.update(id, done: done, total: total);
            });
          } finally {
            if (ref.mounted) activeScans.finish(id);
          }
        }

        final sensitive = ref.read(sensitiveBackfillProvider);
        await runTrackedBackfill(
          id: 'backfill-sensitive',
          title: 'Scanning exposed regions',
          detail: 'Checking photos',
          countPending: sensitive.pending,
          run: (cont, onProgress) =>
              sensitive.run(shouldContinue: cont, onProgress: onProgress),
        );

        final embedding = ref.read(embeddingBackfillProvider);
        if (await embedding.enabled) {
          await runTrackedBackfill(
            id: 'backfill-body-embeddings',
            title: 'Extracting body fingerprints',
            detail: 'Analyzing bodies',
            countPending: embedding.pending,
            run: (cont, onProgress) =>
                embedding.run(shouldContinue: cont, onProgress: onProgress),
          );
        }

        final garment = ref.read(garmentBackfillProvider);
        if (await garment.enabled) {
          await runTrackedBackfill(
            id: 'backfill-garments',
            title: 'Tagging clothing',
            detail: 'Analyzing outfits',
            countPending: garment.pending,
            run: (cont, onProgress) =>
                garment.run(shouldContinue: cont, onProgress: onProgress),
          );
        }

        final status = ref.read(serverStatusProvider).value;
        if (status is ServerReady && status.capabilities.engines.equipment) {
          final equipment = ref.read(equipmentLibraryProvider);
          await runTrackedBackfill(
            id: 'backfill-equipment',
            title: 'Detecting equipment',
            detail: 'Scanning photos',
            countPending: equipment.pending,
            run: (cont, onProgress) =>
                equipment.run(shouldContinue: cont, onProgress: onProgress),
          );
        }
      });
    },
  );
  link.engine = engine;
  ref.onDispose(() {
    if (identical(link.engine, engine)) link.engine = null;
    engine.dispose();
  });
  return engine;
});

final bodyKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'antigravity_body_backfill',
    channelDescription:
        'Body & exposed-region fingerprint upgrade progress while the screen is off.',
  ),
);

final embeddingBackfillProvider = Provider<EmbeddingBackfill>((ref) {
  final backfill = EmbeddingBackfill(
    db: ref.watch(databaseProvider),
    media: ref.watch(mediaLibraryProvider),
    api: () => ref.read(mobileApiProvider),
    files: ref.watch(fileStoreProvider),
    keepAlive: ref.watch(bodyKeepAliveProvider),
  );
  ref.onDispose(backfill.dispose);
  return backfill;
});

final bodyBackfillSummaryProvider = StreamProvider<BodyBackfillSummary>(
  (ref) => ref.watch(embeddingBackfillProvider).watchUpgradeSummary(),
);

final bodyBackfillProgressProvider = StreamProvider<BodyBackfillProgress>((
  ref,
) async* {
  final backfill = ref.watch(embeddingBackfillProvider);
  yield backfill.progress;
  yield* backfill.progressStream;
});

final poseIndexProvider = Provider<PoseIndex>(
  (ref) => PoseIndex(ref.watch(databaseProvider)),
);

final poseAutoClustererProvider = Provider<PoseAutoClusterer>(
  (ref) => PoseAutoClusterer(ref.watch(databaseProvider)),
);

final exposedMatcherProvider = Provider<ExposedMatcher>(
  (ref) => ExposedMatcher(ref.watch(databaseProvider)),
);

/// Cuts a rotated rectangle out of the original photo (tests replace it).
final patchCutterProvider = Provider<PatchCutter>(
  (ref) => UiPatchCutter(ref.watch(mediaLibraryProvider)).call,
);

final bodyMarkStoreProvider = Provider<BodyMarkStore>(
  (ref) =>
      BodyMarkStore(ref.watch(databaseProvider), ref.watch(fileStoreProvider)),
);

final markMatcherProvider = Provider<MarkMatcher>(
  (ref) => MarkMatcher(
    ref.watch(databaseProvider),
    ref.watch(bodyMarkStoreProvider),
    () => ref.read(mobileApiProvider),
  ),
);

final exposedClustersProvider = Provider<ExposedClusters>(
  (ref) => ExposedClusters(ref.watch(databaseProvider)),
);

final bodyCategoriesProvider = Provider<BodyCategories>(
  (ref) => BodyCategories(
    ref.watch(databaseProvider),
    poses: ref.watch(poseIndexProvider),
  ),
);

final garmentBackfillProvider = Provider<GarmentBackfill>((ref) {
  return GarmentBackfill(
    db: ref.watch(databaseProvider),
    media: ref.watch(mediaLibraryProvider),
    api: () => ref.read(mobileApiProvider),
  );
});

final sensitiveBackfillProvider = Provider<SensitiveBackfill>((ref) {
  return SensitiveBackfill(
    db: ref.watch(databaseProvider),
    media: ref.watch(mediaLibraryProvider),
    api: () => ref.read(mobileApiProvider),
  );
});

/// Live progress of the scan (idle until one starts).
final scanProgressProvider = StreamProvider<ScanProgress>((ref) async* {
  final engine = ref.watch(scanEngineProvider);
  yield engine.progress;
  yield* engine.stream;
});

// ---- backup ----------------------------------------------------------------------------------

final outlineBackfillProvider = Provider<OutlineBackfill>((ref) {
  return OutlineBackfill(
    db: ref.watch(databaseProvider),
    media: ref.watch(mediaLibraryProvider),
    api: () => ref.read(mobileApiProvider),
    isServerReady: () {
      final status = ref.read(serverStatusProvider).value;
      return status is ServerReady;
    },
  );
});

final pendingOutlinesProvider = StreamProvider.autoDispose<int>(
  (ref) => ref.watch(outlineBackfillProvider).watchPending(),
);

final glintKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'antigravity_glint_backfill',
    channelDescription:
        'Face accuracy upgrade progress while the screen is off.',
  ),
);

final glintBackfillProvider = Provider<GlintBackfill>((ref) {
  final backfill = GlintBackfill(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    media: ref.watch(mediaLibraryProvider),
    videoFrames: Platform.isAndroid ? const AndroidVideoFrames() : null,
    keepAlive: ref.watch(glintKeepAliveProvider),
    api: () => ref.read(mobileApiProvider),
  );
  ref.onDispose(backfill.dispose);
  return backfill;
});

final glintBackfillSummaryProvider = StreamProvider<GlintBackfillSummary>(
  (ref) => ref.watch(glintBackfillProvider).watchSummary(),
);

final glintBackfillProgressProvider = StreamProvider<GlintBackfillProgress>((
  ref,
) async* {
  final backfill = ref.watch(glintBackfillProvider);
  yield backfill.progress;
  yield* backfill.stream;
});

final poseSemanticsKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'antigravity_pose_semantics_backfill',
    channelDescription:
        'Detailed position AI analysis progress while the screen is off.',
  ),
);

final poseSemanticsBackfillProvider = Provider<PoseSemanticsBackfill>((ref) {
  final backfill = PoseSemanticsBackfill(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    media: ref.watch(mediaLibraryProvider),
    videoFrames: Platform.isAndroid ? const AndroidVideoFrames() : null,
    keepAlive: ref.watch(poseSemanticsKeepAliveProvider),
    api: () => ref.read(mobileApiProvider),
  );
  ref.onDispose(backfill.dispose);
  return backfill;
});

final poseSemanticsSummaryProvider = StreamProvider<PoseSemanticsSummary>(
  (ref) => ref.watch(poseSemanticsBackfillProvider).watchSummary(),
);

final poseSemanticsProgressProvider = StreamProvider<PoseSemanticsProgress>((
  ref,
) async* {
  final backfill = ref.watch(poseSemanticsBackfillProvider);
  yield backfill.progress;
  yield* backfill.stream;
});

final pcTaskQueueKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'antigravity_pc_task_queue',
    channelDescription: 'Sequential PC task queue progress while the screen is off.',
    fallbackOnly: true,
  ),
);

final magicOrganizeKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => const ForegroundServiceKeepAlive(
    channelName: 'antigravity_magic_organize',
    channelDescription: 'Magic Organize progress while the screen is off.',
  ),
);

final pcTaskQueueProvider = Provider<PcTaskQueue>((ref) {
  final db = ref.watch(databaseProvider);
  GroupingCancelToken? magicOrganizeCancel;
  final queue = PcTaskQueue(
    readSetting: () async {
      final row = await (db.select(
        db.settings,
      )..where((s) => s.key.equals(PcTaskQueue.settingKey))).getSingleOrNull();
      return row?.value;
    },
    writeSetting: (value) async {
      await db.into(db.settings).insertOnConflictUpdate(
        SettingsCompanion.insert(key: PcTaskQueue.settingKey, value: value),
      );
    },
    checkPcAvailability: () {
      final status = ref.read(serverStatusProvider).value;
      if (status is ServerReady) return PcAvailability.ready;
      if (status is ServerBusy) return PcAvailability.busy;
      return PcAvailability.offline;
    },
    runTask: (task) async {
      switch (task.kind) {
        case PcTaskKind.scan:
          final engine = ref.read(scanEngineProvider);
          if (engine.isRunning) {
            await engine.stream.firstWhere((p) => !p.isActive);
          } else {
            await engine.start(enumerate: task.enumerateScan);
          }
          final p = engine.progress;
          if (p.phase == ScanPhase.paused) {
            if (p.pauseReason == PauseReason.pcBusy) {
              return PcTaskExecutionResult.busy(p.message);
            }
            if (p.pauseReason == PauseReason.offline) {
              return PcTaskExecutionResult.offline(p.message);
            }
            if (p.pauseReason == PauseReason.user) {
              return const PcTaskExecutionResult.paused();
            }
            return PcTaskExecutionResult.failed(p.message ?? 'Scan paused');
          }
          return const PcTaskExecutionResult.completed();
        case PcTaskKind.faceUpgrade:
          final glint = ref.read(glintBackfillProvider);
          if (task.retrySkipped) {
            await glint.resetSkipped();
          }
          final res = await glint.run();
          if (res.wasBusy) return PcTaskExecutionResult.busy(res.lastError);
          if (res.paused) return const PcTaskExecutionResult.paused();
          if (res.lastError != null) {
            return PcTaskExecutionResult.failed(res.lastError!);
          }
          return const PcTaskExecutionResult.completed();
        case PcTaskKind.bodyUpgrade:
          final body = ref.read(embeddingBackfillProvider);
          if (task.retrySkipped) {
            await body.resetSkipped();
          }
          final res = await body.runFullUpgrade();
          if (res.wasBusy) return PcTaskExecutionResult.busy(res.lastError);
          if (res.paused) return const PcTaskExecutionResult.paused();
          if (res.lastError != null) {
            return PcTaskExecutionResult.failed(res.lastError!);
          }
          return const PcTaskExecutionResult.completed();
        case PcTaskKind.poseSemantics:
          final pose = ref.read(poseSemanticsBackfillProvider);
          if (task.retrySkipped) {
            await pose.resetSkipped();
          }
          final res = await pose.run();
          if (res.wasBusy) return PcTaskExecutionResult.busy(res.lastError);
          if (res.paused) return const PcTaskExecutionResult.paused();
          if (res.lastError != null) {
            return PcTaskExecutionResult.failed(res.lastError!);
          }
          return const PcTaskExecutionResult.completed();
        case PcTaskKind.magicOrganize:
          final progressNotifier = ref.read(
            magicOrganizeProgressProvider.notifier,
          );
          final keepAlive = ref.read(magicOrganizeKeepAliveProvider);
          final cancel = magicOrganizeCancel = GroupingCancelToken();
          String describeOrganize(MagicOrganizeProgress p) => switch (p.stage) {
            MagicOrganizeStage.preparing => 'Preparing organization…',
            MagicOrganizeStage.cleaningBackground =>
              'Cleaning background faces…',
            MagicOrganizeStage.focusingMain => 'Focusing main people…',
            MagicOrganizeStage.organizingLibrary => switch (p.rebuildStage) {
              GroupingRebuildStage.waiting => 'Waiting for PC…',
              GroupingRebuildStage.preparing => 'Preparing groups…',
              GroupingRebuildStage.faces => 'Grouping faces…',
              GroupingRebuildStage.bodies => 'Linking bodies…',
              GroupingRebuildStage.review => 'Updating review queue…',
              null => 'Organizing library…',
            },
            MagicOrganizeStage.finishing => 'Finishing organization…',
          };
          var keepAliveStarted = false;
          try {
            const initial = MagicOrganizeProgress(
              stage: MagicOrganizeStage.preparing,
              step: 1,
            );
            progressNotifier.update(initial);
            try {
              await keepAlive.startWithCancel(
                title: 'Magic Organize',
                text: describeOrganize(initial),
                onCancel: () {
                  cancel.cancel('Cancelled by user');
                  unawaited(
                    keepAlive
                        .update('Cancelling Magic Organize…')
                        .catchError((Object _) {}),
                  );
                },
              );
              keepAliveStarted = true;
            } catch (_) {}
            final service = ref.read(magicOrganizeServiceProvider);
            final result = await service.run(
              onProgress: (p) {
                progressNotifier.update(p);
                if (keepAliveStarted && !cancel.isCancelled) {
                  unawaited(
                    keepAlive
                        .update(describeOrganize(p))
                        .catchError((Object _) {}),
                  );
                }
              },
              cancel: cancel,
            );
            if (!result.skipped) {
              ref.read(groupingCascadeNoticeProvider.notifier).dismiss();
            }
            return const PcTaskExecutionResult.completed();
          } on GroupingCancelledException {
            return const PcTaskExecutionResult.paused();
          } finally {
            if (identical(magicOrganizeCancel, cancel)) {
              magicOrganizeCancel = null;
            }
            progressNotifier.update(null);
            if (keepAliveStarted) {
              try {
                await keepAlive.stop();
              } catch (_) {}
            }
          }
      }
    },
    pauseTask: (kind) async {
      switch (kind) {
        case PcTaskKind.scan:
          ref.read(scanEngineProvider).pause();
        case PcTaskKind.faceUpgrade:
          ref.read(glintBackfillProvider).pause();
        case PcTaskKind.bodyUpgrade:
          ref.read(embeddingBackfillProvider).pause();
        case PcTaskKind.poseSemantics:
          ref.read(poseSemanticsBackfillProvider).pause();
        case PcTaskKind.magicOrganize:
          magicOrganizeCancel?.cancel('Cancelled by user');
      }
    },
    keepAlive: ref.watch(pcTaskQueueKeepAliveProvider),
    onBeforeRunTask: () => ref.read(libraryUpdateProvider.notifier).preempt(),
  );
  ref.listen(serverStatusProvider, (_, _) => queue.notifyPcStatusChanged());
  unawaited(queue.restore());
  ref.onDispose(queue.dispose);
  return queue;
});

final pcTaskQueueStateProvider = StreamProvider<PcTaskQueueState>((ref) async* {
  final queue = ref.watch(pcTaskQueueProvider);
  yield queue.state;
  yield* queue.stream;
});

final externalBackupKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'external_backup',
    channelDescription: _en.externalBackupTitle,
  ),
);

final externalBackupApiProvider = Provider<ExternalBackupApi?>((ref) {
  final api = ref.watch(mobileApiProvider);
  return api is HttpMobileApi ? api.externalBackup : null;
});

final externalBackupDrivesProvider = FutureProvider.autoDispose
    .family<List<BackupDrive>, String>((ref, root) async {
      final api = ref.watch(externalBackupApiProvider);
      return api == null ? [] : api.listDrives(rootFolder: root);
    });

final externalBackupEngineProvider = Provider<ExternalBackupEngine>((ref) {
  final engine = ExternalBackupEngine(
    db: ref.watch(databaseProvider),
    media: ref.watch(mediaLibraryProvider) as BackupMediaSource,
    keepAlive: ref.watch(externalBackupKeepAliveProvider),
    notificationTitle: _en.externalBackupTitle,
    preparingText: _en.externalBackupPreparing,
    connection: () {
      final session = ref.read(sessionProvider);
      final api = ref.read(externalBackupApiProvider);
      return session == null || api == null ? null : (id: session.serverId, api: api);
    },
    exportDatabase: (dir) => ref.read(backupServiceProvider).export(
      dir, recordBackup: false,
    ),
  );
  ref.onDispose(engine.dispose);
  return engine;
});

final backupServiceProvider = Provider<BackupService>(
  (ref) => BackupService(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
    settings: ref.watch(appSettingsProvider),
  ),
);

final groupPoseMatcherProvider = Provider<GroupPoseMatcher>(
  (ref) => GroupPoseMatcher(ref.watch(databaseProvider)),
);
final equipmentLibraryProvider = Provider<EquipmentLibrary>(
  (ref) => EquipmentLibrary(
    db: ref.watch(databaseProvider),
    media: ref.watch(mediaLibraryProvider),
    api: () => ref.read(mobileApiProvider),
  ),
);

final identityGroupsRepositoryProvider = Provider<IdentityGroupsRepository>(
  (ref) => IdentityGroupsRepository(
    ref.watch(databaseProvider),
    autoOrganizer: ref.watch(dynamicAutoOrganizerProvider),
  ),
);
final identityGroupsProvider = StreamProvider<List<IdentityGroupSummary>>(
  (ref) => ref.watch(identityGroupsRepositoryProvider).watch(),
);

final mediaOrganizerBridgeProvider = Provider<MediaOrganizerBridge>(
  (ref) => const AndroidMediaOrganizer(),
);

final mediaDeleteBridgeProvider = Provider<MediaDeleteBridge>(
  (ref) => const MethodChannelMediaDeleteBridge(),
);

final mediaDeleteServiceProvider = Provider<MediaDeleteService>(
  (ref) => MediaDeleteService(
    db: ref.watch(databaseProvider),
    bridge: ref.watch(mediaDeleteBridgeProvider),
    files: ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
    runExclusive: _libraryActionRunner(ref),
  ),
);

/// The running [ScanEngine], for callbacks of providers the engine itself depends on.
class ScanEngineLink {
  ScanEngine? engine;
}

final scanEngineLinkProvider = Provider<ScanEngineLink>(
  (ref) => ScanEngineLink(),
);

LibraryActionRunner _libraryActionRunner(Ref ref) => <T>(work) {
  final engine = ref.read(scanEngineLinkProvider).engine;
  return engine?.runLibraryAction(work) ?? work();
};

final personMediaOrganizerProvider = Provider<PersonMediaOrganizer>(
  (ref) => PersonMediaOrganizer(
    db: ref.watch(databaseProvider),
    bridge: ref.watch(mediaOrganizerBridgeProvider),
    runExclusive: _libraryActionRunner(ref),
    sharedFolderPolicy: SharedFolderPolicy.smartShared,
    routingConfigReader: () async {
      final settings = await ref.read(appSettingsProvider).load();
      return OrganizeRoutingConfig(
        policy: settings.sharedFolderPolicy,
        sharedPairMinMedia: settings.sharedPairMinMedia,
        keepOriginalFilenames: settings.keepOriginalFilenames,
      );
    },
    beforeMove: () async {
      // not ref.read(scanEngineProvider): the engine depends on this organizer (through the result store),
      // and Riverpod refuses that read as a cycle in debug builds - every move then failed with
      // "CircularDependencyError". No engine yet means no scan is running.
      final engine = ref.read(scanEngineLinkProvider).engine;
      if (engine != null) {
        engine.mediaOrganizationActive = true;
      }
    },
    afterMove: () async {
      try {
        ref.read(thumbnailServiceProvider).clear();
        await ref
            .read(mediaLibraryProvider)
            .clearCache()
            .catchError((Object _) {});
      } finally {
        ref.read(scanEngineLinkProvider).engine?.mediaOrganizationActive =
            false;
      }
    },
    rootFolder: () async {
      final bridge = ref.read(mediaOrganizerBridgeProvider);
      return bridge is AndroidMediaOrganizer && await bridge.hasAllFilesAccess()
          ? PersonMediaOrganizer.topRoot
          : PersonMediaOrganizer.dcimRoot;
    },
  ),
);

/// Where organized photos go now (shown on the Organize screen).
final organizeRootProvider = FutureProvider.autoDispose<String>((ref) async {
  final bridge = ref.watch(mediaOrganizerBridgeProvider);
  return bridge is AndroidMediaOrganizer && await bridge.hasAllFilesAccess()
      ? PersonMediaOrganizer.topRoot
      : PersonMediaOrganizer.dcimRoot;
});

final folderSyncKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'antigravity_folder_sync',
    channelDescription:
        'Organizing confirmed photos into folders in the background.',
  ),
);

final feedbackKeepAliveProvider = Provider<ScanKeepAlive>(
  (ref) => ForegroundServiceKeepAlive(
    channelName: 'antigravity_active_learning',
    channelDescription:
        'Applying confirmed face & body decisions in the background.',
  ),
);

final backgroundFolderSyncQueueProvider = Provider<BackgroundFolderSyncQueue>((
  ref,
) {
  final directAutoOrganizer = DynamicAutoOrganizer(
    db: ref.watch(databaseProvider),
    organizer: ref.watch(personMediaOrganizerProvider),
    enabled: () async =>
        (await ref.read(appSettingsProvider).load()).autoOrganizeEnabled,
    deferWhileScanning: (ids) {
      final scan = ref.read(scanEngineLinkProvider).engine;
      if (scan == null || !scan.isRunning || scan.hasLibraryAccess) {
        return false;
      }
      scan.deferOrganization(ids);
      return true;
    },
  );
  final queue = BackgroundFolderSyncQueue(
    db: ref.watch(databaseProvider),
    autoOrganizer: directAutoOrganizer,
    keepAlive: ref.watch(folderSyncKeepAliveProvider),
    isScanRunning: () =>
        ref.read(scanEngineLinkProvider).engine?.isRunning == true,
  );
  ref.onDispose(queue.dispose);
  return queue;
});

final dynamicAutoOrganizerProvider = Provider<DynamicAutoOrganizer>((ref) {
  final queue = ref.watch(backgroundFolderSyncQueueProvider);
  return DynamicAutoOrganizer(
    db: ref.watch(databaseProvider),
    organizer: ref.watch(personMediaOrganizerProvider),
    enabled: () async =>
        (await ref.read(appSettingsProvider).load()).autoOrganizeEnabled,
    deferWhileScanning: (ids) {
      final scan = ref.read(scanEngineLinkProvider).engine;
      if (scan == null || !scan.isRunning || scan.hasLibraryAccess) {
        return false;
      }
      // Identity edits can run inside an existing database transaction. Never
      // wait there for the scan's store transaction: defer only the file moves.
      scan.deferOrganization(ids);
      return true;
    },
    enqueueMediaHandler: queue.enqueueMedia,
    enqueuePeopleHandler: queue.enqueuePeople,
  );
});

final bodyLinkGuardProvider = Provider<BodyLinkGuard>((ref) {
  return BodyLinkGuard(ref.watch(databaseProvider));
});

final correctionServiceProvider = Provider<CorrectionService>((ref) {
  return CorrectionService(
    db: ref.watch(databaseProvider),
    peopleRepo: ref.watch(peopleRepositoryProvider),
    bodyLinkGuard: ref.watch(bodyLinkGuardProvider),
    autoOrganizer: ref.watch(dynamicAutoOrganizerProvider),
  );
});

final correctionsQueriesProvider = Provider<CorrectionsQueries>((ref) {
  return CorrectionsQueries(ref.watch(databaseProvider));
});

final targetedDetectionServiceProvider = Provider<TargetedDetectionService>((
  ref,
) {
  return TargetedDetectionService(
    db: ref.watch(databaseProvider),
    files: ref.watch(fileStoreProvider),
  );
});

final personCollectorServiceProvider = Provider<PersonCollectorService>(
  (ref) => PersonCollectorService(
    ref.watch(databaseProvider),
    index: ref.watch(embeddingIndexProvider),
  ),
);

final verifiedBodyMatcherProvider = Provider<VerifiedBodyMatcher>(
  (ref) => VerifiedBodyMatcher(ref.watch(databaseProvider)),
);

final identityFingerprintServiceProvider = Provider<IdentityFingerprintService>(
  (ref) => IdentityFingerprintService(
    db: ref.watch(databaseProvider),
    redetector: ref.watch(redetectorProvider),
    collector: ref.watch(personCollectorServiceProvider),
    bodyMatcher: ref.watch(verifiedBodyMatcherProvider),
    poseIndex: ref.watch(poseIndexProvider),
    peopleRepoForKind: (kind) => kind == 'character'
        ? ref.read(characterPeopleRepositoryProvider)
        : ref.read(peopleRepositoryProvider),
    autoOrganizer: ref.watch(dynamicAutoOrganizerProvider),
  ),
);

final personFingerprintProvider = StreamProvider.autoDispose
    .family<IdentityFingerprint?, int>(
      (ref, id) =>
          ref.watch(identityFingerprintServiceProvider).watchFingerprint(id),
    );

final cleanRescanServiceProvider = Provider<CleanRescanService>(
  (ref) => CleanRescanService(
    ref.watch(databaseProvider),
    ref.watch(fileStoreProvider),
    index: ref.watch(embeddingIndexProvider),
    onCachesInvalidated: () {
      ref.read(personCollectorServiceProvider).invalidateCache();
      ref.read(verifiedBodyMatcherProvider).invalidateCache();
    },
  ),
);

final cleanRescanActiveProvider = StreamProvider<bool>(
  (ref) => CleanRescanService.watchActive(ref.watch(databaseProvider)),
);

/// One-tap all-in-one library cleanup + dual-model rebuild + focus mode.
final magicOrganizeServiceProvider = Provider<MagicOrganizeService>(
  (ref) => MagicOrganizeService(
    db: ref.watch(databaseProvider),
    settings: ref.watch(appSettingsProvider),
    review: ref.watch(reviewRepositoryProvider),
    grouping: ref.watch(groupingRunnerProvider),
    runExclusive: _libraryActionRunner(ref),
  ),
);

/// Summary of the most recent background active-learning cascade triggered by manual decisions.
class GroupingCascadeNotice {
  const GroupingCascadeNotice({
    required this.assigned,
    required this.newPeople,
    required this.peopleMerged,
    required this.bodiesLinked,
    required this.reviewReduced,
    required this.timestamp,
  });

  final int assigned;
  final int newPeople;
  final int peopleMerged;
  final int bodiesLinked;
  final int reviewReduced;
  final DateTime timestamp;

  bool get hasActivity =>
      assigned > 0 ||
      newPeople > 0 ||
      peopleMerged > 0 ||
      bodiesLinked > 0 ||
      reviewReduced > 0;
}

class GroupingCascadeNoticeNotifier extends Notifier<GroupingCascadeNotice?> {
  @override
  GroupingCascadeNotice? build() => null;

  void publish(GroupingCascadeNotice notice) {
    if (notice.hasActivity) state = notice;
  }

  void dismiss() => state = null;
}

final groupingCascadeNoticeProvider =
    NotifierProvider<GroupingCascadeNoticeNotifier, GroupingCascadeNotice?>(
      GroupingCascadeNoticeNotifier.new,
    );
