import 'dart:math' as math;

import 'package:dio/dio.dart' show CancelToken;

import '../../data/api/api_exception.dart';
import '../../data/api/dtos/grouping.dart';
import '../../data/api/dtos/system.dart';
import '../../data/api/mobile_api.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/identity_rescan.dart';
import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_repository.dart';
import 'grouping_config.dart';
import '../identity/doubt_audit.dart';
import '../pose/exposed_matching.dart';
import '../scan/body_face_links.dart';
import 'grouping_inputs.dart';
import 'plan_applier.dart';
import 'verified_body_matcher.dart';

class GroupingRun {
  const GroupingRun({
    this.skipped = false,
    this.assigned = 0,
    this.newPeople = 0,
    this.facesInNewPeople = 0,
    this.bodiesLinked = 0,
    this.peopleMerged = 0,
    this.facesRepaired = 0,
    this.review = const ReviewCounts(),
  });

  /// At least one collection could not be grouped because the PC was unavailable.
  final bool skipped;
  final int assigned;
  final int newPeople;
  final int facesInNewPeople;
  final int bodiesLinked;

  /// Provisional people folded into the person they clearly are (duplicates the app made itself).
  final int peopleMerged;
  final int facesRepaired;
  final ReviewCounts review;

  GroupingRun _combinedWith(GroupingRun? other) {
    if (other == null) return this;
    return GroupingRun(
      skipped: skipped || other.skipped,
      assigned: assigned + other.assigned,
      newPeople: newPeople + other.newPeople,
      facesInNewPeople: facesInNewPeople + other.facesInNewPeople,
      bodiesLinked: bodiesLinked + other.bodiesLinked,
      peopleMerged: peopleMerged + other.peopleMerged,
      facesRepaired: facesRepaired + other.facesRepaired,
      review: ReviewCounts(
        matches: review.matches + other.review.matches,
        groups: review.groups + other.review.groups,
        duplicates: review.duplicates + other.review.duplicates,
        bodyLinks: review.bodyLinks + other.review.bodyLinks,
        doubtful: review.doubtful + other.review.doubtful,
        decisions: review.total + other.review.total,
      ),
    );
  }
}

enum _GroupingPass { incremental, full, repair, libraryRepair, rebuild }

enum GroupingRebuildStage { waiting, preparing, faces, bodies, review }

enum GroupingStage { waiting, auditing, preparing, faces, bodies, review }

/// Thrown when a grouping pass is cancelled (e.g. user tapped Stop or resumed a scan).
class GroupingCancelledException implements Exception {
  const GroupingCancelledException();

  @override
  String toString() => 'GroupingCancelledException';
}

/// Cooperative cancellation token for [GroupingRunner] passes, wired to Dio's [CancelToken]
/// so an in-flight `/v1/grouping/plan` HTTP request aborts immediately instead of waiting
/// up to its 10-minute receive timeout.
class GroupingCancelToken {
  GroupingCancelToken() : _dioToken = CancelToken();

  final CancelToken _dioToken;
  bool _cancelled = false;

  bool get isCancelled => _cancelled || _dioToken.isCancelled;
  CancelToken get dioToken => _dioToken;

  void cancel([String reason = 'Grouping cancelled']) {
    if (_cancelled) return;
    _cancelled = true;
    if (!_dioToken.isCancelled) {
      _dioToken.cancel(reason);
    }
  }

  void throwIfCancelled() {
    if (isCancelled) throw const GroupingCancelledException();
  }
}

/// Formats an elapsed duration compactly for notifications and Control Center cards.
String formatElapsedDuration(Duration elapsed) {
  final totalSeconds = elapsed.inSeconds < 0 ? 0 : elapsed.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) return '${hours}h ${minutes}m';
  if (minutes >= 10) return '${minutes}m';
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Live progress snapshot emitted by [GroupingRunner] as each stage runs.
class GroupingProgress {
  const GroupingProgress({
    required this.collection,
    required this.stage,
    required this.step,
    required this.totalSteps,
    required this.startedAt,
    this.passIndex,
    this.maxPasses,
  });

  /// `'person'` or `'character'`.
  final String collection;
  final GroupingStage stage;

  /// 1-based step index across [totalSteps].
  final int step;
  final int totalSteps;
  final DateTime startedAt;
  final int? passIndex;
  final int? maxPasses;

  double get fraction =>
      totalSteps <= 0 ? 0.0 : (step / totalSteps).clamp(0.0, 1.0);

  String get collectionLabel =>
      collection == 'character' ? 'Characters' : 'People';

  String get stageLabel => switch (stage) {
    GroupingStage.waiting => 'Waiting for active task…',
    GroupingStage.auditing => 'Checking existing faces',
    GroupingStage.preparing => 'Preparing face data',
    GroupingStage.faces => passIndex != null && maxPasses != null && maxPasses! > 1
        ? 'Matching faces (pass $passIndex/$maxPasses)'
        : 'Matching & clustering faces',
    GroupingStage.bodies => 'Linking bodies',
    GroupingStage.review => 'Updating review & suggestions',
  };

  /// Compact label suitable for the Activity Pill.
  String get shortLabel => stage == GroupingStage.waiting
      ? stageLabel
      : '$collectionLabel · $stageLabel ($step/$totalSteps)';

  /// Detailed status line for the Android notification and Control Center card.
  String describe({DateTime? now}) {
    final elapsed = (now ?? DateTime.now()).difference(startedAt);
    final time = formatElapsedDuration(elapsed);
    if (stage == GroupingStage.waiting) {
      return '$stageLabel · $time';
    }
    return '$collectionLabel · $stageLabel · Step $step/$totalSteps · $time';
  }
}

/// "Sort my gallery", phone edition. The PC decides (POST /v1/grouping/plan, stateless), the phone
/// applies, in three rounds so that ids stay real:
///   1. apply [match, cluster]  -> confident matches + new people, in one transaction
///   2. apply [bodies]          -> outfit / weak-face links against the people that now exist
///   3. review [all four]       -> everything that still needs a decision, stored for the Review screen
/// A full run audits the faces already assigned. A manual repair pass also
/// checks the audit's suggested moves with the PC before the usual rounds.
/// Every round is idempotent, so running it again (or after a crash) is always safe.
class GroupingRunner {
  GroupingRunner({
    required this._db,
    required this._api,
    required this._review,
    this.kind = 'person',
    this._then,
    PlanApplier? applier,
    GroupingInputs? inputs,
    DoubtAudit? audit,
    this._memberCap = groupingMemberCap,
    this._people,
    this._capabilities,
  }) : _applier = applier ?? PlanApplier(_db, kind: kind),
       _inputs = inputs ?? GroupingInputs(_db, kind: kind),
       _audit = audit ?? DoubtAudit(_db, kind: kind);

  final AppDatabase _db;
  final MobileApi? Function() _api;
  final ReviewRepository _review;
  final PlanApplier _applier;
  final GroupingInputs _inputs;
  final DoubtAudit _audit;
  final int _memberCap;
  final Capabilities? Function()? _capabilities;

  final PeopleRepository? _people;

  /// Another kind's runner that follows this one (people, then characters).
  final GroupingRunner? _then;

  /// 'person' or 'character': each kind is grouped on its own, with its own strictness profile.
  final String kind;

  Future<GroupingRun>? _running;
  _GroupingPass? _runningPass;
  int? _runningPersonId;
  GroupingCancelToken? _runningCancel;

  /// Join a pass that already covers the work, or follow it with a broader one.
  Future<GroupingRun> run({
    bool incremental = false,
    bool repairExisting = false,
    int? repairPersonId,
    void Function(GroupingProgress)? onProgress,
    GroupingCancelToken? cancel,
  }) => _schedule(
    repairExisting
        ? _GroupingPass.repair
        : incremental
        ? _GroupingPass.incremental
        : _GroupingPass.full,
    repairPersonId: repairPersonId,
    onProgress: onProgress,
    cancel: cancel,
  );

  /// Rebuild the automatically created groups and audit saved identities.
  Future<GroupingRun> rebuild({
    void Function(GroupingRebuildStage)? onProgress,
    void Function(GroupingProgress)? onDetailedProgress,
    GroupingCancelToken? cancel,
  }) => _schedule(
    _GroupingPass.rebuild,
    onRebuildProgress: onProgress,
    onProgress: onDetailedProgress,
    cancel: cancel,
  );

  /// Reconcile all identities after their source media has been scanned again.
  Future<GroupingRun> repairLibrary({
    void Function(GroupingProgress)? onProgress,
    GroupingCancelToken? cancel,
  }) => _schedule(
    _GroupingPass.libraryRepair,
    onProgress: onProgress,
    cancel: cancel,
  );

  Future<GroupingRun> _schedule(
    _GroupingPass pass, {
    int? repairPersonId,
    void Function(GroupingRebuildStage)? onRebuildProgress,
    void Function(GroupingProgress)? onProgress,
    GroupingCancelToken? cancel,
  }) {
    cancel?.throwIfCancelled();
    final running = _running;
    if (running != null) {
      // Never coalesce a non-cancellable caller onto a cancellable background pass,
      // otherwise cancelling the background pass would abort the foreground caller.
      if (_runningCancel == null &&
          pass.index <= _runningPass!.index &&
          (pass != _GroupingPass.libraryRepair || pass == _runningPass) &&
          (repairPersonId == null || repairPersonId == _runningPersonId)) {
        return running;
      }
      Future<GroupingRun> follow() {
        cancel?.throwIfCancelled();
        return _schedule(
          pass,
          repairPersonId: repairPersonId,
          onRebuildProgress: onRebuildProgress,
          onProgress: onProgress,
          cancel: cancel,
        );
      }
      return running.then((_) => follow(), onError: (_) => follow());
    }
    _runningPass = pass;
    _runningPersonId = repairPersonId;
    _runningCancel = cancel;
    return _running =
        _runBoth(
          pass,
          repairPersonId: repairPersonId,
          onRebuildProgress: onRebuildProgress,
          onProgress: onProgress,
          cancel: cancel,
        ).whenComplete(() {
          _running = null;
          _runningPass = null;
          _runningPersonId = null;
          _runningCancel = null;
        });
  }

  /// This kind, then the kind that follows it: the follower runs even if this one failed (the
  /// first error is still reported), unless the run was cancelled.
  Future<GroupingRun> _runBoth(
    _GroupingPass pass, {
    int? repairPersonId,
    void Function(GroupingRebuildStage)? onRebuildProgress,
    void Function(GroupingProgress)? onProgress,
    GroupingCancelToken? cancel,
    DateTime? startedAt,
    int stepOffset = 0,
    int? totalSteps,
  }) async {
    final started = startedAt ?? DateTime.now();
    final stepsPerCollection = pass == _GroupingPass.incremental ? 2 : 5;
    final total = totalSteps ??
        (_then != null ? stepsPerCollection * 2 : stepsPerCollection);
    cancel?.throwIfCancelled();
    if (pass == _GroupingPass.rebuild) {
      final api = _api();
      if (api == null) return const GroupingRun(skipped: true);
      // Keep the pre-rebuild library usable if either kind fails or the app
      // closes between rounds. The PC planner has no writes of its own.
      return _db
          .transaction(() async {
            final people = await _run(
              pass,
              rebuildApi: api,
              onRebuildProgress: onRebuildProgress,
              onProgress: onProgress,
              cancel: cancel,
              startedAt: started,
              stepOffset: stepOffset,
              totalSteps: total,
            );
            cancel?.throwIfCancelled();
            final characters = await _then?._run(
              pass,
              rebuildApi: api,
              onRebuildProgress: onRebuildProgress,
              onProgress: onProgress,
              cancel: cancel,
              startedAt: started,
              stepOffset: stepOffset + stepsPerCollection,
              totalSteps: total,
            );
            return people._combinedWith(characters);
          })
          .whenComplete(() {
            _inputs.clearModelCache();
            _then?._inputs.clearModelCache();
          });
    }
    GroupingRun? result, followingResult;
    Object? error;
    StackTrace? trace;
    try {
      result = await _run(
        pass,
        repairPersonId: repairPersonId,
        onProgress: onProgress,
        cancel: cancel,
        startedAt: started,
        stepOffset: stepOffset,
        totalSteps: total,
      );
    } catch (e, s) {
      if (e is GroupingCancelledException) rethrow;
      error = e;
      trace = s;
    }
    cancel?.throwIfCancelled();
    try {
      followingResult = await _then?._runBoth(
        pass,
        repairPersonId: repairPersonId,
        onProgress: onProgress,
        cancel: cancel,
        startedAt: started,
        stepOffset: stepOffset + stepsPerCollection,
        totalSteps: total,
      );
    } catch (e, s) {
      if (e is GroupingCancelledException) rethrow;
      if (error == null) {
        error = e;
        trace = s;
      }
    }
    if (error != null) Error.throwWithStackTrace(error, trace!);
    return result!._combinedWith(followingResult);
  }

  Future<GroupingPlanResponse> _plan(
    MobileApi api,
    GroupingPlanRequest request, {
    required bool useBinaryF16,
    GroupingCancelToken? cancel,
  }) async {
    cancel?.throwIfCancelled();
    try {
      final response = await api.groupingPlan(
        request,
        useBinaryF16: useBinaryF16,
        cancelToken: cancel?.dioToken,
      );
      cancel?.throwIfCancelled();
      return response;
    } on ApiException catch (e) {
      if (e.isCancelled || cancel?.isCancelled == true) {
        throw const GroupingCancelledException();
      }
      rethrow;
    }
  }

  Future<int> _count(String sql) async =>
      (await _db.customSelect(sql).getSingle()).read<int>('n');

  Future<({bool useBinaryF16, String? algorithm})> _negotiate(
    MobileApi api,
  ) async {
    Capabilities? caps = _capabilities?.call();
    if (caps == null) {
      try {
        caps = await api.capabilities();
      } catch (_) {
        return (useBinaryF16: false, algorithm: null);
      }
    }
    return (
      useBinaryF16: caps.engines.groupingBinaryF16,
      algorithm: caps.engines.groupingGraphV2 ? 'graph_v2' : null,
    );
  }

  Future<GroupingRun> _run(
    _GroupingPass pass, {
    int? repairPersonId,
    MobileApi? rebuildApi,
    void Function(GroupingRebuildStage)? onRebuildProgress,
    void Function(GroupingProgress)? onProgress,
    GroupingCancelToken? cancel,
    DateTime? startedAt,
    int stepOffset = 0,
    int totalSteps = 5,
  }) async {
    final started = startedAt ?? DateTime.now();
    final incremental = pass == _GroupingPass.incremental;
    void report(GroupingStage stage, int localStep, {int? passIndex, int? maxPasses}) {
      onProgress?.call(
        GroupingProgress(
          collection: kind,
          stage: stage,
          step: stepOffset + localStep,
          totalSteps: totalSteps,
          startedAt: started,
          passIndex: passIndex,
          maxPasses: maxPasses,
        ),
      );
    }

    cancel?.throwIfCancelled();
    onRebuildProgress?.call(GroupingRebuildStage.preparing);
    final rebuilding = pass == _GroupingPass.rebuild;
    final libraryRepair = pass == _GroupingPass.libraryRepair;
    final mergePeople = !rebuilding && !libraryRepair && _people != null;
    if (rebuilding && kind == 'person' && _people != null) {
      final reserved = await IdentityRescan(_db).reservedPersonIds();
      await _people.dissolvePeople(
        (await _inputs.provisionalPersonIds(
          forRebuild: true,
        )).where((id) => !reserved.contains(id)),
        keepReviewDismissals: true,
      );
    }
    // Repair evidence must exist before a contaminated identity is used as a
    // model. It also remains available when the PC's grouping request fails.
    if (!incremental) {
      report(GroupingStage.auditing, 1);
      await _audit.run(
        anchorPersonId: repairPersonId,
        anchorAll: libraryRepair,
        rebuilding: rebuilding,
        isCancelled: cancel == null ? null : () => cancel.isCancelled,
      );
      cancel?.throwIfCancelled();
    }
    report(GroupingStage.preparing, incremental ? 1 : 2);
    final api = rebuildApi ?? _api();
    if (api == null) {
      // the PC is the only thing missing: the audit of faces already on people is local
      return GroupingRun(skipped: true, review: await _review.counts());
    }
    final caps = await _negotiate(api);
    cancel?.throwIfCancelled();
    final useBinaryF16 = caps.useBinaryF16;
    final algorithm = caps.algorithm;
    if (repairPersonId != null) {
      await _people?.regroupDoubtfulFaces(repairPersonId);
    }
    final strictness = kind == 'character'
        ? characterStrictness
        : personStrictness;
    var repaired = pass == _GroupingPass.repair || rebuilding || libraryRepair
        ? await _repairFaces(
            api,
            strictness,
            sourceId: repairPersonId,
            useBinaryF16: useBinaryF16,
            algorithm: algorithm,
            cancel: cancel,
          )
        : 0;
    cancel?.throwIfCancelled();
    if ((rebuilding || libraryRepair) && _people != null) {
      repaired += await _people.regroupDoubtfulFaces(
        null,
        includeSuggested: libraryRepair,
      );
    }

    var result = const FacePlanResult();
    var merged = 0;
    Future<void> round1({
      required bool includePeopleStage,
      bool facesStages = true,
    }) async {
      final stages = <String>[
        if (facesStages) ...const ['match', 'cluster'],
        if (includePeopleStage) 'people',
      ];
      if (stages.isEmpty) return;
      final plan = await _plan(
        api,
        await _inputs.request(
          mode: 'apply',
          stages: stages,
          strictness: strictness,
          cap: _memberCap,
          binaryF16: useBinaryF16,
          algorithm: algorithm,
        ),
        useBinaryF16: useBinaryF16,
        cancel: cancel,
      );
      final applied = await _applier.applyFacePlan(plan);
      result = FacePlanResult(
        assigned: result.assigned + applied.assigned,
        newPeople: result.newPeople + applied.newPeople,
        facesInNewPeople: result.facesInNewPeople + applied.facesInNewPeople,
      );
      merged += await _applyMerges(plan.merges ?? const []);
    }

    final unsorted = await _count(
      "SELECT COUNT(*) AS n FROM faces WHERE person_id IS NULL AND kind = '$kind'",
    );
    final people = await _count(
      "SELECT COUNT(*) AS n FROM persons WHERE kind = '$kind'",
    );
    if (unsorted > 0 || (mergePeople && people > 1)) {
      onRebuildProgress?.call(GroupingRebuildStage.faces);
      final maxPasses = incremental ? 1 : groupingMaxConvergencePasses;
      var runFacesStages = true;
      for (var passIdx = 0; passIdx < maxPasses; passIdx++) {
        cancel?.throwIfCancelled();
        report(
          GroupingStage.faces,
          incremental ? 2 : 3,
          passIndex: passIdx + 1,
          maxPasses: maxPasses,
        );
        final beforeAssigned = result.assigned;
        final beforeNew = result.newPeople;
        final beforeMerged = merged;
        final includePeople =
            mergePeople || (rebuilding && passIdx > 0 && _people != null);
        await round1(
          includePeopleStage: includePeople,
          facesStages: runFacesStages,
        );
        final progressed =
            result.assigned > beforeAssigned ||
            result.newPeople > beforeNew ||
            merged > beforeMerged;
        if (!progressed) break;
        final remainingUnsorted = await _count(
          "SELECT COUNT(*) AS n FROM faces WHERE person_id IS NULL AND hidden = 0 AND review_dismissed = 0 AND (ownership IS NULL OR ownership != 'none') AND kind = '$kind'",
        );
        final remainingPeople = await _count(
          "SELECT COUNT(*) AS n FROM persons WHERE kind = '$kind'",
        );
        final canMergeNext =
            mergePeople ||
            (rebuilding && _people != null && result.newPeople > 0);
        if (remainingUnsorted == 0 && !(canMergeNext && remainingPeople > 1)) {
          break;
        }
        runFacesStages = remainingUnsorted > 0;
      }
    }

    if (incremental) {
      return GroupingRun(
        assigned: result.assigned,
        newPeople: result.newPeople,
        facesInNewPeople: result.facesInNewPeople,
        peopleMerged: merged,
      );
    }

    Future<int> relinkBodies() async {
      cancel?.throwIfCancelled();
      if (await _count(
            "SELECT COUNT(*) AS n FROM bodies WHERE kind = '$kind'",
          ) ==
          0) {
        return 0;
      }
      if (await _count(
            "SELECT COUNT(*) AS n FROM persons WHERE kind = '$kind'",
          ) ==
          0) {
        return rebuilding || libraryRepair
            ? _applier.applyBodyPlan(const GroupingPlanResponse(mode: 'apply'))
            : 0;
      }
      return _applier.applyBodyPlan(
        await _plan(
          api,
          await _inputs.request(
            mode: 'apply',
            stages: round2Stages,
            strictness: strictness,
            cap: _memberCap,
            dropDerived: true,
            binaryF16: useBinaryF16,
            algorithm: algorithm,
          ),
          useBinaryF16: useBinaryF16,
          cancel: cancel,
        ),
      );
    }

    cancel?.throwIfCancelled();
    onRebuildProgress?.call(GroupingRebuildStage.bodies);
    report(GroupingStage.bodies, 4);
    final repairedBodies = repairPersonId == null
        ? await BodyFaceLinks(_db).repairIsolated(kind)
        : 0;
    var bodiesLinked = await relinkBodies();
    cancel?.throwIfCancelled();
    if (kind == 'person') {
      bodiesLinked += await VerifiedBodyMatcher(_db).applyAutoLinks();
    }

    Future<GroupingPlanResponse> buildReview() async => _plan(
      api,
      await _inputs.request(
        mode: 'review',
        stages: round3Stages,
        strictness: strictness,
        cap: _memberCap,
        binaryF16: useBinaryF16,
        algorithm: algorithm,
      ),
      useBinaryF16: useBinaryF16,
      cancel: cancel,
    );

    cancel?.throwIfCancelled();
    onRebuildProgress?.call(GroupingRebuildStage.review);
    report(GroupingStage.review, 5);
    var review = await buildReview();
    // New or repaired identities can make a match automatic after round 1.
    // Use the same thresholds and apply-time guards before asking the user.
    final automatic = review.assignments.where((a) => a.isAuto).toList();
    if (automatic.isNotEmpty) {
      final applied = await _applier.applyFacePlan(
        GroupingPlanResponse(mode: 'apply', assignments: automatic),
      );
      if (applied.assigned > 0) {
        result = FacePlanResult(
          assigned: result.assigned + applied.assigned,
          newPeople: result.newPeople,
          facesInNewPeople: result.facesInNewPeople,
        );
        if (rebuilding || libraryRepair || pass == _GroupingPass.full) {
          bodiesLinked = await relinkBodies();
          cancel?.throwIfCancelled();
          if (kind == 'person') {
            bodiesLinked += await VerifiedBodyMatcher(_db).applyAutoLinks();
          }
        }
        review = await buildReview();
      }
    }
    cancel?.throwIfCancelled();
    await _review.replaceAll(review);
    // Then everything already sorted, the faces the user named included: which of them do not look like
    // the rest of their person? They come back as "Are you sure these are X?" questions.
    if (result.changedAnything || merged > 0 || repaired > 0) {
      cancel?.throwIfCancelled();
      await _audit.run(
        rebuilding: rebuilding,
        anchorAll: libraryRepair,
        isCancelled: cancel == null ? null : () => cancel.isCancelled,
      );
    }
    cancel?.throwIfCancelled();
    if (kind == 'person') {
      await ExposedClusters(_db).publishSuggestions();
      cancel?.throwIfCancelled();
      await VerifiedBodyMatcher(_db).publishSuggestions();
    }

    return GroupingRun(
      assigned: result.assigned,
      newPeople: result.newPeople,
      facesInNewPeople: result.facesInNewPeople,
      bodiesLinked: repairedBodies + bodiesLinked,
      peopleMerged: merged,
      facesRepaired: repaired,
      review: await _review.counts(),
    );
  }

  Future<int> _repairFaces(
    MobileApi api,
    String strictness, {
    int? sourceId,
    bool useBinaryF16 = false,
    String? algorithm,
    GroupingCancelToken? cancel,
  }) async {
    final people = _people;
    if (people == null) return 0;
    List<(int, int)>? distinctPairs;
    var repaired = 0;
    await for (final candidatesPage in _inputs.repairCandidates()) {
      cancel?.throwIfCancelled();
      final page = candidatesPage
          .where((c) => sourceId == null || c.sourceId == sourceId)
          .toList();
      if (page.isEmpty) continue;
      final models = await _inputs.models(
        cap: math.min(_memberCap, 24),
        binaryF16: useBinaryF16,
        onlyPeople: {
          for (final c in page) c.sourceId,
          for (final c in page) c.targetId,
        },
      );
      final modelIds = {for (final m in models) m.pid};
      final candidates = {
        for (final c in page)
          if (modelIds.contains(c.sourceId) && modelIds.contains(c.targetId))
            c.face.id: c,
      };
      if (candidates.isEmpty) continue;
      final pairs = distinctPairs ??= await _inputs.distinctPairs();
      final plan = await _plan(
        api,
        GroupingPlanRequest(
          mode: 'apply',
          stages: const ['match'],
          strictness: strictness,
          algorithm: algorithm,
          models: models,
          pending: [for (final c in candidates.values) c.face],
          distinctPairs: [
            for (final pair in pairs)
              if (modelIds.contains(pair.$1) && modelIds.contains(pair.$2))
                pair,
          ],
        ),
        useBinaryF16: useBinaryF16,
        cancel: cancel,
      );
      for (final assignment in plan.assignments) {
        final c = candidates[assignment.faceId];
        // The audit compared the rest of the library. On the PC, the source
        // still competes with the proposed target using its cleaned model.
        if (c == null ||
            assignment.personId != c.targetId ||
            !assignment.isAuto ||
            assignment.margin < 0.12) {
          continue;
        }
        if (await people.applyFaceRepair(
          faceId: c.face.id,
          sourceId: c.sourceId,
          targetId: c.targetId,
          modelId: c.modelId,
          embedding: c.embedding,
        )) {
          repaired++;
        }
      }
    }
    return repaired;
  }

  /// Applies the `people` stage: each provisional person is merged into the person it clearly is,
  /// unless the user took it over (named, locked, confirmed...) since the plan was made, or the two now
  /// appear together somewhere (mergePeople refuses that).
  Future<int> _applyMerges(List<PersonMergePlan> merges) async {
    final people = _people;
    if (people == null || merges.isEmpty) return 0;
    final provisional = (await _inputs.provisionalPersonIds()).toSet();
    final gone = <int, int>{}; // absorbed -> where its faces went
    int resolve(int id) {
      var x = id;
      for (var i = 0; i < 64 && gone.containsKey(x); i++) {
        x = gone[x]!;
      }
      return x;
    }

    var n = 0;
    for (final m in merges) {
      final source = resolve(m.absorb);
      final target = resolve(m.into);
      if (source == target || !provisional.contains(source)) continue;
      final alive = await _count(
        "SELECT COUNT(*) AS n FROM persons WHERE id IN ($source, $target) AND kind = '$kind'",
      );
      if (alive != 2) continue;
      try {
        await people.mergePeople(
          sourceId: source,
          targetId: target,
          requestFeedback: false,
        );
      } on MergeBlockedException {
        continue;
      }
      gone[source] = target;
      n++;
    }
    return n;
  }
}
