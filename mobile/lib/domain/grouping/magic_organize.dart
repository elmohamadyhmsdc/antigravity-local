import '../../data/db/app_database.dart';
import '../../data/repositories/app_settings.dart';
import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_repository.dart';
import '../cleanup/background_faces.dart';
import '../library_action.dart';
import 'grouping_runner.dart';

enum MagicOrganizeStage {
  preparing,
  cleaningBackground,
  focusingMain,
  organizingLibrary,
  finishing,
}

class MagicOrganizeProgress {
  const MagicOrganizeProgress({
    required this.stage,
    required this.step,
    this.totalSteps = 4,
    this.rebuildStage,
  });

  final MagicOrganizeStage stage;
  final int step;
  final int totalSteps;
  final GroupingRebuildStage? rebuildStage;

  double get fraction => totalSteps <= 0 ? 0 : (step / totalSteps).clamp(0, 1);
}

class MagicOrganizeResult {
  const MagicOrganizeResult({
    this.skipped = false,
    this.backgroundHidden = 0,
    this.hiddenFaceIds = const [],
    this.reviewBefore = 0,
    this.reviewAfter = 0,
    this.assigned = 0,
    this.newPeople = 0,
    this.peopleMerged = 0,
    this.facesRepaired = 0,
    this.bodiesLinked = 0,
  });

  final bool skipped;
  final int backgroundHidden;
  final List<int> hiddenFaceIds;
  final int reviewBefore;
  final int reviewAfter;
  final int assigned;
  final int newPeople;
  final int peopleMerged;
  final int facesRepaired;
  final int bodiesLinked;

  int get reviewReduced =>
      reviewBefore > reviewAfter ? reviewBefore - reviewAfter : 0;

  bool get changedAnything =>
      backgroundHidden > 0 ||
      assigned > 0 ||
      newPeople > 0 ||
      peopleMerged > 0 ||
      facesRepaired > 0 ||
      bodiesLinked > 0 ||
      reviewAfter < reviewBefore;
}

/// One-tap end-to-end library organization:
///  1. Hides tiny and crowd-background faces (reversible via [BackgroundFaces.restore]).
///  2. Turns on `Focus: Main` so transient unnamed strangers stay separate from daily Review.
///  3. Runs a full dual-model (`buffalo_l` + `glintr100@1`) rebuild + multi-pass convergence +
///     body linking + dual-model doubt audit.
///  4. Measures the resulting Review queue so the user sees an exact before/after summary.
class MagicOrganizeService {
  MagicOrganizeService({
    required AppDatabase db,
    required this._settings,
    required this._review,
    required this._grouping,
    this._runExclusive,
    BackgroundFaces? backgroundFaces,
  }) : _db = db,
       _backgroundFaces = backgroundFaces ?? BackgroundFaces(db);

  final AppDatabase _db;
  final AppSettings _settings;
  final ReviewRepository _review;
  final GroupingRunner _grouping;
  final LibraryActionRunner? _runExclusive;
  final BackgroundFaces _backgroundFaces;

  Future<T> _exclusive<T>(Future<T> Function() work) =>
      _runExclusive != null ? _runExclusive(work) : work();

  Future<MagicOrganizeResult> run({
    void Function(MagicOrganizeProgress progress)? onProgress,
    GroupingCancelToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    onProgress?.call(
      const MagicOrganizeProgress(stage: MagicOrganizeStage.preparing, step: 1),
    );
    final beforeSettings = await _settings.load();
    final reviewBefore = (await _review.counts(
      focusMode: beforeSettings.peopleFocusMode,
      focusMinFaces: beforeSettings.focusMinFaces,
    )).total;

    cancel?.throwIfCancelled();
    onProgress?.call(
      const MagicOrganizeProgress(
        stage: MagicOrganizeStage.cleaningBackground,
        step: 1,
      ),
    );
    final hiddenIds = await _backgroundFaces.find();
    if (hiddenIds.isNotEmpty) {
      await _backgroundFaces.hide(hiddenIds);
    }

    cancel?.throwIfCancelled();
    onProgress?.call(
      const MagicOrganizeProgress(
        stage: MagicOrganizeStage.focusingMain,
        step: 2,
      ),
    );
    if (!beforeSettings.peopleFocusMode) {
      await _settings.setPeopleFocusMode(true);
    }

    void reportRebuild(GroupingRebuildStage stage) => onProgress?.call(
      MagicOrganizeProgress(
        stage: MagicOrganizeStage.organizingLibrary,
        step: 3,
        rebuildStage: stage,
      ),
    );

    cancel?.throwIfCancelled();
    reportRebuild(GroupingRebuildStage.waiting);
    final groupingRun = await _exclusive(
      () => _grouping.rebuild(onProgress: reportRebuild, cancel: cancel),
    );
    if (!groupingRun.skipped) {
      await (_db.delete(_db.settings)
            ..where((s) => s.key.equals(PeopleRepository.feedbackRevisionKey)))
          .go();
    }

    onProgress?.call(
      const MagicOrganizeProgress(
        stage: MagicOrganizeStage.finishing,
        step: 4,
      ),
    );
    final afterSettings = await _settings.load();
    final reviewAfter = (await _review.counts(
      focusMode: afterSettings.peopleFocusMode,
      focusMinFaces: afterSettings.focusMinFaces,
    )).total;

    return MagicOrganizeResult(
      skipped: groupingRun.skipped,
      backgroundHidden: hiddenIds.length,
      hiddenFaceIds: hiddenIds,
      reviewBefore: reviewBefore,
      reviewAfter: reviewAfter,
      assigned: groupingRun.assigned,
      newPeople: groupingRun.newPeople,
      peopleMerged: groupingRun.peopleMerged,
      facesRepaired: groupingRun.facesRepaired,
      bodiesLinked: groupingRun.bodiesLinked,
    );
  }
}
