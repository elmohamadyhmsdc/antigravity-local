import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';
import '../../data/repositories/app_settings.dart' show VideoScanMode;
import '../../data/repositories/people_repository.dart';
import '../../data/repositories/video_scan_coverage.dart';
import '../grouping/identity_constraints.dart';
import '../grouping/person_collector_service.dart';
import '../grouping/verified_body_matcher.dart';
import '../organization/dynamic_auto_organizer.dart';
import '../pose/pose_index.dart';
import '../scan/redetect.dart';

/// Persisted verified identity fingerprint metadata stored in `settings`
/// under `identity_fingerprint.<personId>` (backed up in `.agbackup`, zero schema bump).
class IdentityFingerprint {
  const IdentityFingerprint({
    required this.personId,
    required this.kind,
    this.version = 1,
    required this.confirmedAtMs,
    required this.faceCount,
    required this.confirmedFaceCount,
    required this.bodyCount,
    required this.poseCount,
    required this.photoCount,
    required this.videoCount,
    this.hasGlintV2 = false,
    this.hasBodyEmbeddings = false,
    this.hasPoseSemantics = false,
    this.topPoseTags = const [],
    this.skinToneLab,
    this.breastSpanMedian,
    this.buttocksSpanMedian,
    this.lastRescanAtMs,
    this.lastSweepAtMs,
    this.lastSweepAutoFaces = 0,
    this.lastSweepAutoBodies = 0,
  });

  static const keyPrefix = 'identity_fingerprint.';
  static String keyFor(int personId) => '$keyPrefix$personId';

  final int personId;
  final String kind; // 'person' | 'character'
  final int version;
  final int confirmedAtMs;
  final int faceCount;
  final int confirmedFaceCount;
  final int bodyCount;
  final int poseCount;
  final int photoCount;
  final int videoCount;
  final bool hasGlintV2;
  final bool hasBodyEmbeddings;
  final bool hasPoseSemantics;
  final List<String> topPoseTags;
  final List<double>? skinToneLab;
  final double? breastSpanMedian;
  final double? buttocksSpanMedian;
  final int? lastRescanAtMs;
  final int? lastSweepAtMs;
  final int lastSweepAutoFaces;
  final int lastSweepAutoBodies;

  Map<String, dynamic> toJson() => {
    'person_id': personId,
    'kind': kind,
    'version': version,
    'confirmed_at_ms': confirmedAtMs,
    'face_count': faceCount,
    'confirmed_face_count': confirmedFaceCount,
    'body_count': bodyCount,
    'pose_count': poseCount,
    'photo_count': photoCount,
    'video_count': videoCount,
    'has_glint_v2': hasGlintV2,
    'has_body_embeddings': hasBodyEmbeddings,
    'has_pose_semantics': hasPoseSemantics,
    'top_pose_tags': topPoseTags,
    if (skinToneLab != null) 'skin_tone_lab': skinToneLab,
    if (breastSpanMedian != null) 'breast_span_median': breastSpanMedian,
    if (buttocksSpanMedian != null) 'buttocks_span_median': buttocksSpanMedian,
    if (lastRescanAtMs != null) 'last_rescan_at_ms': lastRescanAtMs,
    if (lastSweepAtMs != null) 'last_sweep_at_ms': lastSweepAtMs,
    'last_sweep_auto_faces': lastSweepAutoFaces,
    'last_sweep_auto_bodies': lastSweepAutoBodies,
  };

  static IdentityFingerprint? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return null;
      final personId = (map['person_id'] as num?)?.toInt();
      final confirmedAtMs = (map['confirmed_at_ms'] as num?)?.toInt();
      if (personId == null || confirmedAtMs == null) return null;
      final rawLab = map['skin_tone_lab'];
      final skinLab = rawLab is List && rawLab.length == 3
          ? [for (final v in rawLab) (v as num).toDouble()]
          : null;
      return IdentityFingerprint(
        personId: personId,
        kind: (map['kind'] as String?) ?? 'person',
        version: (map['version'] as num?)?.toInt() ?? 1,
        confirmedAtMs: confirmedAtMs,
        faceCount: (map['face_count'] as num?)?.toInt() ?? 0,
        confirmedFaceCount: (map['confirmed_face_count'] as num?)?.toInt() ?? 0,
        bodyCount: (map['body_count'] as num?)?.toInt() ?? 0,
        poseCount: (map['pose_count'] as num?)?.toInt() ?? 0,
        photoCount: (map['photo_count'] as num?)?.toInt() ?? 0,
        videoCount: (map['video_count'] as num?)?.toInt() ?? 0,
        hasGlintV2: map['has_glint_v2'] == true,
        hasBodyEmbeddings: map['has_body_embeddings'] == true,
        hasPoseSemantics: map['has_pose_semantics'] == true,
        topPoseTags: [
          for (final t in (map['top_pose_tags'] as List?) ?? const []) '$t',
        ],
        skinToneLab: skinLab,
        breastSpanMedian: (map['breast_span_median'] as num?)?.toDouble(),
        buttocksSpanMedian: (map['buttocks_span_median'] as num?)?.toDouble(),
        lastRescanAtMs: (map['last_rescan_at_ms'] as num?)?.toInt(),
        lastSweepAtMs: (map['last_sweep_at_ms'] as num?)?.toInt(),
        lastSweepAutoFaces: (map['last_sweep_auto_faces'] as num?)?.toInt() ?? 0,
        lastSweepAutoBodies:
            (map['last_sweep_auto_bodies'] as num?)?.toInt() ?? 0,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  IdentityFingerprint copyWith({
    int? lastRescanAtMs,
    int? lastSweepAtMs,
    int? lastSweepAutoFaces,
    int? lastSweepAutoBodies,
  }) => IdentityFingerprint(
    personId: personId,
    kind: kind,
    version: version,
    confirmedAtMs: confirmedAtMs,
    faceCount: faceCount,
    confirmedFaceCount: confirmedFaceCount,
    bodyCount: bodyCount,
    poseCount: poseCount,
    photoCount: photoCount,
    videoCount: videoCount,
    hasGlintV2: hasGlintV2,
    hasBodyEmbeddings: hasBodyEmbeddings,
    hasPoseSemantics: hasPoseSemantics,
    topPoseTags: topPoseTags,
    skinToneLab: skinToneLab,
    breastSpanMedian: breastSpanMedian,
    buttocksSpanMedian: buttocksSpanMedian,
    lastRescanAtMs: lastRescanAtMs ?? this.lastRescanAtMs,
    lastSweepAtMs: lastSweepAtMs ?? this.lastSweepAtMs,
    lastSweepAutoFaces: lastSweepAutoFaces ?? this.lastSweepAutoFaces,
    lastSweepAutoBodies: lastSweepAutoBodies ?? this.lastSweepAutoBodies,
  );
}

/// Result of Stage 1: Deep Precision Rescan (Face + Body + Pose).
class DeepRescanReport {
  const DeepRescanReport({
    required this.photosTotal,
    required this.photosProcessed,
    required this.photosFailed,
    required this.videosTotal,
    required this.videosQueuedDetailed,
    required this.facesBefore,
    required this.facesAfter,
    required this.bodiesBefore,
    required this.bodiesAfter,
    required this.posesUpdated,
    this.cancelled = false,
  });

  final int photosTotal;
  final int photosProcessed;
  final int photosFailed;
  final int videosTotal;
  final int videosQueuedDetailed;
  final int facesBefore;
  final int facesAfter;
  final int bodiesBefore;
  final int bodiesAfter;
  final int posesUpdated;
  final bool cancelled;
}

/// One body flagged during Stage 2 (Review Results) for user verification.
class FlaggedBodyItem {
  const FlaggedBodyItem({
    required this.bodyId,
    required this.mediaId,
    required this.cropPath,
    required this.reason,
    required this.linkMethod,
    this.linkConfidence,
    this.isVideo = false,
    this.timestampMs,
    this.poseTags = const [],
  });

  final int bodyId;
  final int? mediaId;
  final String? cropPath;
  final String reason; // 'derived_link' | 'visual_outlier' | 'skin_mismatch'
  final String? linkMethod;
  final double? linkConfidence;
  final bool isVideo;
  final int? timestampMs;
  final List<String> poseTags;
}

/// Pose tag summary with sample body crops for visual spot-check in Stage 2.
class PoseTagSummary {
  const PoseTagSummary({
    required this.tag,
    required this.count,
    required this.sampleCropPaths,
  });

  final String tag;
  final int count;
  final List<String> sampleCropPaths;
}

/// Stage 2 unified review report across Faces, Bodies, and Poses for a Person or Character.
class IdentityReviewReport {
  const IdentityReviewReport({
    required this.personId,
    required this.personKind,
    required this.totalFaces,
    required this.confirmedFaces,
    required this.glintV2Faces,
    required this.purity,
    required this.totalBodies,
    required this.confirmedBodies,
    required this.bodiesWithEmbeddings,
    required this.flaggedBodies,
    required this.bodiesWithPoses,
    required this.bodiesWithPoseSemantics,
    required this.bodiesMissingPoses,
    required this.topPoseTags,
    required this.photoCount,
    required this.videoCount,
    required this.quickVideoCount,
    this.fingerprint,
  });

  final int personId;
  final String personKind;
  final int totalFaces;
  final int confirmedFaces;
  final int glintV2Faces;
  final PurityReport purity;
  final int totalBodies;
  final int confirmedBodies;
  final int bodiesWithEmbeddings;
  final List<FlaggedBodyItem> flaggedBodies;
  final int bodiesWithPoses;
  final int bodiesWithPoseSemantics;
  final int bodiesMissingPoses;
  final List<PoseTagSummary> topPoseTags;
  final int photoCount;
  final int videoCount;
  final int quickVideoCount;
  final IdentityFingerprint? fingerprint;

  bool get isFaceClean => purity.isClean;
  bool get isBodyClean => flaggedBodies.isEmpty;
  bool get isReadyToConfirm => totalFaces > 0 || totalBodies > 0;
  int get totalIssues =>
      purity.intruders.length +
      (purity.outlierFaceIds.isEmpty ? 0 : 1) +
      flaggedBodies.length;
}

/// Result of Stage 4: Fingerprint Sweep across remaining library photos & videos.
class FingerprintSweepResult {
  const FingerprintSweepResult({
    required this.autoAddedFaces,
    required this.autoAddedFacePhotos,
    required this.autoAddedFaceVideos,
    required this.autoLinkedBodies,
    required this.autoLinkedBodyPhotos,
    required this.autoLinkedBodyVideos,
    required this.remainingLikelyFaces,
    required this.remainingToughFaces,
    required this.remainingRadarClusters,
    required this.remainingBodyCandidates,
  });

  final int autoAddedFaces;
  final int autoAddedFacePhotos;
  final int autoAddedFaceVideos;
  final int autoLinkedBodies;
  final int autoLinkedBodyPhotos;
  final int autoLinkedBodyVideos;
  final int remainingLikelyFaces;
  final int remainingToughFaces;
  final int remainingRadarClusters;
  final int remainingBodyCandidates;

  int get totalAutoAdded => autoAddedFaces + autoLinkedBodies;
  int get totalRemainingForReview =>
      remainingLikelyFaces +
      remainingToughFaces +
      remainingRadarClusters +
      remainingBodyCandidates;
}

/// Orchestrates the 4-stage Verified Identity Fingerprint workflow for both
/// `person` and `character` identities:
/// 1. Deep precision rescan (4096px photos + Face/Body/Pose + optional detailed video scan)
/// 2. Unified Review (Faces purity, Bodies anomalies/derived links, Poses coverage & tags)
/// 3. Confirm all as Ground Truth & persist Verified Identity Fingerprint
/// 4. Sweep remaining library photos & videos (auto-assign Almost Certain only; surface rest for Review)
class IdentityFingerprintService {
  IdentityFingerprintService({
    required AppDatabase db,
    required Redetector redetector,
    required PersonCollectorService collector,
    required VerifiedBodyMatcher bodyMatcher,
    required PoseIndex poseIndex,
    required PeopleRepository Function(String kind) peopleRepoForKind,
    DynamicAutoOrganizer? autoOrganizer,
    DateTime Function()? clock,
  }) : _db = db,
       _redetector = redetector,
       _collector = collector,
       _bodyMatcher = bodyMatcher,
       _poseIndex = poseIndex,
       _peopleRepoForKind = peopleRepoForKind,
       _autoOrganizer = autoOrganizer,
       _clock = clock ?? DateTime.now;

  final AppDatabase _db;
  final Redetector _redetector;
  final PersonCollectorService _collector;
  final VerifiedBodyMatcher _bodyMatcher;
  final PoseIndex _poseIndex;
  final PeopleRepository Function(String kind) _peopleRepoForKind;
  final DynamicAutoOrganizer? _autoOrganizer;
  final DateTime Function() _clock;

  // ---- Fingerprint persistence ----------------------------------------------

  Future<IdentityFingerprint?> loadFingerprint(int personId) async =>
      IdentityFingerprint.tryParse(
        await _db.setting(IdentityFingerprint.keyFor(personId)),
      );

  Stream<IdentityFingerprint?> watchFingerprint(int personId) =>
      (_db.select(_db.settings)
            ..where((s) => s.key.equals(IdentityFingerprint.keyFor(personId))))
          .watchSingleOrNull()
          .map((row) => IdentityFingerprint.tryParse(row?.value));

  Future<void> clearFingerprint(int personId) =>
      _db.putSetting(IdentityFingerprint.keyFor(personId), '');

  // ---- Stage 1: Deep Precision Rescan (Face + Body + Pose) ------------------

  Future<DeepRescanReport> runDeepRescan(
    int personId, {
    bool detailedVideos = false,
    void Function(int done, int total, String stage)? onProgress,
    bool Function()? cancelled,
    Future<void> Function()? onStartVideoScan,
  }) async {
    final beforeCounts = await _countFacesAndBodies(personId);
    final media = await _redetector.mediaIdsForPerson(personId);
    final photos = media.photoIds;
    final videos = media.videoIds;

    var processed = 0;
    var failed = 0;
    var wasCancelled = false;

    for (var i = 0; i < photos.length; i++) {
      if (cancelled?.call() ?? false) {
        wasCancelled = true;
        break;
      }
      onProgress?.call(i, photos.length, 'photos');
      try {
        await _redetector.photo(photos[i], RedetectPart.both);
        processed++;
      } catch (_) {
        failed++;
      }
    }
    onProgress?.call(processed, photos.length, 'poses');

    // Rebuild pose features & detailed pose tags for all bodies of this identity
    // (works for both `person` and `character`).
    final bodyIds = await _bodyIdsForPerson(personId);
    final posesUpdated = await _poseIndex.rebuildForBodies(bodyIds);

    // Optional: queue Detailed Video Scan for this person/character's videos.
    var videosQueuedDetailed = 0;
    if (!wasCancelled && detailedVideos && videos.isNotEmpty) {
      final coverage = VideoScanCoverage(_db);
      for (final vid in videos) {
        if (await coverage.requestDetailed(vid)) {
          videosQueuedDetailed++;
        }
      }
      if (videosQueuedDetailed > 0 && onStartVideoScan != null) {
        await onStartVideoScan();
      }
    }

    final afterCounts = await _countFacesAndBodies(personId);
    _collector.invalidateCache(personId);
    _bodyMatcher.invalidateCache();

    // Update lastRescanAtMs if a fingerprint already exists.
    final existing = await loadFingerprint(personId);
    if (existing != null) {
      await _db.putSetting(
        IdentityFingerprint.keyFor(personId),
        jsonEncode(
          existing
              .copyWith(lastRescanAtMs: _clock().millisecondsSinceEpoch)
              .toJson(),
        ),
      );
    }

    return DeepRescanReport(
      photosTotal: photos.length,
      photosProcessed: processed,
      photosFailed: failed,
      videosTotal: videos.length,
      videosQueuedDetailed: videosQueuedDetailed,
      facesBefore: beforeCounts.faces,
      facesAfter: afterCounts.faces,
      bodiesBefore: beforeCounts.bodies,
      bodiesAfter: afterCounts.bodies,
      posesUpdated: posesUpdated,
      cancelled: wasCancelled,
    );
  }

  // ---- Stage 2: Unified Review (Faces + Bodies + Poses) ---------------------

  Future<IdentityReviewReport> buildReviewReport(int personId) async {
    final personRow = await (_db.select(
      _db.persons,
    )..where((p) => p.id.equals(personId))).getSingleOrNull();
    final kind = personRow?.kind ?? 'person';

    // Ensure pose features/tags are up-to-date for this identity's bodies.
    final bodyIds = await _bodyIdsForPerson(personId);
    if (bodyIds.isNotEmpty) {
      await _poseIndex.rebuildForBodies(bodyIds);
    }

    // 1. Face purity & stats
    final purity = await _collector.analyzePurity(personId);
    final faceStatsRow = await _db
        .customSelect(
          '''
          SELECT
            COUNT(*) AS total_faces,
            SUM(CASE WHEN EXISTS (
              SELECT 1 FROM face_confirmations c
              WHERE c.face_id = f.id AND c.person_id = f.person_id
            ) THEN 1 ELSE 0 END) AS confirmed_faces,
            SUM(CASE WHEN f.glint_embedding IS NOT NULL AND f.glint_model_id = 'glintr100@1'
              THEN 1 ELSE 0 END) AS glint_faces
          FROM faces f
          WHERE f.person_id = ?1 AND f.hidden = 0
            AND (f.ownership IS NULL OR f.ownership != 'none')
          ''',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.faces, _db.faceConfirmations},
        )
        .getSingle();

    final totalFaces = faceStatsRow.read<int>('total_faces');
    final confirmedFaces = faceStatsRow.readNullable<int>('confirmed_faces') ?? 0;
    final glintV2Faces = faceStatsRow.readNullable<int>('glint_faces') ?? 0;

    // 2. Bodies review (both person & character)
    final bodyRows = await _db
        .customSelect(
          '''
          SELECT b.id, b.media_id, b.face_id, b.person_id, b.link_method,
                 b.link_confidence, b.crop_path, b.timestamp_ms, b.kpts,
                 b.osnet_v1, b.chest_embedding, b.buttocks_embedding,
                 b.appearance, b.morphology,
                 m.kind AS media_kind,
                 (SELECT GROUP_CONCAT(t.tag) FROM body_pose_tags t WHERE t.body_id = b.id) AS pose_tags,
                 EXISTS (
                   SELECT 1 FROM body_pose_semantics s
                   WHERE s.body_id = b.id AND s.version > 0
                 ) AS has_semantics
          FROM bodies b
          LEFT JOIN faces f ON f.id = b.face_id
          LEFT JOIN media m ON m.id = b.media_id
          WHERE ${bodyOwner('b', 'f')} = ?1
            AND b.hidden = 0
            AND (b.ownership IS NULL OR b.ownership != 'none')
          ORDER BY b.id
          ''',
          variables: [Variable.withInt(personId)],
          readsFrom: {
            _db.bodies,
            _db.faces,
            _db.media,
            _db.bodyPoseTags,
            _db.bodyPoseSemantics,
          },
        )
        .get();

    final totalBodies = bodyRows.length;
    var confirmedBodies = 0;
    var bodiesWithEmbeddings = 0;
    var bodiesWithPoses = 0;
    var bodiesWithPoseSemantics = 0;
    var bodiesMissingPoses = 0;

    // Compute anchor median skin tone (for person) and anchor appearance centroid (for character)
    // from face-linked or manual bodies so we can flag suspicious derived bodies.
    final anchorSkinLabs = <List<double>>[];
    final anchorAppearances = <Float32List>[];
    final tagCounts = <String, int>{};
    final tagCrops = <String, List<String>>{};

    for (final r in bodyRows) {
      final isFaceLinked = r.readNullable<int>('face_id') != null;
      final method = r.readNullable<String>('link_method');
      final isAnchor = isFaceLinked || method == 'manual';
      if (isAnchor) confirmedBodies++;

      final hasEmb =
          r.readNullable<Uint8List>('chest_embedding') != null ||
          r.readNullable<Uint8List>('buttocks_embedding') != null ||
          r.readNullable<Uint8List>('osnet_v1') != null ||
          r.readNullable<Uint8List>('appearance') != null;
      if (hasEmb) bodiesWithEmbeddings++;

      final hasKpts = r.readNullable<String>('kpts') != null;
      if (hasKpts) {
        bodiesWithPoses++;
      } else {
        bodiesMissingPoses++;
      }
      if (r.read<int>('has_semantics') != 0) {
        bodiesWithPoseSemantics++;
      }

      final rawTags = r.readNullable<String>('pose_tags') ?? '';
      final cropPath = r.readNullable<String>('crop_path');
      for (final tag in rawTags.split(',')) {
        if (tag.isEmpty) continue;
        tagCounts[tag] = (tagCounts[tag] ?? 0) + 1;
        if (cropPath != null && cropPath.isNotEmpty) {
          final list = tagCrops.putIfAbsent(tag, () => []);
          if (list.length < 4 && !list.contains(cropPath)) {
            list.add(cropPath);
          }
        }
      }

      if (isAnchor) {
        final lab = _parseSkinLab(r.readNullable<String>('morphology'));
        if (lab != null) anchorSkinLabs.add(lab);
        final app = _parseFloat32(r.readNullable<Uint8List>('appearance'));
        if (app != null) anchorAppearances.add(app);
      }
    }

    final medianSkinLab = _medianLab(anchorSkinLabs);
    final flaggedBodies = <FlaggedBodyItem>[];
    for (final r in bodyRows) {
      final isFaceLinked = r.readNullable<int>('face_id') != null;
      final method = r.readNullable<String>('link_method');
      final isAnchor = isFaceLinked || method == 'manual';
      final rawTags = r.readNullable<String>('pose_tags') ?? '';
      final tags = [
        for (final t in rawTags.split(','))
          if (t.isNotEmpty) t,
      ];

      String? reason;
      if (!isAnchor) {
        // Check if skin tone also mismatches anchor median (CIE76 > 16.0)
        final lab = _parseSkinLab(r.readNullable<String>('morphology'));
        final app = _parseFloat32(r.readNullable<Uint8List>('appearance'));
        if (medianSkinLab != null &&
            lab != null &&
            _cie76(medianSkinLab, lab) > 16.0) {
          reason = 'skin_mismatch';
        } else if (kind == 'character' &&
            app != null &&
            anchorAppearances.isNotEmpty &&
            _maxAppearanceSim(app, anchorAppearances) < 0.45) {
          reason = 'visual_outlier';
        } else {
          reason = 'derived_link';
        }
      } else if (kind == 'person' && !isFaceLinked && medianSkinLab != null) {
        final lab = _parseSkinLab(r.readNullable<String>('morphology'));
        if (lab != null && _cie76(medianSkinLab, lab) > 20.0) {
          reason = 'skin_mismatch';
        }
      }

      if (reason != null) {
        flaggedBodies.add(
          FlaggedBodyItem(
            bodyId: r.read<int>('id'),
            mediaId: r.readNullable<int>('media_id'),
            cropPath: r.readNullable<String>('crop_path'),
            reason: reason,
            linkMethod: method,
            linkConfidence: r.readNullable<double>('link_confidence'),
            isVideo: r.readNullable<String>('media_kind') == 'video',
            timestampMs: r.readNullable<int>('timestamp_ms'),
            poseTags: tags,
          ),
        );
      }
    }

    final sortedTags = tagCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topPoseTags = [
      for (final e in sortedTags.take(12))
        PoseTagSummary(
          tag: e.key,
          count: e.value,
          sampleCropPaths: tagCrops[e.key] ?? const [],
        ),
    ];

    // 3. Media counts + quick video count
    final media = await _redetector.mediaIdsForPerson(personId);
    var quickVideos = 0;
    if (media.videoIds.isNotEmpty) {
      final coverage = VideoScanCoverage(_db);
      for (final vid in media.videoIds) {
        final row = await (_db.select(
          _db.media,
        )..where((m) => m.id.equals(vid))).getSingleOrNull();
        if (row != null && await coverage.mode(row) == VideoScanMode.quick) {
          quickVideos++;
        }
      }
    }

    final existingFp = await loadFingerprint(personId);

    return IdentityReviewReport(
      personId: personId,
      personKind: kind,
      totalFaces: totalFaces,
      confirmedFaces: confirmedFaces,
      glintV2Faces: glintV2Faces,
      purity: purity,
      totalBodies: totalBodies,
      confirmedBodies: confirmedBodies,
      bodiesWithEmbeddings: bodiesWithEmbeddings,
      flaggedBodies: flaggedBodies,
      bodiesWithPoses: bodiesWithPoses,
      bodiesWithPoseSemantics: bodiesWithPoseSemantics,
      bodiesMissingPoses: bodiesMissingPoses,
      topPoseTags: topPoseTags,
      photoCount: media.photoIds.length,
      videoCount: media.videoIds.length,
      quickVideoCount: quickVideos,
      fingerprint: existingFp,
    );
  }

  /// Confirms a single flagged body as belonging to [personId] (`link_method = 'manual'`).
  Future<void> confirmBody(int personId, int bodyId, String kind) async {
    await _peopleRepoForKind(kind).linkBody(bodyId, personId);
    _bodyMatcher.invalidateCache();
  }

  /// Rejects and unlinks a single flagged body from [personId].
  Future<void> rejectBody(int personId, int bodyId, String kind) async {
    await _peopleRepoForKind(kind).rejectBody(bodyId, personId: personId);
    _bodyMatcher.invalidateCache();
  }

  // ---- Stage 3: Confirm All Ground Truth & Build Fingerprint ----------------

  Future<IdentityFingerprint> confirmAndBuildFingerprint(int personId) async {
    final personRow = await (_db.select(
      _db.persons,
    )..where((p) => p.id.equals(personId))).getSingleOrNull();
    if (personRow == null) {
      throw StateError('Identity $personId no longer exists.');
    }
    final kind = personRow.kind;
    final nowMs = _clock().millisecondsSinceEpoch;
    final existing = await loadFingerprint(personId);

    await _db.transaction(() async {
      // 1. Confirm all non-hidden faces of this person/character as ground truth.
      await _db.customUpdate(
        '''
        INSERT OR REPLACE INTO face_confirmations (face_id, person_id, confirmed_at)
        SELECT id, ?1, ?2 FROM faces
        WHERE person_id = ?1 AND hidden = 0
          AND (ownership IS NULL OR ownership != 'none')
        ''',
        variables: [Variable.withInt(personId), Variable.withInt(nowMs)],
        updates: {_db.faceConfirmations},
      );

      // 2. Clear any stale doubtful flags for this identity.
      await _db.customUpdate(
        'DELETE FROM review_doubtful WHERE person_id = ?1',
        variables: [Variable.withInt(personId)],
        updates: {_db.reviewDoubtful},
      );

      // 3. Promote all non-hidden faceless/derived bodies of this identity to manual anchors.
      await _db.customUpdate(
        '''
        UPDATE bodies
        SET link_method = 'manual', link_confidence = 1.0
        WHERE person_id = ?1 AND face_id IS NULL AND hidden = 0
          AND (ownership IS NULL OR ownership != 'none')
        ''',
        variables: [Variable.withInt(personId)],
        updates: {_db.bodies},
      );

      // 4. Keep grouping unlocked so the fingerprint can continue accepting
      //    high-confidence matches while confirmed ground truth stays protected.
      await (_db.update(_db.persons)..where((p) => p.id.equals(personId)))
          .write(const PersonsCompanion(groupingLocked: Value(false)));

      // 5. Bump feedback revision so caches and background active learning stay fresh.
      await _db.putSetting(PeopleRepository.feedbackRevisionKey, '$nowMs');
    });

    // Rebuild pose index for all bodies of this identity so pose tags are current.
    final bodyIds = await _bodyIdsForPerson(personId);
    if (bodyIds.isNotEmpty) {
      await _poseIndex.rebuildForBodies(bodyIds);
    }

    // Gather fresh fingerprint summary metrics.
    final report = await buildReviewReport(personId);
    final morphSummary = await _computeMorphologySummary(personId);

    final fp = IdentityFingerprint(
      personId: personId,
      kind: kind,
      confirmedAtMs: nowMs,
      faceCount: report.totalFaces,
      confirmedFaceCount: report.confirmedFaces,
      bodyCount: report.totalBodies,
      poseCount: report.bodiesWithPoses,
      photoCount: report.photoCount,
      videoCount: report.videoCount,
      hasGlintV2: kind == 'person' ? report.glintV2Faces > 0 : report.totalFaces > 0,
      hasBodyEmbeddings: report.bodiesWithEmbeddings > 0,
      hasPoseSemantics: report.bodiesWithPoseSemantics > 0,
      topPoseTags: [for (final t in report.topPoseTags.take(6)) t.tag],
      skinToneLab: morphSummary.skinToneLab,
      breastSpanMedian: morphSummary.breastSpanMedian,
      buttocksSpanMedian: morphSummary.buttocksSpanMedian,
      lastRescanAtMs: existing?.lastRescanAtMs,
      lastSweepAtMs: existing?.lastSweepAtMs,
      lastSweepAutoFaces: existing?.lastSweepAutoFaces ?? 0,
      lastSweepAutoBodies: existing?.lastSweepAutoBodies ?? 0,
    );

    await _db.putSetting(
      IdentityFingerprint.keyFor(personId),
      jsonEncode(fp.toJson()),
    );
    _collector.invalidateCache(personId);
    _bodyMatcher.invalidateCache();
    return fp;
  }

  // ---- Stage 4: Fingerprint Sweep (Auto-add Almost Certain; rest to Review) -

  Future<FingerprintSweepResult> runFingerprintSweep(int personId) async {
    final personRow = await (_db.select(
      _db.persons,
    )..where((p) => p.id.equals(personId))).getSingleOrNull();
    if (personRow == null) {
      throw StateError('Identity $personId no longer exists.');
    }
    final kind = personRow.kind;
    final peopleRepo = _peopleRepoForKind(kind);

    _collector.invalidateCache(personId);
    _bodyMatcher.invalidateCache();

    // 1. Faces sweep (Photos + Videos) — auto-assign ONLY `almostCertain`.
    final faceSnapshot = await _collector.scanForPerson(personId);
    final almostCertainFaces = faceSnapshot.almostCertain;
    var autoAddedFaces = 0;
    final autoFacePhotoIds = <int>{};
    final autoFaceVideoIds = <int>{};
    final affectedMediaIds = <int>{};

    if (almostCertainFaces.isNotEmpty) {
      final acceptIds = [for (final c in almostCertainFaces) c.faceId];
      final res = await _collector.commitDecisions(
        personId: personId,
        acceptFaceIds: acceptIds,
        rejectFaceIds: const [],
        peopleRepo: peopleRepo,
      );
      autoAddedFaces = res.addedCount;
      affectedMediaIds.addAll(res.affectedMediaIds);
      for (final c in almostCertainFaces) {
        if (c.mediaId == null) continue;
        if (c.isVideo) {
          autoFaceVideoIds.add(c.mediaId!);
        } else {
          autoFacePhotoIds.add(c.mediaId!);
        }
      }
    }

    // 2. Bodies & Exposed sweep (Photos + Videos) — auto-link ONLY strict verified auto-matches.
    var autoLinkedBodies = 0;
    var autoLinkedBodyPhotos = 0;
    var autoLinkedBodyVideos = 0;
    var remainingBodyCandidates = 0;

    if (kind == 'person') {
      final bodyAuto = await _bodyMatcher.applyAutoLinksForPerson(personId);
      autoLinkedBodies = bodyAuto.linkedCount;
      autoLinkedBodyPhotos = bodyAuto.photoCount;
      autoLinkedBodyVideos = bodyAuto.videoCount;
      affectedMediaIds.addAll(bodyAuto.linkedMediaIds);

      final bodySnap = await _bodyMatcher.scanForPerson(personId);
      remainingBodyCandidates = bodySnap.totalCandidates;
    } else {
      // Character body sweep: auto-link only unambiguous faceless character bodies
      // in the exact same video where this character is the sole identified character.
      final charAuto = await _applyCharacterSameVideoBodies(personId);
      autoLinkedBodies = charAuto.linkedCount;
      autoLinkedBodyVideos = charAuto.videoCount;
      affectedMediaIds.addAll(charAuto.linkedMediaIds);
    }

    // Enqueue affected media to background folder sync if configured.
    if (affectedMediaIds.isNotEmpty && _autoOrganizer != null) {
      await _autoOrganizer.enqueueMedia(affectedMediaIds);
    }

    // Re-read remaining face candidates after auto-add so counts are exact.
    final remainingFaceSnap = autoAddedFaces > 0
        ? await _collector.scanForPerson(personId)
        : faceSnapshot;

    // Update saved fingerprint sweep stats.
    final existingFp = await loadFingerprint(personId);
    if (existingFp != null) {
      await _db.putSetting(
        IdentityFingerprint.keyFor(personId),
        jsonEncode(
          existingFp
              .copyWith(
                lastSweepAtMs: _clock().millisecondsSinceEpoch,
                lastSweepAutoFaces: autoAddedFaces,
                lastSweepAutoBodies: autoLinkedBodies,
              )
              .toJson(),
        ),
      );
    }

    return FingerprintSweepResult(
      autoAddedFaces: autoAddedFaces,
      autoAddedFacePhotos: autoFacePhotoIds.length,
      autoAddedFaceVideos: autoFaceVideoIds.length,
      autoLinkedBodies: autoLinkedBodies,
      autoLinkedBodyPhotos: autoLinkedBodyPhotos,
      autoLinkedBodyVideos: autoLinkedBodyVideos,
      remainingLikelyFaces: remainingFaceSnap.likely.length,
      remainingToughFaces: remainingFaceSnap.toughAngles.length,
      remainingRadarClusters: remainingFaceSnap.mergeRadar.length,
      remainingBodyCandidates: remainingBodyCandidates,
    );
  }

  // ---- Internal helpers -----------------------------------------------------

  Future<({int faces, int bodies})> _countFacesAndBodies(int personId) async {
    final row = await _db
        .customSelect(
          '''
          SELECT
            (SELECT COUNT(*) FROM faces f
             WHERE f.person_id = ?1 AND f.hidden = 0
               AND (f.ownership IS NULL OR f.ownership != 'none')) AS faces,
            (SELECT COUNT(*) FROM bodies b LEFT JOIN faces f ON f.id = b.face_id
             WHERE ${bodyOwner('b', 'f')} = ?1 AND b.hidden = 0
               AND (b.ownership IS NULL OR b.ownership != 'none')) AS bodies
          ''',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.faces, _db.bodies},
        )
        .getSingle();
    return (faces: row.read<int>('faces'), bodies: row.read<int>('bodies'));
  }

  Future<List<int>> _bodyIdsForPerson(int personId) async {
    final rows = await _db
        .customSelect(
          '''
          SELECT b.id FROM bodies b LEFT JOIN faces f ON f.id = b.face_id
          WHERE ${bodyOwner('b', 'f')} = ?1 AND b.hidden = 0
            AND (b.ownership IS NULL OR b.ownership != 'none')
          ''',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.bodies, _db.faces},
        )
        .get();
    return [for (final r in rows) r.read<int>('id')];
  }

  Future<({int linkedCount, int videoCount, Set<int> linkedMediaIds})>
  _applyCharacterSameVideoBodies(int characterId) async {
    // Find videos where this character is the ONLY identified character.
    final videoRows = await _db
        .customSelect(
          '''
          SELECT DISTINCT f.media_id
          FROM faces f
          JOIN media m ON m.id = f.media_id
          WHERE f.person_id = ?1 AND f.kind = 'character' AND f.hidden = 0
            AND m.kind = 'video'
            AND NOT EXISTS (
              SELECT 1 FROM faces f2
              WHERE f2.media_id = f.media_id AND f2.kind = 'character'
                AND f2.person_id IS NOT NULL AND f2.person_id != ?1 AND f2.hidden = 0
            )
          ''',
          variables: [Variable.withInt(characterId)],
          readsFrom: {_db.faces, _db.media},
        )
        .get();
    if (videoRows.isEmpty) {
      return (linkedCount: 0, videoCount: 0, linkedMediaIds: const <int>{});
    }
    final soloVideoIds = [for (final r in videoRows) r.read<int>('media_id')];
    final linkedMediaIds = <int>{};
    var linked = 0;

    await _db.transaction(() async {
      for (final vid in soloVideoIds) {
        final candidates = await _db
            .customSelect(
              '''
              SELECT b.id, b.frame_number
              FROM bodies b
              WHERE b.media_id = ?2 AND b.kind = 'character'
                AND b.person_id IS NULL AND b.face_id IS NULL AND b.hidden = 0
                AND (b.ownership IS NULL OR b.ownership != 'none')
                AND NOT EXISTS (
                  SELECT 1 FROM body_rejections r
                  WHERE r.body_id = b.id AND r.person_id = ?1
                )
                AND NOT EXISTS (
                  SELECT 1 FROM faces uf
                  WHERE uf.media_id = b.media_id
                    AND COALESCE(uf.frame_number, -1) = COALESCE(b.frame_number, -1)
                    AND uf.kind = 'character' AND uf.hidden = 0
                    AND uf.person_id IS NULL
                    AND (uf.ownership IS NULL OR uf.ownership != 'none')
                )
                AND NOT ${bodyConflictWithPerson('b.id', '?1')}
                AND NOT ${bodySharesFrameWithPerson('b.id', '?1')}
              ORDER BY b.frame_number, b.score DESC, b.id
              ''',
              variables: [Variable.withInt(characterId), Variable.withInt(vid)],
              readsFrom: {
                _db.bodies,
                _db.faces,
                _db.bodyRejections,
                _db.bodyDistinct,
              },
            )
            .get();
        final usedFrames = <int?>{};
        for (final row in candidates) {
          final frame = row.readNullable<int>('frame_number');
          if (!usedFrames.add(frame)) continue;
          final bodyId = row.read<int>('id');
          final updated = await _db.customUpdate(
            '''
            UPDATE bodies
            SET person_id = ?1, link_method = 'body_session', link_confidence = 0.90
            WHERE id = ?2 AND person_id IS NULL AND face_id IS NULL
            ''',
            variables: [Variable.withInt(characterId), Variable.withInt(bodyId)],
            updates: {_db.bodies},
          );
          if (updated > 0) {
            linked += updated;
            linkedMediaIds.add(vid);
          }
        }
      }
    });
    return (
      linkedCount: linked,
      videoCount: linkedMediaIds.length,
      linkedMediaIds: linkedMediaIds,
    );
  }

  Future<
    ({
      List<double>? skinToneLab,
      double? breastSpanMedian,
      double? buttocksSpanMedian,
    })
  >
  _computeMorphologySummary(int personId) async {
    final rows = await _db
        .customSelect(
          '''
          SELECT b.morphology FROM bodies b LEFT JOIN faces f ON f.id = b.face_id
          WHERE ${bodyOwner('b', 'f')} = ?1 AND b.hidden = 0 AND b.morphology IS NOT NULL
          ''',
          variables: [Variable.withInt(personId)],
          readsFrom: {_db.bodies, _db.faces},
        )
        .get();
    final labs = <List<double>>[];
    final breastSpans = <double>[];
    final buttocksSpans = <double>[];
    for (final r in rows) {
      final raw = r.readNullable<String>('morphology');
      if (raw == null || raw.isEmpty) continue;
      try {
        final m = jsonDecode(raw);
        if (m is! Map) continue;
        final lab = m['skin_tone_lab'];
        if (lab is List &&
            lab.length == 3 &&
            lab.every((v) => v is num && v.isFinite)) {
          labs.add([for (final v in lab) (v as num).toDouble()]);
        }
        final bs = (m['breast_span_ratio'] as num?)?.toDouble();
        if (bs != null && bs.isFinite) breastSpans.add(bs);
        final bts = (m['buttocks_span_ratio'] as num?)?.toDouble();
        if (bts != null && bts.isFinite) buttocksSpans.add(bts);
      } on FormatException {
        /* ignore malformed morphology */
      } on TypeError {
        /* ignore malformed morphology */
      }
    }
    return (
      skinToneLab: _medianLab(labs),
      breastSpanMedian: _medianScalar(breastSpans),
      buttocksSpanMedian: _medianScalar(buttocksSpans),
    );
  }

  static List<double>? _parseSkinLab(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final lab = m['skin_tone_lab'];
      if (lab is List &&
          lab.length == 3 &&
          lab.every((v) => v is num && v.isFinite)) {
        return [for (final v in lab) (v as num).toDouble()];
      }
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
    return null;
  }

  static double _maxAppearanceSim(
    Float32List query,
    List<Float32List> anchors,
  ) {
    var best = 0.0;
    for (final a in anchors) {
      if (a.length != query.length) continue;
      var sim = 0.0;
      for (var i = 0; i < query.length; i++) {
        final prod = query[i] * a[i];
        if (prod > 0) sim += math.sqrt(prod);
      }
      // 80-d outfit descriptor has two unit-norm 40-d regions -> scale to 0..1.
      final norm = query.length == 80 ? sim * 0.5 : sim;
      if (norm > best) best = norm;
    }
    return best;
  }

  static Float32List? _parseFloat32(Uint8List? blob) {
    if (blob == null || blob.isEmpty || (blob.lengthInBytes & 3) != 0) {
      return null;
    }
    final count = blob.lengthInBytes >> 2;
    final view = ByteData.sublistView(blob);
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      out[i] = view.getFloat32(i * 4, Endian.little);
    }
    return out;
  }

  static double? _medianScalar(List<double> values) {
    if (values.isEmpty) return null;
    final s = List<double>.from(values)..sort();
    final mid = s.length >> 1;
    return s.length.isOdd ? s[mid] : (s[mid - 1] + s[mid]) * 0.5;
  }

  static List<double>? _medianLab(List<List<double>> labs) {
    if (labs.isEmpty) return null;
    return [
      _medianScalar([for (final l in labs) l[0]])!,
      _medianScalar([for (final l in labs) l[1]])!,
      _medianScalar([for (final l in labs) l[2]])!,
    ];
  }

  static double _cie76(List<double> a, List<double> b) {
    final dl = a[0] - b[0];
    final da = a[1] - b[1];
    final db = a[2] - b[2];
    return math.sqrt(dl * dl + da * da + db * db);
  }
}
