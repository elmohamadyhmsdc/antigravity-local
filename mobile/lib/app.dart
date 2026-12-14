import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/router.dart';
import 'core/theme.dart';
import 'l10n/app_localizations.dart';
import 'library_providers.dart';
import 'providers.dart';
import 'studio_providers.dart';
import 'features/privacy/app_lock.dart';
import 'ui/activity/activity_pill_host.dart';
import 'data/api/api_exception.dart';
import 'data/api/mobile_api.dart';
import 'data/platform/background_execution.dart';
import 'data/platform/lan_network.dart';
import 'data/repositories/people_repository.dart';
import 'domain/grouping/grouping_runner.dart';
import 'domain/grouping/library_update_state.dart';
import 'domain/scan/clean_rescan_service.dart';
import 'domain/scan/scan_state.dart';
import 'package:drift/drift.dart' show BooleanExpressionOperators;

/// Where the app opens (null = Gallery, including before pairing). Tests can open a link.
final initialLocationProvider = Provider<String?>((ref) => null);

/// Tracks active PopupRoutes to gate interactions like the activity pill.
final popupObserverProvider = Provider<AppPopupObserver>(
  (ref) => AppPopupObserver(),
);

/// The router follows the session: pairing moves on to the permissions screen, forgetting the
/// PC leaves local Gallery and saved library content available.
final routerProvider = Provider<GoRouter>((ref) {
  final paired = ValueNotifier<bool>(ref.read(sessionProvider) != null);
  ref.listen(sessionProvider, (_, next) => paired.value = next != null);
  final popupObserver = ref.watch(popupObserverProvider);
  final router = createRouter(
    isPaired: () => paired.value,
    refresh: paired,
    initialLocation: ref.read(initialLocationProvider),
    observers: [popupObserver],
  );
  ref.onDispose(() {
    router.dispose();
    paired.dispose();
  });
  return router;
});

/// Whether a scan that was running when the app died resumes by itself at start-up (tests turn it off).
final autoResumeScanProvider = Provider<bool>((ref) => true);

class App extends ConsumerStatefulWidget {
  const App({super.key});

  @override
  ConsumerState<App> createState() => _AppState();
}

class _AppState extends ConsumerState<App> with WidgetsBindingObserver {
  static const _feedbackBackoff = [
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  Timer? _feedbackTimer;
  Timer? _feedbackTicker;
  GroupingCancelToken? _feedbackCancel;
  bool _sortingFeedback = false;
  DateTime? _retryAfter;
  int _feedbackFailures = 0;
  String? _failedFeedbackRevision;
  String? _cancelledFeedbackRevision;

  void _scheduleFeedback() {
    _feedbackTimer?.cancel();
    final revision = ref.read(groupingFeedbackProvider).value;
    if (_sortingFeedback ||
        revision == null ||
        ref.read(serverStatusProvider).value is! ServerReady) {
      return;
    }
    // Defer background confirmation grouping while a scan or PC queue task is active.
    if (ref.read(scanEngineProvider).isRunning ||
        ref.read(pcTaskQueueProvider).state.isRunning) {
      return;
    }
    if (_cancelledFeedbackRevision != null &&
        _cancelledFeedbackRevision != revision) {
      _cancelledFeedbackRevision = null;
    }
    if (_cancelledFeedbackRevision == revision) {
      return;
    }
    if (_failedFeedbackRevision != null && _failedFeedbackRevision != revision) {
      _feedbackFailures = 0;
      _failedFeedbackRevision = null;
      _retryAfter = null;
    }
    if (_feedbackFailures >= _feedbackBackoff.length) {
      return;
    }
    final retry = _retryAfter?.difference(DateTime.now()) ?? Duration.zero;
    _feedbackTimer = Timer(
      retry > const Duration(seconds: 3) ? retry : const Duration(seconds: 3),
      _sortFeedback,
    );
  }

  Future<void> _sortFeedback() async {
    final revision = ref.read(groupingFeedbackProvider).value;
    if (revision == null ||
        _sortingFeedback ||
        _cancelledFeedbackRevision == revision ||
        ref.read(serverStatusProvider).value is! ServerReady) {
      return;
    }
    if (ref.read(scanEngineProvider).isRunning ||
        ref.read(pcTaskQueueProvider).state.isRunning) {
      return;
    }
    final db = ref.read(databaseProvider);
    if (await CleanRescanService.isActive(db)) return;
    final rescan = ref.read(libraryRepositoryProvider).identityRescan;
    if (await rescan.libraryActive() ||
        await rescan.hasQueued() ||
        await rescan.personId() != null) {
      return;
    }
    if (!mounted ||
        _sortingFeedback ||
        ref.read(scanEngineProvider).isRunning ||
        ref.read(pcTaskQueueProvider).state.isRunning) {
      return;
    }
    _sortingFeedback = true;
    final keepAlive = ref.read(feedbackKeepAliveProvider);
    final updateNotifier = ref.read(libraryUpdateProvider.notifier);
    final cancel = _feedbackCancel = GroupingCancelToken();
    var keepAliveStarted = false;
    final startedAt = DateTime.now();
    var currentProgress = GroupingProgress(
      collection: 'person',
      stage: GroupingStage.waiting,
      step: 0,
      totalSteps: 10,
      startedAt: startedAt,
    );
    final watch = Stopwatch()..start();

    void updateNotification(String text) {
      if (!keepAliveStarted) return;
      unawaited(keepAlive.update(text).catchError((Object _) {}));
    }

    try {
      updateNotifier.start(
        currentProgress,
        onCancel: () {
          _cancelledFeedbackRevision = revision;
          cancel.cancel('Cancelled by user');
          updateNotification('Stopping library update…');
        },
        onPreempt: () {
          cancel.cancel('Preempted by scan or queued task');
          updateNotification('Pausing library update…');
        },
      );
      try {
        await keepAlive.startWithCancel(
          title: 'Updating library',
          text: currentProgress.describe(now: startedAt),
          onCancel: () =>
              ref.read(libraryUpdateProvider.notifier).cancelByUser(),
        );
        keepAliveStarted = true;
      } catch (_) {}
      _feedbackTicker?.cancel();
      _feedbackTicker = Timer.periodic(const Duration(seconds: 5), (_) {
        if (!mounted || cancel.isCancelled) return;
        final now = DateTime.now();
        updateNotifier.tick(now);
        updateNotification(currentProgress.describe(now: now));
      });
      cancel.throwIfCancelled();
      final settings = await ref.read(appSettingsProvider).load();
      final reviewRepo = ref.read(reviewRepositoryProvider);
      final before = await reviewRepo.counts(
        focusMode: settings.peopleFocusMode,
        focusMinFaces: settings.focusMinFaces,
      );
      cancel.throwIfCancelled();
      final grouping = ref.read(groupingRunnerProvider);
      final result = await ref
          .read(scanEngineProvider)
          .runLibraryAction(
            () => grouping.run(
              onProgress: (p) {
                currentProgress = p;
                if (!mounted || cancel.isCancelled) return;
                final now = DateTime.now();
                updateNotifier.update(p, now: now);
                updateNotification(p.describe(now: now));
              },
              cancel: cancel,
            ),
            waitingMessage: 'Updating library…',
          );
      if (!result.skipped) {
        await (db.delete(db.settings)..where(
              (s) =>
                  s.key.equals(PeopleRepository.feedbackRevisionKey) &
                  s.value.equals(revision),
            ))
            .go();
        final after = await reviewRepo.counts(
          focusMode: settings.peopleFocusMode,
          focusMinFaces: settings.focusMinFaces,
        );
        final reduced = before.total > after.total
            ? before.total - after.total
            : 0;
        final notice = GroupingCascadeNotice(
          assigned: result.assigned,
          newPeople: result.newPeople,
          peopleMerged: result.peopleMerged,
          bodiesLinked: result.bodiesLinked,
          reviewReduced: reduced,
          timestamp: DateTime.now(),
        );
        if (mounted && notice.hasActivity) {
          ref.read(groupingCascadeNoticeProvider.notifier).publish(notice);
        }
      }
      _feedbackFailures = 0;
      _failedFeedbackRevision = null;
      _retryAfter = null;
    } on GroupingCancelledException {
      debugPrint(
        'Grouping after confirmation stopped after ${watch.elapsed.inSeconds}s.',
      );
    } catch (error) {
      if (error is ApiException && error.isCancelled) {
        debugPrint(
          'Grouping after confirmation stopped after ${watch.elapsed.inSeconds}s.',
        );
      } else {
        final elapsed = watch.elapsed.inSeconds;
        if (error is ApiException) {
          debugPrint(
            'Grouping after confirmation failed after ${elapsed}s '
            '(ApiException status=${error.statusCode} code=${error.code} '
            'retryable=${error.retryable}): ${error.message}',
          );
        } else {
          debugPrint(
            'Grouping after confirmation failed after ${elapsed}s '
            '(${error.runtimeType}).',
          );
        }
        _failedFeedbackRevision = revision;
        if (error is ApiException && !error.retryable) {
          _feedbackFailures = _feedbackBackoff.length;
          _retryAfter = null;
        } else {
          _feedbackFailures++;
          if (_feedbackFailures < _feedbackBackoff.length) {
            _retryAfter = DateTime.now().add(
              _feedbackBackoff[_feedbackFailures - 1],
            );
          } else {
            _retryAfter = null;
            debugPrint(
              'Grouping after confirmation paused after $_feedbackFailures '
              'consecutive failures; will retry on reconnect or next confirmation.',
            );
          }
        }
      }
    } finally {
      _feedbackTicker?.cancel();
      _feedbackTicker = null;
      if (identical(_feedbackCancel, cancel)) {
        _feedbackCancel = null;
      }
      if (mounted) {
        updateNotifier.finish();
      }
      if (keepAliveStarted) {
        try {
          await keepAlive.stop();
        } catch (_) {}
      }
      _sortingFeedback = false;
      if (mounted) _scheduleFeedback();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(
      ref.read(externalBackupEngineProvider).recoverInterrupted().then(
        (_) {}, onError: (Object error, StackTrace stack) {
          debugPrint('External backup recovery failed: $error');
        },
      ),
    );
    if (ref.read(autoResumeScanProvider)) {
      // anime/cartoon faces older scans put in People; a failure leaves them for the next start
      unawaited(
        ref
            .read(drawnFaceSweepProvider)
            .runOnce()
            .then((_) {}, onError: (_) {}),
      );
      // a scan is persistent: if the app was killed mid-scan, carry on where it stopped
      Future<void>.microtask(() {
        if (!mounted) return;
        // Resume any pending background folder moves from prior confirm/link/merge actions.
        unawaited(
          ref
              .read(backgroundFolderSyncQueueProvider)
              .resumeIfPending()
              .then((_) {}, onError: (_) {}),
        );
        if (ref.read(sessionProvider) != null) {
          ref.read(scanEngineProvider).resumeIfInterrupted();
          ref.read(jobTrackerProvider).start();
        }
        _scheduleFeedback();
      });
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    _feedbackTicker?.cancel();
    _feedbackCancel?.cancel('App disposed');
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _refreshConnection() {
    invalidateLanInterfaceCache();
    final api = ref.read(mobileApiProvider);
    if (api is HttpMobileApi) api.resetTransport();
    ref.read(serverStatusTriggerProvider).trigger();
    ref.invalidate(backgroundStatusProvider);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ref.read(autoResumeScanProvider)) {
      _refreshConnection();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(autoResumeScanProvider)) {
      ref.listen(groupingFeedbackProvider, (_, _) => _scheduleFeedback());
      ref.listen(scanProgressProvider, (previous, next) {
        if (previous?.value?.isActive == true && next.value?.isActive != true) {
          _scheduleFeedback();
        }
      });
      ref.listen(pcTaskQueueStateProvider, (previous, next) {
        if (previous?.value?.isRunning == true &&
            next.value?.isRunning != true) {
          _scheduleFeedback();
        }
      });
      ref.listen(lanSignatureProvider, (previous, next) {
        if (previous?.hasValue == true &&
            next.hasValue &&
            previous!.value != next.value) {
          _refreshConnection();
        }
      });
      ref.listen(serverStatusProvider, (previous, next) {
        final wasReady = previous?.value is ServerReady;
        final isReady = next.value is ServerReady;
        if (wasReady != isReady) {
          if (isReady) {
            _feedbackFailures = 0;
            _retryAfter = null;
          }
          _scheduleFeedback();
        }
        if (next.value is ServerReady || next.value is ServerBusy) {
          ref.read(scanEngineProvider).resumeAfterConnectionRestored();
        }
      });
    }
    ref.listen(sessionProvider, (previous, next) {
      if (next != null &&
          ref.read(autoResumeScanProvider) &&
          (previous == null ||
              previous.serverId != next.serverId ||
              previous.token != next.token)) {
        ref.read(jobTrackerProvider).start();
      }
    });
    final router = ref.watch(routerProvider);
    final popupObserver = ref.watch(popupObserverProvider);
    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      builder: (context, child) => AppLockGate(
        child: ActivityPillHost(
          router: router,
          popupObserver: popupObserver,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      routerConfig: router,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
    );
  }
}

/// Shown instead of the app when the encrypted database cannot be opened (never silently
/// falls back to an unencrypted or empty database - that would hide data loss).
class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({super.key, required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) {
          final l10n = AppLocalizations.of(context);
          return Scaffold(
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 48),
                    Icon(
                      Icons.lock_outline,
                      size: 48,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.startupErrorTitle,
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 12),
                    Text(l10n.startupErrorBody),
                    const SizedBox(height: 12),
                    SelectableText('$error', key: const Key('startup-error')),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
