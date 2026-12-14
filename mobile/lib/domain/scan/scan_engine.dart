import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;

import '../../data/api/api_exception.dart';
import '../../data/api/dtos/analyze.dart';
import '../../data/api/mobile_api.dart';
import '../../data/api/video_api.dart';
import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../../data/media/scan_scope.dart';
import '../../data/repositories/app_settings.dart';
import '../../data/repositories/face_refresh.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/people_repository.dart';
import '../grouping/grouping_config.dart';
import '../grouping/grouping_runner.dart';
import 'clean_rescan_service.dart';
import 'photo_result_store.dart';
import 'scan_state.dart';
import 'video_scan.dart';
import 'video_scan_progress.dart';

/// How long the engine keeps retrying a busy / unreachable PC before it pauses by itself.
class ScanPolicy {
  const ScanPolicy({
    this.busyRetries =
        20, // x Retry-After (15 s) = about 5 minutes of a busy GPU
    this.offlineRetries =
        10, // 3 s, 6 s, 12 s, 24 s, then 30 s (~3.5 min resilience for Wi-Fi drops)
    this.serverErrorRetries = 2,
    this.defaultBusyWait = const Duration(seconds: 15),
    this.cacheClearEvery = 40,
  });

  final int busyRetries;
  final int offlineRetries;
  final int serverErrorRetries;
  final Duration defaultBusyWait;
  final int cacheClearEvery;
}

/// Scans the phone's photos into the library:
///
///   list the chosen albums -> queue new / edited photos (the `media` table is the queue)
///   -> per photo: downscale <= 2560 px JPEG -> POST /v1/analyze/image -> dedupe against the
///      library -> faces, bodies and crops in ONE transaction
///   -> every so often (and at the end): grouping rounds on the PC
///
/// Everything is persistent and idempotent: kill the app at any moment and the next [start] picks
/// up where it stopped (a photo being scanned goes back to the queue; a finished photo is never
/// redone). A busy GPU (503) is waited out, an unreachable PC is retried with backoff and then the
/// scan pauses by itself - nothing is lost either way.
class ScanEngine {
  ScanEngine({
    required LibraryRepository library,
    required this._media,
    required this._api,
    required this._settings,
    required this._store,
    required this._grouping,
    this._videoScan,
    String Function(String, double)? describeVideo,
    this._keepAlive = const NoKeepAlive(),
    this._policy = const ScanPolicy(),
    DateTime Function()? clock,
    Future<void> Function(Duration)? delay,
    String Function(ScanProgress)? describe,
    String keepAliveTitle = 'Scanning your photos',
    this._photoActionMessage = 'Applying photo action…',
    this._afterRun,
    this._onBeforeStart,
  }) : _repo = library,
       _clock = clock ?? DateTime.now,
       _delay = delay ?? ((d) => Future<void>.delayed(d)),
       _describe = describe ?? _defaultDescribe,
       _title = keepAliveTitle,
       _describeVideo =
           describeVideo ??
           ((stage, progress) => '$stage ${(progress * 100).round()}%');

  final LibraryRepository _repo;
  final MediaLibrary _media;
  final MobileApi? Function() _api;
  final AppSettings _settings;
  final PhotoResultStore _store;
  final GroupingRunner _grouping;
  final ScanKeepAlive _keepAlive;
  final ScanPolicy _policy;

  /// Runs after a scan pass finished (thumbnail cache trim).
  final Future<void> Function()? _afterRun;

  /// Invoked when a scan starts so preemptible background work (such as
  /// automatic confirmation grouping) yields immediately instead of blocking.
  final void Function()? _onBeforeStart;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _delay;
  final String Function(ScanProgress) _describe;
  final String _title;
  final String _photoActionMessage;
  final VideoScan? _videoScan;
  final String Function(String, double) _describeVideo;

  static String _defaultDescribe(ScanProgress p) =>
      '${p.done + p.failed}/${p.total} photos, ${p.facesFound} faces';

  final _controller = StreamController<ScanProgress>.broadcast();
  ScanProgress _progress = const ScanProgress();
  bool _active = false;
  bool _canDetectCharacters = false;
  bool _canRepairCharacters = false;

  /// The PC has the NudeNet model: scans of real photos also ask for exposed / covered regions
  /// (roadmap section 8). Drawn albums never do.
  bool _canDetectSensitive = false;

  /// Also the DINOv2 model: scans of real photos ask for exposed-region embeddings (roadmap 7.5).
  bool _canEmbedBodies = false;

  /// GlintR100 (`glintr100@1`) secondary face embedding model is available on the PC.
  bool _canGlintV2 = false;
  Completer<void>? _settled;
  bool _pauseRequested = false;
  int _pauseVersion = 0;
  bool _allowReconnectResume = true;
  bool _keepAliveOn = false;
  DateTime _lastNotification = DateTime.fromMillisecondsSinceEpoch(0);
  Future<(String, Uint8List?)?>? _preparedPhoto;

  ScanProgress get progress => _progress;
  Stream<ScanProgress> get stream => _controller.stream;
  bool get isRunning => _active;

  /// Original-file organization holds this while MediaStore paths are changing.
  bool mediaOrganizationActive = false;

  static const _inLibraryActionKey = #agLibraryAction;
  final _libraryActions = Queue<_LibraryAction>();
  Future<void>? _libraryActionDrain;
  String? _activeActionMessage;
  int _libraryActionVersion = 0;
  Object? _scanZoneToken;
  Object? _libraryActionToken;
  final _inFlight = <Future<void>>{};

  /// Scan-owned work and nested photo actions already hold the library boundary.
  bool get hasLibraryAccess =>
      (_active &&
          _scanZoneToken != null &&
          identical(Zone.current[_inScanKey], _scanZoneToken)) ||
      (_libraryActionToken != null &&
          identical(Zone.current[_inLibraryActionKey], _libraryActionToken));

  void deferOrganization(Iterable<int> mediaIds) =>
      _store.pendingOrganize.addAll(mediaIds);

  /// Run a foreground photo operation between complete scan items. The current
  /// upload/store finishes first; the same scan and foreground service continue
  /// afterwards. Failure belongs to the action, never to the scan queue.
  Future<T> runLibraryAction<T>(
    Future<T> Function() work, {
    String? waitingMessage,
  }) {
    if (hasLibraryAccess) return work();
    final action = _PendingLibraryAction(work, waitingMessage: waitingMessage);
    _libraryActions.add(action);
    if (!_active) unawaited(_drainLibraryActions());
    return action.result.future;
  }

  Future<void> _drainLibraryActions() {
    final running = _libraryActionDrain;
    if (running != null) return running;
    if (_libraryActions.isEmpty) return Future<void>.value();
    final settled = Completer<void>();
    _libraryActionDrain = settled.future;
    () async {
      final before = _progress;
      final showWaiting = _active && before.isActive;
      try {
        while (_libraryActions.isNotEmpty) {
          final nextMessage =
              _libraryActions.first.waitingMessage ?? _photoActionMessage;
          _activeActionMessage = nextMessage;
          if (showWaiting) {
            _emit(
              before.copyWith(
                phase: ScanPhase.waiting,
                message: nextMessage,
                clearEta: true,
              ),
            );
          }
          await _preparedPhoto;
          // Pause may abandon an upload/grouping future. A foreground action
          // still waits for that request to finish before using the PC/library.
          await Future.wait(_inFlight.toList());
          final action = _libraryActions.removeFirst();
          _activeActionMessage = action.waitingMessage ?? _photoActionMessage;
          final token = _libraryActionToken = Object();
          try {
            await runZoned(
              action.execute,
              zoneValues: {_inScanKey: null, _inLibraryActionKey: token},
            );
          } finally {
            _libraryActionToken = null;
          }
          _libraryActionVersion++;
        }
      } finally {
        _activeActionMessage = null;
        if (showWaiting && _active) {
          _emit(before.copyWith(pausing: _pauseRequested));
        }
        _libraryActionDrain = null;
        settled.complete();
      }
    }();
    return settled.future;
  }

  void _emit(ScanProgress next) {
    _progress = next;
    if (!_controller.isClosed) _controller.add(next);
  }

  /// Asks the running scan to stop after the photo it is on.
  void pause() {
    _pauseVersion++;
    _allowReconnectResume = false;
    _pauseRequested = true;
    if (!_pauseSignal.isCompleted) _pauseSignal.complete();
    // Immediate feedback: the button must not look dead while a request is in flight.
    if (_active && _progress.isActive && !_progress.pausing) {
      _emit(_progress.copyWith(pausing: true));
      if (_keepAliveOn) {
        unawaited(_keepAlive.update('Stopping scan…').catchError((Object _) {}));
      }
    }
  }

  /// Cancels the running scan immediately and clears auto-resume state so it
  /// stays stopped until the user starts a scan again.
  Future<void> cancel() async {
    pause();
    await _settings.setScanActive(false);
  }

  static const _inScanKey = #agScanEngineRun;

  Completer<void> _pauseSignal = Completer<void>();

  /// A photo the phone cannot decode in this long is marked failed instead of hanging the queue.
  static const _readTimeout = Duration(seconds: 30);

  /// Awaits [work] but gives up (null) the moment the user pauses, so a slow or hung request
  /// cannot keep the scan "running" after Pause. The abandoned call finishes (or fails) unobserved.
  Future<T?> _orPause<T>(Future<T> work) {
    final pending = work.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _inFlight.add(pending);
    unawaited(pending.whenComplete(() => _inFlight.remove(pending)));
    final guarded = work.then<T?>((v) => v);
    guarded.ignore();
    return Future.any<T?>([guarded, _pauseSignal.future.then<T?>((_) => null)]);
  }

  /// Waits until all current database/file writes and grouping have settled.
  /// Backup and restore must not race the photo currently being analysed.
  Future<void> pauseAndWait() async {
    // Called from the scan's own work (the auto-organizer runs inside the photo store): the scan is
    // already serial and cannot settle until this returns, so pausing + waiting would deadlock it
    // (and flip the card to "Pausing..." by itself).
    if (hasLibraryAccess) return;
    pause();
    await _settled?.future;
    await _drainLibraryActions();
  }

  /// Hides the summary of a finished scan (the progress card goes away).
  void dismiss() {
    if (!_active && _progress.phase == ScanPhase.completed) {
      _emit(const ScanProgress());
    }
  }

  Future<void> dispose() async {
    pause();
    await _controller.close();
  }

  /// After a restart: if a scan was running when the app died, carry on (without re-listing the albums).
  /// Files an older app version scanned are redone too, once, without waiting for the next scan.
  Future<void> resumeIfInterrupted() async {
    if (_active || _api() == null) return;
    final prefs = await _settings.load();
    final outdated = prefs.activeMediaScope == null
        ? await _repo.requeueOutdated()
        : 0;
    if (prefs.scanActive || outdated > 0) {
      await start(enumerate: false);
    }
  }

  Future<void> resumeAfterConnectionRestored() async {
    if (_allowReconnectResume &&
        !_active &&
        _progress.phase == ScanPhase.paused &&
        _progress.pauseReason == PauseReason.offline) {
      await start(enumerate: false);
    }
  }

  Future<void> _requireIdentityRepair() async {
    final api = _api();
    if (api == null) throw StateError('Connect to your PC to queue a re-scan.');
    final caps = await api.capabilities();
    if (!caps.engines.characterLibraryRepair) {
      throw StateError(
        'Update the PC server and check its face and character models to rescan and repair identities.',
      );
    }
  }

  /// Returns once the request is durable, so browsing can continue immediately.
  Future<void> queueIdentityRescan(int personId) async {
    final pauseVersion = _pauseVersion;
    await _requireIdentityRepair();
    await _repo.identityRescan.queue(personId);
    await _startQueuedRescans(pauseVersion);
  }

  Future<void> queueLibraryIdentityRescan() async {
    final pauseVersion = _pauseVersion;
    await _requireIdentityRepair();
    await _repo.identityRescan.queueLibrary();
    await _startQueuedRescans(pauseVersion);
  }

  /// Fast targeted body-only photo refresh (multi-body, exposed, or unpaired-body real photos;
  /// skips all videos and illustrated/anime media) followed by full regrouping.
  Future<void> queueSmartBodyRefresh() async {
    final pauseVersion = _pauseVersion;
    await _requireIdentityRepair();
    await _repo.identityRescan.queueSmartBodyRefresh();
    await _startQueuedRescans(pauseVersion);
  }

  static const _faceRefreshNeedsPc =
      'Update the PC server and check the People and Characters face models to use the quick face scan.';

  Future<void> queueFaceRefresh() async {
    final pauseVersion = _pauseVersion;
    final caps = await _api()?.capabilities();
    if (caps == null || !caps.engines.faceOnlyScan) {
      throw StateError(_faceRefreshNeedsPc);
    }
    await _repo.faceRefresh.request();
    await _startQueuedRescans(pauseVersion);
  }

  Future<void> _startQueuedRescans(int pauseVersion) async {
    if (_pauseVersion != pauseVersion) return;
    if (!_active) {
      if (!mediaOrganizationActive) await _settings.setScanActive(true);
      if (_pauseVersion != pauseVersion) {
        await _settings.setScanActive(false);
        return;
      }
      unawaited(start(enumerate: false));
    } else {
      _continueQueuedRescansAfterRun();
    }
  }

  void _continueQueuedRescansAfterRun() {
    final settled = _settled;
    if (settled == null) return;
    // Includes requests arriving while the last pass is stopping its service.
    unawaited(
      settled.future.then((_) async {
        if (!_pauseRequested &&
            _progress.phase == ScanPhase.completed &&
            await _repo.identityRescan.personId() == null &&
            (await _repo.faceRefresh.requested() ||
                await _repo.identityRescan.hasQueued())) {
          await start(enumerate: false);
        }
      }),
    );
  }

  /// Runs until the queue is empty or the scan is paused. `enumerate` = list the chosen albums first
  /// (a new scan); false = just work through what is already queued (resume).
  Future<void> start({
    bool enumerate = true,
    Set<String>? albumIds,
    bool repairCharacters = false,
    int? repairPersonId,
    bool resumeRepairs = true,
  }) async {
    if (repairPersonId != null) {
      final pauseVersion = _pauseVersion;
      try {
        await _requireIdentityRepair();
        await _repo.identityRescan.queue(repairPersonId);
      } catch (e) {
        if (!_active) {
          await _pause(
            _api() == null ? PauseReason.notPaired : PauseReason.error,
            '$e',
          );
        }
        return;
      }
      if (_pauseVersion != pauseVersion) return;
      if (_active) {
        _continueQueuedRescansAfterRun();
        return;
      }
      enumerate = false;
      repairCharacters = false;
      resumeRepairs = true;
    }
    if (_active || mediaOrganizationActive) return;
    _allowReconnectResume = true;
    _active = true;
    final settled = _settled = Completer<void>();
    _pauseRequested = false;
    _pauseSignal = Completer<void>();
    final scanToken = _scanZoneToken = Object();
    try {
      // Preempt any background confirmation grouping before waiting on library actions.
      _onBeforeStart?.call();
      if (_libraryActionDrain != null || _libraryActions.isNotEmpty) {
        _emit(
          _progress.copyWith(
            phase: ScanPhase.waiting,
            message: _activeActionMessage ?? _photoActionMessage,
            clearEta: true,
          ),
        );
      }
      await _drainLibraryActions();
      if (_pauseRequested) {
        await _pause(PauseReason.user);
        return;
      }
      var listAlbums = enumerate;
      var repairLibrary = repairCharacters;
      var resume = resumeRepairs;
      do {
        await runZoned(
          () => _run(
            listAlbums,
            albumIds: albumIds,
            repairCharacters: repairLibrary,
            resumeRepairs: resume,
          ),
          zoneValues: {_inScanKey: scanToken},
        );
        if (_pauseRequested ||
            _progress.phase != ScanPhase.completed ||
            await _repo.identityRescan.personId() != null) {
          break;
        }
        listAlbums = false;
        repairLibrary = false;
        resume = true;
      } while (await _repo.identityRescan.hasQueued() ||
          await _repo.identityRescan.libraryActive() ||
          await _repo.faceRefresh.requested());
    } catch (e) {
      await _pause(PauseReason.error, '$e');
    } finally {
      try {
        await _preparedPhoto?.timeout(
          const Duration(seconds: 10),
          onTimeout: () => null,
        );
        _preparedPhoto = null;
        if (_keepAliveOn) {
          _keepAliveOn = false;
          await _keepAlive.stop().timeout(
            const Duration(seconds: 10),
            onTimeout: () {},
          );
        }
      } finally {
        _active = false;
        _scanZoneToken = null;
        _settled = null;
        settled.complete();
        // Also release actions queued during preparation, an error, Pause or
        // foreground-service shutdown, when no next scan iteration will run.
        await _drainLibraryActions();
      }
    }
  }

  Future<void> _pause(PauseReason reason, [String? message]) async {
    await _settings.setScanActive(false);
    _emit(
      _progress.copyWith(
        phase: ScanPhase.paused,
        pauseReason: reason,
        message: message,
        clearMessage: message == null,
        grouping: false,
        clearEta: true,
      ),
    );
  }

  Future<void> _run(
    bool enumerate, {
    Set<String>? albumIds,
    required bool repairCharacters,
    bool resumeRepairs = true,
  }) async {
    final api = _api();
    if (api == null) {
      await _pause(PauseReason.notPaired);
      return;
    }
    final prefs = await _settings.load();
    if (_pauseRequested) {
      await _pause(PauseReason.user);
      return;
    }
    final selectedAlbums = albumIds ?? prefs.albumIds.toSet();
    if (enumerate) await _settings.setScanScopeAlbumIds(selectedAlbums);
    final requestedScope = enumerate
        ? prefs.mediaScope
        : prefs.activeMediaScope;
    _emit(
      ScanProgress(
        phase: ScanPhase.preparing,
        mediaType: requestedScope?.type ?? ScanMediaType.photos,
      ),
    );
    final caps = await api.capabilities();
    _canDetectCharacters = caps.engines.characterDetection;
    _canRepairCharacters = caps.engines.characterLibraryRepair;
    final repair = _repo.characterRepair;
    final rescan = _repo.identityRescan;
    if (!resumeRepairs) {
      await repair.setSessionActive(false);
      await rescan.endSession();
    }
    final resumeIdentityRepair =
        !enumerate && !repairCharacters && resumeRepairs;
    final existingRepair =
        await rescan.personId() != null || await rescan.libraryActive();
    final refresh =
        resumeIdentityRepair &&
            !existingRepair &&
            !await repair.sessionActive() &&
            await _repo.faceRefresh.requested()
        ? _repo.faceRefresh
        : null;
    final facesOnly = refresh != null;
    if (facesOnly && !caps.engines.faceOnlyScan) {
      await _pause(PauseReason.error, _faceRefreshNeedsPc);
      return;
    }
    if (resumeIdentityRepair &&
        !facesOnly &&
        !existingRepair &&
        await rescan.hasQueued()) {
      if (!_canRepairCharacters) {
        await _pause(
          PauseReason.error,
          'Update the PC server and check its face and character models to rescan and repair identities.',
        );
        return;
      }
      await rescan.activateNext();
      if (await rescan.personId() == null && !await rescan.libraryActive()) {
        // All waiting identities were deleted. This was a scoped repair request,
        // so it must not fall through into unrelated library work.
        await _settings.setScanActive(false);
        _emit(const ScanProgress(phase: ScanPhase.completed));
        return;
      }
    }
    final rescanPersonId = resumeIdentityRepair
        ? await rescan.personId()
        : null;
    final libraryRescan = resumeIdentityRepair && await rescan.libraryActive();
    final rescanOnly = rescanPersonId != null || libraryRescan;
    final repairOnly =
        !rescanOnly &&
        (repairCharacters || (!enumerate && await repair.sessionActive()));
    final mediaScope = enumerate && !repairCharacters
        ? prefs.mediaScope
        : prefs.activeMediaScope;
    final mediaType = facesOnly || repairOnly || rescanOnly
        ? ScanMediaType.all
        : mediaScope?.type ?? ScanMediaType.photos;
    final cleanRescanActive = await CleanRescanService.isActive(_store.db);
    final runTitle = cleanRescanActive
        ? 'Clean rescan'
        : facesOnly
        ? 'Refreshing faces'
        : libraryRescan
        ? 'Rescanning library'
        : rescanPersonId != null
        ? 'Rescanning identity'
        : repairOnly
        ? 'Repairing characters'
        : mediaType == ScanMediaType.videos
        ? 'Scanning videos'
        : _title;
    _emit(
      _progress.copyWith(
        phase: ScanPhase.preparing,
        activityTitle: runTitle,
      ),
    );
    if ((repairOnly || rescanOnly) && !_canRepairCharacters) {
      await _pause(
        PauseReason.error,
        'Update the PC server and check its face and character models to rescan and repair identities.',
      );
      return;
    }
    if (enumerate && !repairCharacters) {
      await repair.setSessionActive(false);
      await rescan.endSession();
    }
    _canDetectSensitive = caps.engines.sensitiveDetection;
    _canEmbedBodies = caps.engines.bodyEmbeddings;
    _canGlintV2 = caps.engines.faceGlintV2;
    final characterAlbums = prefs.characterAlbumIds.toSet().intersection(
      selectedAlbums,
    );
    if (!facesOnly &&
        !rescanOnly &&
        characterAlbums.isNotEmpty &&
        !_canDetectCharacters) {
      await _pause(
        PauseReason.error,
        'Character detection is unavailable. Update the PC server and check its body models.',
      );
      return;
    }

    if (!await _media.requestAccess()) {
      await _pause(PauseReason.noAccess);
      return;
    }
    if (!_keepAliveOn) {
      await _keepAlive.startWithCancel(
        title: runTitle,
        text: _describe(_progress),
        onCancel: () => unawaited(cancel()),
      );
      _keepAliveOn = true;
    } else {
      await _keepAlive.startWithCancel(
        title: runTitle,
        text: _describe(_progress),
        onCancel: () => unawaited(cancel()),
      );
    }
    if (refresh != null && await refresh.needsScope()) {
      // Include stored media even if it no longer belongs to the selected
      // albums, and register unread new files from the current sources.
      final illustrated = <String>{};
      if (characterAlbums.isNotEmpty) {
        await for (final page in _media.photos(characterAlbums)) {
          illustrated.addAll(page.map((asset) => asset.id));
          if (_pauseRequested) break;
        }
      }
      if (selectedAlbums.isNotEmpty && !_pauseRequested) {
        await for (final page in _media.photos(selectedAlbums)) {
          await _repo.ensureBrowsableAssets([
            for (final asset in page)
              asset.withIllustrated(illustrated.contains(asset.id)),
          ]);
          if (_pauseRequested) break;
        }
      }
      if (_pauseRequested) {
        await _pause(PauseReason.user);
        return;
      }
      await refresh.activate();
    }
    if (enumerate) {
      if (selectedAlbums.isEmpty) {
        await _pause(PauseReason.noAlbums);
        return;
      }
      if (!repairCharacters) {
        await _settings.setActiveMediaScope(
          prefs.mediaScope.filtersMedia ? prefs.mediaScope : null,
        );
      }
      await _repo.resetScanning();
      await _repo.skipPending();
      // Only files in albums marked anime/cartoon are scanned for characters; a file
      // can also appear in "All media", so the marked albums are listed first.
      final illustrated = <String>{};
      if (characterAlbums.isNotEmpty) {
        await for (final page in _media.photos(characterAlbums)) {
          illustrated.addAll([for (final asset in page) asset.id]);
        }
      }
      var found = const SyncResult();
      await for (final page in _media.photos(selectedAlbums)) {
        found += await _repo.syncAssets([
          for (final asset in page)
            if ((mediaScope ?? prefs.mediaScope).includes(
              asset.kind,
              asset.durationMs,
            ))
              asset.withIllustrated(illustrated.contains(asset.id)),
        ]);
        _emit(
          ScanProgress(
            phase: ScanPhase.preparing,
            mediaType: mediaType,
            found: found.queued + found.unchanged,
            total: found.queued,
          ),
        );
        if (_pauseRequested) break;
      }
      if (_pauseRequested) {
        await _pause(PauseReason.user);
        return;
      }
    }
    if (repairCharacters) {
      await rescan.endSession();
      await repair.enqueue();
      await repair.setSessionActive(true);
    }
    if (rescanOnly) await rescan.retryIncomplete();
    await refresh?.retryFailed();
    final int initialTotal;
    final int alreadyDone;
    if (refresh == null) {
      await _repo.resetScanning();
      final counts = await _repo.scanCounts(
        characterRepairOnly: repairOnly,
        identityRescanOnly: rescanOnly,
        scope: mediaScope,
      );
      alreadyDone = libraryRescan ? await rescan.libraryCompletedCount() : 0;
      initialTotal = alreadyDone + counts.remaining;
    } else {
      final counts = await refresh.counts();
      alreadyDone = counts.done;
      initialTotal = counts.total;
    }

    var modelId = prefs.modelId;
    final started = _clock();
    var done = alreadyDone,
        failed = 0,
        facesFound = 0,
        linked = 0,
        bodies = 0,
        characters = 0;
    var sinceGroupingPhotos = 0, sinceGroupingFaces = 0;
    final durations = Queue<double>();
    MediaRow? current;
    Uint8List? previewBytes;
    int? previewTimestampMs;
    VideoScanProgress? videoProgress;
    var total = initialTotal;
    int? refreshedThrough;
    var knownActions = _libraryActionVersion;

    Future<void> drainActions() async {
      await _drainLibraryActions();
      if (knownActions != _libraryActionVersion) {
        // Redetect can finish an item still pending in this scan. Keep the
        // progress denominator consistent with the queue after foreground work.
        if (refresh != null) {
          total = (await refresh.counts()).total;
        } else {
          final remaining = await _repo.scanCounts(
            characterRepairOnly: repairOnly,
            identityRescanOnly: rescanOnly,
            scope: mediaScope,
          );
          total = done + failed + remaining.remaining;
        }
        knownActions = _libraryActionVersion;
      }
    }

    void prepareNextPhoto() {
      _preparedPhoto = () async {
        try {
          final next = refresh != null
              ? await refresh.next(afterId: refreshedThrough)
              : await _repo.nextPending(
                  characterRepairOnly: repairOnly,
                  identityRescanOnly: rescanOnly,
                  scope: mediaScope,
                );
          if (next == null || next.kind != 'photo' || _pauseRequested) {
            return null;
          }
          final bytes = await _media
              .downscaledJpeg(
                next.assetId,
                width: next.width ?? 0,
                height: next.height ?? 0,
                maxSide: prefs.maxSide,
              )
              .timeout(_readTimeout);
          return (next.assetId, bytes);
        } catch (_) {
          return null;
        }
      }();
    }

    ScanProgress snapshot({
      ScanPhase phase = ScanPhase.running,
      String? message,
    }) {
      Duration? eta;
      if (durations.isNotEmpty) {
        final avg = durations.reduce((a, b) => a + b) / durations.length;
        eta = Duration(
          seconds: (avg * (total - done - failed).clamp(0, 1 << 30)).round(),
        );
      }
      return ScanProgress(
        pausing: _pauseRequested,
        activityTitle: runTitle,
        phase: phase,
        mediaType: mediaType,
        repairingLibrary: libraryRescan,
        refreshingFaces: facesOnly,
        message:
            message ??
            (videoProgress == null
                ? null
                : _describeVideo(
                    videoProgress!.stage.name,
                    videoProgress!.fraction ?? 0,
                  )),
        total: total < done + failed + (current == null ? 0 : 1)
            ? done + failed + (current == null ? 0 : 1)
            : total,
        done: done,
        failed: failed,
        facesFound: facesFound,
        facesLinked: linked,
        bodiesFound: bodies,
        charactersFound: characters,
        eta: eta,
        startedAt: started,
        currentAssetId: current?.assetId,
        currentKind: current?.kind,
        previewBytes: previewBytes,
        previewTimestampMs: previewTimestampMs,
        video: videoProgress,
      );
    }

    await _settings.setScanActive(true);
    _emit(snapshot());

    Future<void> notify() async {
      final now = _clock();
      if (now.difference(_lastNotification) < const Duration(seconds: 2)) {
        return;
      }
      _lastNotification = now;
      await _keepAlive.update(_describe(_progress));
    }

    Future<bool> groupNow({bool incremental = false}) async {
      await drainActions();
      // Reconcile the library only after all scoped media has fresh evidence.
      if (libraryRescan && await rescan.hasPending()) return false;
      if (_pauseRequested) return false;
      if (_api() == null) return false;
      String? pendingFeedbackRev;
      if (!incremental) {
        final revRow = await _store.db
            .customSelect(
              'SELECT value FROM settings WHERE key = ?',
              variables: [Variable.withString(PeopleRepository.feedbackRevisionKey)],
              readsFrom: {_store.db.settings},
            )
            .getSingleOrNull();
        pendingFeedbackRev = revRow?.read<String>('value');
      }
      _emit(_progress.copyWith(grouping: true, clearMessage: true));
      final cancel = GroupingCancelToken();
      unawaited(
        _pauseSignal.future.then((_) {
          if (!cancel.isCancelled) cancel.cancel('Scan paused');
        }),
      );
      void reportGrouping(GroupingProgress p) {
        if (_pauseRequested || cancel.isCancelled) return;
        _emit(_progress.copyWith(grouping: true, message: p.describe()));
        unawaited(notify());
      }
      var succeeded = false;
      String? errorMessage;
      try {
        final result = await _orPause(
          libraryRescan
              ? _grouping.repairLibrary(
                  onProgress: reportGrouping,
                  cancel: cancel,
                )
              : _grouping.run(
                  incremental: incremental,
                  repairExisting: rescanOnly && !incremental,
                  repairPersonId: incremental ? null : rescanPersonId,
                  onProgress: reportGrouping,
                  cancel: cancel,
                ),
        );
        succeeded = !_pauseRequested && result != null && !result.skipped;
        if (succeeded && pendingFeedbackRev != null) {
          await _store.db.customUpdate(
            'DELETE FROM settings WHERE key = ? AND value = ?',
            variables: [
              Variable.withString(PeopleRepository.feedbackRevisionKey),
              Variable.withString(pendingFeedbackRev),
            ],
            updates: {_store.db.settings},
          );
        }
      } on GroupingCancelledException {
        succeeded = false;
      } on ApiException catch (e) {
        // grouping is repeatable at any time (Review has a "Sort now" button): never fail the scan for it
        if (!e.isCancelled) {
          errorMessage = e.message;
        }
      } on Exception catch (e) {
        // same for anything else (a locked database, a dropped socket): the scan must still finish
        errorMessage = '$e';
      } finally {
        _emit(
          _progress.copyWith(
            grouping: false,
            message: errorMessage,
            clearMessage: errorMessage == null,
          ),
        );
      }
      sinceGroupingPhotos = 0;
      sinceGroupingFaces = 0;
      return succeeded;
    }

    while (true) {
      await drainActions();
      if (_pauseRequested) {
        // Pause stops now. Grouping is repeatable (the end of the scan, Sort now) and used to be awaited
        // here, so Pause waited for a whole grouping round - network, maths and all.
        await _pause(PauseReason.user);
        return;
      }
      final prepared = await _orPause<(String, Uint8List?)?>(
        _preparedPhoto ?? Future<(String, Uint8List?)?>.value(),
      );
      _preparedPhoto = null;
      if (_pauseRequested) {
        await _pause(PauseReason.user);
        return;
      }
      final row = refresh != null
          ? await refresh.next(afterId: refreshedThrough)
          : await _repo.claimNext(
              characterRepairOnly: repairOnly,
              identityRescanOnly: rescanOnly,
              scope: mediaScope,
            );
      if (row == null) break;
      refreshedThrough = row.id;
      current = row;
      previewBytes = null;
      previewTimestampMs = null;
      videoProgress = null;
      _emit(snapshot());
      final watch = Stopwatch()..start();

      final result = await _scanOne(
        row,
        api: api,
        faceRefresh: refresh,
        prefs: prefs,
        modelId: modelId,
        snapshot: snapshot,
        preparedPhoto: prepared?.$1 == row.assetId ? prepared?.$2 : null,
        prepareNextPhoto: prepareNextPhoto,
        preview: (bytes, timestamp) {
          previewBytes = bytes;
          previewTimestampMs = timestamp;
          _emit(snapshot());
        },
        onVideoProgress: (progress) {
          videoProgress = progress;
          _emit(
            snapshot(
              message: _describeVideo(
                progress.stage.name,
                progress.fraction ?? 0,
              ),
            ),
          );
          unawaited(notify());
        },
      );
      if (row.kind == 'video') {
        // On Android 10+ opening a video copies the whole file into the app cache.
        await _preparedPhoto;
        await _media.clearCache();
      }
      switch (result) {
        case _Paused():
          return;
        case _Failed():
          failed++;
        case _Scanned(:final outcome, :final model):
          modelId = model;
          if (row.kind == 'video' &&
              ((refresh != null && !await refresh.finished(row.id)) ||
                  (libraryRescan && await rescan.pending(row.id)))) {
            // A video can import some frames and still need a retry.
            failed++;
          } else {
            done++;
          }
          facesFound += outcome.newFaces;
          linked += outcome.linkedFaces;
          bodies += outcome.newBodies;
          characters += outcome.newCharacters;
          sinceGroupingFaces += outcome.newFaces;
      }
      sinceGroupingPhotos++;
      current = null;
      previewBytes = null;
      previewTimestampMs = null;
      videoProgress = null;
      durations.addLast(watch.elapsedMilliseconds / 1000.0);
      if (durations.length > 15) durations.removeFirst();
      _emit(snapshot());
      await notify();
      if ((done - alreadyDone + failed) % _policy.cacheClearEvery == 0) {
        await _preparedPhoto;
        await _media.clearCache();
      }

      if (!facesOnly &&
          !libraryRescan &&
          (sinceGroupingFaces >= groupEveryNewFaces ||
              sinceGroupingPhotos >= groupEveryPhotos) &&
          !await CleanRescanService.isActive(_store.db)) {
        await groupNow(incremental: true);
        _emit(snapshot());
      }
    }

    final grouped = !facesOnly && await groupNow();
    await drainActions();
    if (_pauseRequested) {
      await _pause(PauseReason.user);
      return;
    }
    if (!facesOnly &&
        !repairOnly &&
        !rescanOnly &&
        grouped &&
        await CleanRescanService.isActive(_store.db)) {
      final remaining = (await _store.db
              .customSelect(
                "SELECT COUNT(*) AS n FROM media WHERE ai_origin IS NULL "
                "AND scan_status IN ('pending', 'scanning', 'failed')",
                readsFrom: {_store.db.media},
              )
              .getSingle())
          .read<int>('n');
      if (remaining == 0) {
        try {
          await _grouping.rebuild();
          await CleanRescanService.complete(_store.db, _store.files);
        } catch (_) {
          // Keep clean_rescan.active intact so the next pass can finish cleanly.
        }
      }
    }
    await _media.clearCache();
    if (!facesOnly && !repairOnly && !rescanOnly) {
      await _store.flushOrganization(shouldStop: () => _pauseRequested);
    }
    try {
      if (!facesOnly) await _afterRun?.call();
    } catch (_) {
      // housekeeping only (thumbnail trim): never fails a finished scan
    }
    if (repairOnly) await repair.setSessionActive(false);
    if (rescanOnly) {
      if (!grouped || await rescan.hasPending()) {
        await _pause(
          PauseReason.error,
          _progress.message ??
              'Some re-scan work could not finish. Resume to retry and continue the saved queue.',
        );
        return;
      }
      if (libraryRescan) {
        await rescan.endLibrary();
      } else {
        await rescan.endSession();
      }
    }
    if (refresh != null) {
      final counts = await refresh.counts();
      if (counts.done < counts.total) {
        await _pause(
          PauseReason.error,
          'Some files could not be checked. Resume to retry those files.',
        );
        return;
      }
      await refresh.end();
    }
    await _settings.setScanActive(
      await rescan.hasQueued() ||
          await rescan.libraryActive() ||
          await _repo.faceRefresh.requested(),
    );
    if (!facesOnly &&
        !repairOnly &&
        !rescanOnly &&
        mediaScope?.filtersMedia == true) {
      await _settings.setActiveMediaScope(null);
    }
    _emit(
      snapshot(
        phase: ScanPhase.completed,
      ).copyWith(grouping: false, clearEta: true),
    );
  }

  Future<_Result> _scanOne(
    MediaRow row, {
    required MobileApi api,
    FaceRefresh? faceRefresh,
    required SettingsSnapshot prefs,
    required String? modelId,
    required ScanProgress Function({ScanPhase phase, String? message}) snapshot,
    required void Function(Uint8List bytes, int? timestampMs) preview,
    required void Function(VideoScanProgress progress) onVideoProgress,
    Uint8List? preparedPhoto,
    required void Function() prepareNextPhoto,
  }) async {
    final facesOnly = faceRefresh != null;
    Future<_Result> stop(PauseReason reason, [String? message]) async {
      if (!facesOnly) await _repo.requeue(row.id);
      await _pause(reason, message);
      return const _Paused();
    }

    Future<_Result> fail(String message) async {
      if (faceRefresh != null) {
        await faceRefresh.fail(row.id);
      } else {
        await _repo.markFailed(row.id, message);
      }
      return const _Failed();
    }

    final repairing =
        !facesOnly &&
        (await _repo.characterRepair.pending(row.id) ||
            await _repo.identityRescan.pending(row.id));
    if (repairing && !_canRepairCharacters) {
      return stop(
        PauseReason.error,
        'Restart the updated PC server to continue character repair.',
      );
    }
    Uint8List? bytes;
    try {
      if (row.kind == 'video') {
        final thumb = await _media.thumbnail(
          row.assetId,
          width: row.width ?? 0,
          height: row.height ?? 0,
          size: 480,
        );
        if (thumb != null) preview(thumb, null);
      } else {
        bytes =
            preparedPhoto ??
            await _orPause<Uint8List?>(
              _media
                  .downscaledJpeg(
                    row.assetId,
                    width: row.width ?? 0,
                    height: row.height ?? 0,
                    maxSide: prefs.maxSide,
                  )
                  .timeout(_readTimeout),
            );
        if (bytes != null) preview(bytes, null);
      }
    } catch (_) {
      // A missing/corrupt/hanging file must not pause every remaining item in the queue.
    }
    if (_pauseRequested) return stop(PauseReason.user);
    if (bytes == null && row.kind != 'video') {
      return fail(
        'The photo could not be read (it was deleted or is not a supported format).',
      );
    }

    // Read before the next photo is prepared: nothing may wait between that and the upload.
    final corrections = await _repo.kindCorrections(row.assetId);
    prepareNextPhoto();
    var busy = 0, offline = 0, serverErrors = 0;
    while (true) {
      try {
        if (row.kind == 'video') {
          final scanner = _videoScan;
          final media = _media;
          if (scanner == null ||
              api is! VideoApi ||
              media is! VideoMediaLibrary) {
            return await fail(
              'Video scanning is unavailable. Update the phone app and PC server.',
            );
          }
          final outcome = await scanner.run(
            row,
            api: api as VideoApi,
            library: media as VideoMediaLibrary,
            prefs: prefs,
            paused: () => _pauseRequested,
            report: (_, _) {},
            onProgress: onVideoProgress,
            onPreview: preview,
            characterScan: repairing || row.illustrated || _canDetectCharacters,
            repairCharacters: repairing,
            sensitiveScan: !facesOnly && _canDetectSensitive,
            facesOnly: facesOnly,
            glintV2: _canGlintV2,
          );
          return _Scanned(
            outcome,
            (await _settings.load()).modelId ?? modelId ?? 'buffalo_l@1',
          );
        }
        final isCharScan =
            facesOnly || repairing || row.illustrated || _canDetectCharacters;
        final response = await _orPause(
          api.analyzeImage(
            bytes!,
            options: AnalyzeOptions(
              detectBodies: !facesOnly && (prefs.scanBodies || repairing),
              detectCharacters: isCharScan,
              facesOnly: facesOnly,
              returnOutlines: !facesOnly,
              minQuality: prefs.qualityGate,
              modelId: modelId,
              facelessCharacters: row.illustrated,
              forceKind: corrections.forceKind,
              kindOverrides: corrections.dtos(),
              // drawn figures get the same regions and body vectors people get
              returnSensitive: !facesOnly && _canDetectSensitive,
              returnBodyEmbeddings: !facesOnly && _canEmbedBodies,
              returnGlintEmbedding: _canGlintV2,
            ),
          ),
        );
        if (response == null) return await stop(PauseReason.user);
        // Illustrated files only carry face vectors when a real face was found.
        final faceModel = !isCharScan || response.faces.isNotEmpty;
        if (faceModel && modelId != null && response.modelId != modelId) {
          return await stop(PauseReason.modelMismatch, response.modelId);
        }
        if (faceModel && modelId == null) {
          await _settings.setModelId(response.modelId);
        }
        final media = await _repo.mediaById(row.id);
        if (media == null) {
          return const _Failed(); // deleted from the library while it was being analysed
        }
        final outcome = await _store.store(
          media,
          response,
          repairCharacters: repairing,
          facesOnly: facesOnly,
        );
        return _Scanned(
          outcome,
          facesOnly && !faceModel
              ? modelId ?? response.modelId
              : response.modelId,
        );
      } on VideoScanPaused {
        return stop(PauseReason.user);
      } on ApiException catch (e) {
        if (e.code == 'engine_unavailable' && !e.retryable) {
          return stop(PauseReason.error, e.message);
        }
        if (e.isGpuBusy || e.isResourcePressure) {
          busy++;
          if (busy > _policy.busyRetries) {
            return stop(
              PauseReason.pcBusy,
              e.isResourcePressure ? e.message : null,
            );
          }
          _emit(snapshot(phase: ScanPhase.waiting, message: e.message));
          if (!await _sleep(e.retryAfter ?? _policy.defaultBusyWait)) {
            return stop(PauseReason.user);
          }
          _emit(snapshot());
          continue;
        }
        if (e.isOffline) {
          offline++;
          if (offline > _policy.offlineRetries) {
            return stop(PauseReason.offline, e.message);
          }
          _emit(snapshot(phase: ScanPhase.waiting, message: e.message));
          final backoffSeconds = (3 * (1 << (offline - 1))).clamp(3, 30);
          if (!await _sleep(Duration(seconds: backoffSeconds))) {
            return stop(PauseReason.user);
          }
          _emit(snapshot());
          continue;
        }
        if (e.isUnauthorized || e.code == ApiException.certificateCode) {
          return stop(PauseReason.revoked, e.message);
        }
        if (e.code == 'model_mismatch') {
          return stop(PauseReason.modelMismatch, e.message);
        }
        if (e.retryable && serverErrors < _policy.serverErrorRetries) {
          serverErrors++;
          if (!await _sleep(const Duration(seconds: 2))) {
            return stop(PauseReason.user);
          }
          continue;
        }
        return fail(e.message);
      }
    }
  }

  /// Waits `total`, in short slices so a pause request is noticed. False = the user paused meanwhile.
  Future<bool> _sleep(Duration total) async {
    var left = total;
    const slice = Duration(seconds: 1);
    while (left > Duration.zero) {
      if (_pauseRequested) return false;
      final step = left < slice ? left : slice;
      await _delay(step);
      left -= step;
    }
    return !_pauseRequested;
  }
}

abstract class _LibraryAction {
  String? get waitingMessage;
  Future<void> execute();
}

class _PendingLibraryAction<T> implements _LibraryAction {
  _PendingLibraryAction(this.work, {this.waitingMessage});
  @override
  final String? waitingMessage;
  final Future<T> Function() work;
  final result = Completer<T>();

  @override
  Future<void> execute() async {
    try {
      result.complete(await work());
    } catch (error, stack) {
      result.completeError(error, stack);
    }
  }
}

sealed class _Result {
  const _Result();
}

class _Paused extends _Result {
  const _Paused();
}

class _Failed extends _Result {
  const _Failed();
}

class _Scanned extends _Result {
  const _Scanned(this.outcome, this.model);
  final StoreOutcome outcome;
  final String model;
}
