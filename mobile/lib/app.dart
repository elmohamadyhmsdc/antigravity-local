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
import 'data/repositories/people_repository.dart';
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
  bool _sortingFeedback = false;
  DateTime? _retryAfter;
  int _feedbackFailures = 0;
  String? _failedFeedbackRevision;

  void _scheduleFeedback() {
    _feedbackTimer?.cancel();
    final revision = ref.read(groupingFeedbackProvider).value;
    if (_sortingFeedback ||
        revision == null ||
        ref.read(serverStatusProvider).value is! ServerReady) {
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
        ref.read(serverStatusProvider).value is! ServerReady) {
      return;
    }
    _sortingFeedback = true;
    final keepAlive = ref.read(feedbackKeepAliveProvider);
    var keepAliveStarted = false;
    final watch = Stopwatch()..start();
    try {
      try {
        await keepAlive.start(
          title: 'Updating library',
          text: 'Applying your confirmed faces & bodies…',
        );
        keepAliveStarted = true;
      } catch (_) {}
      final db = ref.read(databaseProvider);
      final settings = await ref.read(appSettingsProvider).load();
      final reviewRepo = ref.read(reviewRepositoryProvider);
      final before = await reviewRepo.counts(
        focusMode: settings.peopleFocusMode,
        focusMinFaces: settings.focusMinFaces,
      );
      final grouping = ref.read(groupingRunnerProvider);
      final result = await ref
          .read(scanEngineProvider)
          .runLibraryAction(() => grouping.run());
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
    } catch (error) {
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
    } finally {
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
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _refreshConnection() {
    final api = ref.read(mobileApiProvider);
    if (api is HttpMobileApi) api.resetTransport();
    ref.invalidate(serverStatusProvider);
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
