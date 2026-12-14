import 'dart:convert';

import '../db/app_database.dart';
import '../media/scan_scope.dart';
import 'artifact_context.dart';
import 'action_frames.dart';
import 'dfm_repository.dart';
import 'face_refresh.dart';
import 'ai_media_repository.dart' show AiMediaRepository;

abstract final class SettingKeys {
  static const strictness = 'grouping.strictness';
  static const qualityGate = 'quality.gate';
  static const albumIds = 'scan.albums';
  static const scanBodies = 'scan.bodies';

  /// Albums the user marked as anime/cartoon: scanned for characters (plus clear real faces).
  static const characterAlbumIds = 'scan.character_albums';
  static const scanVideos = 'scan.videos';
  static const videoDurationLimit = 'scan.video_duration_limit';
  static const frameInterval = 'scan.frame_interval';
  static const adaptiveVideoSampling = 'scan.adaptive_video_sampling';
  static const videoScanMode = 'scan.video_mode';
  static const maxSide = 'scan.max_side';
  static const scanActive = 'scan.active';
  static const scanScopeAlbumIds = 'scan.scope_albums';
  static const activeMediaScope = 'scan.active_media_scope';
  static const modelId = 'library.model_id';
  static const lastBackupAt = 'backup.last_at';

  static const autoOrganizeEnabled = 'organization.auto_organize_enabled';
  static const saveSidecarEnabled = 'organization.save_sidecar_enabled';
  static const sharedFolderPolicy = 'organization.shared_folder_policy';
  static const sharedPairMinMedia = 'organization.shared_pair_min_media';
  static const keepOriginalFilenames = 'organization.keep_original_filenames';

  static const peopleFocusMode = 'people.focus_mode';
  static const focusMinFaces = 'people.focus_min_faces';

  /// Show scores as numbers and open Review on the four tabs (a per-phone display choice).
  static const reviewAdvanced = 'review.advanced';

  /// Keys that describe the library itself and travel inside a backup. `scan.active` and anything
  /// about the paired PC stay on this phone.
  static const backedUp = [
    strictness,
    qualityGate,
    albumIds,
    scanBodies,
    characterAlbumIds,
    scanVideos,
    videoDurationLimit,
    frameInterval,
    adaptiveVideoSampling,
    videoScanMode,
    maxSide,
    modelId,
    autoOrganizeEnabled,
    saveSidecarEnabled,
    sharedFolderPolicy,
    sharedPairMinMedia,
    keepOriginalFilenames,
    peopleFocusMode,
    focusMinFaces,
  ];

  static bool isBackedUp(String key) =>
      backedUp.contains(key) ||
      key.startsWith(AiMediaRepository.digestPrefix) ||
      key.startsWith(artifactContextPrefix) ||
      key.startsWith(actionCatalogPrefix) ||
      key.startsWith('video.coverage.') ||
      key.startsWith('video.detail.') ||
      key.startsWith(FaceRefresh.evidencePrefix) ||
      key.startsWith(FaceRefresh.checkedPrefix) ||
      key.startsWith(actionFramePrefix) ||
      key.startsWith(DfmRepository.modelPrefix) ||
      key.startsWith(DfmRepository.facesetPrefix) ||
      key.startsWith('clean_rescan.') ||
      key.startsWith('identity_fingerprint.');
}

const strictnessChoices = ['strict', 'balanced', 'loose'];

const minQualityGate = 0.20;
const maxQualityGate = 0.80;
const defaultQualityGate = 0.40; // face_quality.DEFAULT_MIN_QUALITY on the PC
const defaultMaxSide = 2560;
const maxSideChoices = [1600, 2048, 2560, 3072];

enum VideoScanMode { quick, detailed }

/// How multi-person media items are routed into folders when organizing originals.
enum SharedFolderPolicy {
  smartShared('smart_shared'),
  singleShared('single_shared'),
  primaryOwner('primary_owner'),
  askManually('ask_manually');

  const SharedFolderPolicy(this.wireValue);
  final String wireValue;

  static SharedFolderPolicy fromWire(String? value) => values.firstWhere(
    (v) => v.wireValue == value || v.name == value,
    orElse: () => SharedFolderPolicy.smartShared,
  );
}

const _absent = Object();

/// Everything the user can tune, read as one immutable snapshot.
class SettingsSnapshot {
  const SettingsSnapshot({
    this.strictness = 'balanced',
    this.qualityGate = defaultQualityGate,
    this.albumIds = const [],
    this.scanBodies = true,
    this.characterAlbumIds = const [],
    bool scanVideos = true,
    ScanMediaType? mediaType,
    this.videoDurationLimit = VideoDurationLimit.any,
    this.frameInterval = 1.0,
    this.adaptiveVideoSampling = true,
    this.videoScanMode = VideoScanMode.quick,
    this.maxSide = defaultMaxSide,
    this.scanActive = false,
    this.scanScopeAlbumIds = const [],
    this.activeMediaScope,
    this.modelId,
    this.lastBackupAt,
    this.reviewAdvanced = false,
    this.autoOrganizeEnabled = true,
    this.saveSidecarEnabled = true,
    this.sharedFolderPolicy = SharedFolderPolicy.smartShared,
    this.sharedPairMinMedia = 3,
    this.keepOriginalFilenames = false,
    this.peopleFocusMode = false,
    this.focusMinFaces = 5,
  }) : mediaType =
           mediaType ?? (scanVideos ? ScanMediaType.all : ScanMediaType.photos);

  factory SettingsSnapshot.fromMap(Map<String, String> m) {
    final strictness = m[SettingKeys.strictness];
    final gate = double.tryParse(m[SettingKeys.qualityGate] ?? '');
    final side = int.tryParse(m[SettingKeys.maxSide] ?? '');
    List<String> ids(String key) {
      try {
        final decoded = jsonDecode(m[key] ?? '[]');
        if (decoded is List) return [for (final a in decoded) '$a'];
      } on FormatException {
        /* treated as none chosen */
      }
      return const [];
    }

    final backup = int.tryParse(m[SettingKeys.lastBackupAt] ?? '');
    final focusMin = int.tryParse(m[SettingKeys.focusMinFaces] ?? '');
    final sharedMin = int.tryParse(m[SettingKeys.sharedPairMinMedia] ?? '');
    return SettingsSnapshot(
      strictness: strictnessChoices.contains(strictness)
          ? strictness!
          : 'balanced',
      qualityGate: gate == null
          ? defaultQualityGate
          : gate.clamp(minQualityGate, maxQualityGate).toDouble(),
      albumIds: ids(SettingKeys.albumIds),
      scanBodies: (m[SettingKeys.scanBodies] ?? '1') != '0',
      characterAlbumIds: ids(SettingKeys.characterAlbumIds),
      mediaType: switch (m[SettingKeys.scanVideos]) {
        '0' => ScanMediaType.photos,
        'only' => ScanMediaType.videos,
        _ => ScanMediaType.all,
      },
      videoDurationLimit: _durationLimit(m[SettingKeys.videoDurationLimit]),
      adaptiveVideoSampling: m[SettingKeys.adaptiveVideoSampling] != '0',
      videoScanMode: m[SettingKeys.videoScanMode] == 'detailed'
          ? VideoScanMode.detailed
          : VideoScanMode.quick,
      frameInterval:
          (double.tryParse(m[SettingKeys.frameInterval] ?? '') ?? 1.0).clamp(
            0.25,
            60,
          ),
      maxSide: side == null ? defaultMaxSide : side.clamp(800, 4096),
      scanActive: m[SettingKeys.scanActive] == '1',
      scanScopeAlbumIds: ids(SettingKeys.scanScopeAlbumIds),
      activeMediaScope: _readActiveMediaScope(m[SettingKeys.activeMediaScope]),
      modelId: m[SettingKeys.modelId],
      lastBackupAt: backup == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(backup),
      reviewAdvanced: m[SettingKeys.reviewAdvanced] == '1',
      autoOrganizeEnabled: m[SettingKeys.autoOrganizeEnabled] != '0',
      saveSidecarEnabled: m[SettingKeys.saveSidecarEnabled] != '0',
      sharedFolderPolicy: SharedFolderPolicy.fromWire(
        m[SettingKeys.sharedFolderPolicy],
      ),
      sharedPairMinMedia: sharedMin == null ? 3 : sharedMin.clamp(1, 50),
      keepOriginalFilenames: m[SettingKeys.keepOriginalFilenames] == '1',
      peopleFocusMode: m[SettingKeys.peopleFocusMode] == '1',
      focusMinFaces: focusMin == null ? 5 : focusMin.clamp(2, 50),
    );
  }

  static VideoDurationLimit _durationLimit(String? name) =>
      VideoDurationLimit.values.firstWhere(
        (limit) => limit.name == name,
        orElse: () => VideoDurationLimit.any,
      );

  static ScanMediaScope? _readActiveMediaScope(String? stored) {
    final parts = stored?.split(':');
    if (parts == null || parts.length != 2) return null;
    final type = ScanMediaType.values.where((type) => type.name == parts.first);
    return type.isEmpty
        ? null
        : ScanMediaScope(type: type.single, limit: _durationLimit(parts.last));
  }

  final String
  strictness; // strict | balanced | loose (person_linking.STRICTNESS)
  final double qualityGate; // faces below this quality are not stored
  final List<String>
  albumIds; // MediaStore bucket ids chosen on the Sources screen
  final bool scanBodies;
  final List<String>
  characterAlbumIds; // subset of albumIds marked anime/cartoon
  final ScanMediaType mediaType;
  final VideoDurationLimit videoDurationLimit;
  bool get scanVideos => mediaType != ScanMediaType.photos;
  ScanMediaScope get mediaScope =>
      ScanMediaScope(type: mediaType, limit: videoDurationLimit);
  final double frameInterval;
  final bool adaptiveVideoSampling;
  final VideoScanMode videoScanMode;
  final int maxSide; // long side of the picture sent to the PC
  final bool
  scanActive; // a scan was started and not finished/paused: resume it after a restart
  final List<String> scanScopeAlbumIds;
  final ScanMediaScope? activeMediaScope;
  final String? modelId; // embedding model of this library (never mix models)
  final DateTime? lastBackupAt;

  /// Percentages, link methods and the four-tab Review instead of words and the quick review.
  final bool reviewAdvanced;
  final bool autoOrganizeEnabled;
  final bool saveSidecarEnabled;
  final SharedFolderPolicy sharedFolderPolicy;
  final int sharedPairMinMedia;
  final bool keepOriginalFilenames;
  final bool peopleFocusMode;
  final int focusMinFaces;

  SettingsSnapshot copyWith({
    String? strictness,
    double? qualityGate,
    List<String>? albumIds,
    bool? scanBodies,
    List<String>? characterAlbumIds,
    ScanMediaType? mediaType,
    VideoDurationLimit? videoDurationLimit,
    double? frameInterval,
    bool? adaptiveVideoSampling,
    VideoScanMode? videoScanMode,
    int? maxSide,
    bool? scanActive,
    List<String>? scanScopeAlbumIds,
    Object? activeMediaScope = _absent,
    Object? modelId = _absent,
    Object? lastBackupAt = _absent,
    bool? reviewAdvanced,
    bool? autoOrganizeEnabled,
    bool? saveSidecarEnabled,
    SharedFolderPolicy? sharedFolderPolicy,
    int? sharedPairMinMedia,
    bool? keepOriginalFilenames,
    bool? peopleFocusMode,
    int? focusMinFaces,
  }) => SettingsSnapshot(
    strictness: strictness ?? this.strictness,
    qualityGate: qualityGate ?? this.qualityGate,
    albumIds: albumIds ?? this.albumIds,
    scanBodies: scanBodies ?? this.scanBodies,
    characterAlbumIds: characterAlbumIds ?? this.characterAlbumIds,
    mediaType: mediaType ?? this.mediaType,
    videoDurationLimit: videoDurationLimit ?? this.videoDurationLimit,
    frameInterval: frameInterval ?? this.frameInterval,
    adaptiveVideoSampling: adaptiveVideoSampling ?? this.adaptiveVideoSampling,
    videoScanMode: videoScanMode ?? this.videoScanMode,
    maxSide: maxSide ?? this.maxSide,
    scanActive: scanActive ?? this.scanActive,
    scanScopeAlbumIds: scanScopeAlbumIds ?? this.scanScopeAlbumIds,
    activeMediaScope: identical(activeMediaScope, _absent)
        ? this.activeMediaScope
        : activeMediaScope as ScanMediaScope?,
    modelId: identical(modelId, _absent) ? this.modelId : modelId as String?,
    lastBackupAt: identical(lastBackupAt, _absent)
        ? this.lastBackupAt
        : lastBackupAt as DateTime?,
    reviewAdvanced: reviewAdvanced ?? this.reviewAdvanced,
    autoOrganizeEnabled: autoOrganizeEnabled ?? this.autoOrganizeEnabled,
    saveSidecarEnabled: saveSidecarEnabled ?? this.saveSidecarEnabled,
    sharedFolderPolicy: sharedFolderPolicy ?? this.sharedFolderPolicy,
    sharedPairMinMedia: sharedPairMinMedia ?? this.sharedPairMinMedia,
    keepOriginalFilenames:
        keepOriginalFilenames ?? this.keepOriginalFilenames,
    peopleFocusMode: peopleFocusMode ?? this.peopleFocusMode,
    focusMinFaces: focusMinFaces ?? this.focusMinFaces,
  );
}

/// Typed access to the `settings` table (a key/value store inside the encrypted database).
class AppSettings {
  AppSettings(this._db);

  final AppDatabase _db;

  Future<Map<String, String>> _all() async {
    final rows =
        await (_db.select(_db.settings)..where(
              (s) => s.key.isIn([
                ...SettingKeys.backedUp,
                SettingKeys.scanActive,
                SettingKeys.scanScopeAlbumIds,
                SettingKeys.activeMediaScope,
                SettingKeys.lastBackupAt,
                SettingKeys.reviewAdvanced,
              ]),
            ))
            .get();
    return {for (final r in rows) r.key: r.value};
  }

  Future<SettingsSnapshot> load() async =>
      SettingsSnapshot.fromMap(await _all());

  Stream<SettingsSnapshot> watch() =>
      (_db.select(_db.settings)..where(
            (s) => s.key.isIn([
              ...SettingKeys.backedUp,
              SettingKeys.scanActive,
              SettingKeys.scanScopeAlbumIds,
              SettingKeys.activeMediaScope,
              SettingKeys.lastBackupAt,
              SettingKeys.reviewAdvanced,
            ]),
          ))
          .watch()
          .map(
            (rows) => SettingsSnapshot.fromMap({
              for (final r in rows) r.key: r.value,
            }),
          );

  Future<void> _put(String key, String value) => _db.putSetting(key, value);

  Future<void> setStrictness(String value) {
    assert(strictnessChoices.contains(value));
    return _put(SettingKeys.strictness, value);
  }

  Future<void> setQualityGate(double value) => _put(
    SettingKeys.qualityGate,
    value.clamp(minQualityGate, maxQualityGate).toStringAsFixed(2),
  );

  Future<void> setAlbumIds(Iterable<String> ids) =>
      _put(SettingKeys.albumIds, jsonEncode(ids.toSet().toList()..sort()));

  Future<void> setScanBodies(bool value) =>
      _put(SettingKeys.scanBodies, value ? '1' : '0');

  /// The next explicit scan rescans files whose album was marked or unmarked
  /// (`LibraryRepository.syncAssets` compares each file's `illustrated` flag).
  Future<void> setCharacterAlbumIds(Iterable<String> ids) => _put(
    SettingKeys.characterAlbumIds,
    jsonEncode(ids.toSet().toList()..sort()),
  );

  Future<void> setScanVideos(bool value) =>
      setMediaType(value ? ScanMediaType.all : ScanMediaType.photos);

  Future<void> setMediaType(ScanMediaType type) =>
      _put(SettingKeys.scanVideos, switch (type) {
        ScanMediaType.photos => '0',
        ScanMediaType.all => '1',
        ScanMediaType.videos => 'only',
      });

  Future<void> setVideoDurationLimit(VideoDurationLimit limit) =>
      _put(SettingKeys.videoDurationLimit, limit.name);

  Future<void> setFrameInterval(double value) =>
      _put(SettingKeys.frameInterval, value.clamp(0.25, 60).toString());

  Future<void> setAdaptiveVideoSampling(bool value) =>
      _put(SettingKeys.adaptiveVideoSampling, value ? '1' : '0');

  Future<void> setVideoScanMode(VideoScanMode value) =>
      _put(SettingKeys.videoScanMode, value.name);

  Future<void> setMaxSide(int value) => _put(SettingKeys.maxSide, '$value');

  Future<void> setScanActive(bool value) =>
      _put(SettingKeys.scanActive, value ? '1' : '0');

  Future<void> setScanScopeAlbumIds(Iterable<String> ids) => _put(
    SettingKeys.scanScopeAlbumIds,
    jsonEncode(ids.toSet().toList()..sort()),
  );

  Future<void> setActiveMediaScope(ScanMediaScope? scope) => _put(
    SettingKeys.activeMediaScope,
    scope == null ? '' : '${scope.type.name}:${scope.limit.name}',
  );

  Future<void> setModelId(String value) => _put(SettingKeys.modelId, value);

  Future<void> setReviewAdvanced(bool value) =>
      _put(SettingKeys.reviewAdvanced, value ? '1' : '0');

  Future<void> setAutoOrganizeEnabled(bool value) =>
      _put(SettingKeys.autoOrganizeEnabled, value ? '1' : '0');

  Future<void> setSaveSidecarEnabled(bool value) =>
      _put(SettingKeys.saveSidecarEnabled, value ? '1' : '0');

  Future<void> setSharedFolderPolicy(SharedFolderPolicy value) =>
      _put(SettingKeys.sharedFolderPolicy, value.wireValue);

  Future<void> setSharedPairMinMedia(int value) =>
      _put(SettingKeys.sharedPairMinMedia, '${value.clamp(1, 50)}');

  Future<void> setKeepOriginalFilenames(bool value) =>
      _put(SettingKeys.keepOriginalFilenames, value ? '1' : '0');

  Future<void> setPeopleFocusMode(bool value) =>
      _put(SettingKeys.peopleFocusMode, value ? '1' : '0');

  Future<void> setFocusMinFaces(int value) =>
      _put(SettingKeys.focusMinFaces, '${value.clamp(2, 50)}');

  Future<void> setLastBackupAt(DateTime value) =>
      _put(SettingKeys.lastBackupAt, '${value.millisecondsSinceEpoch}');

  /// Replaces (or removes) a batch of raw keys - used by a backup restore.
  Future<void> putRaw(Map<String, String> values) async {
    await _db.batch((b) {
      b.insertAllOnConflictUpdate(_db.settings, [
        for (final e in values.entries)
          SettingsCompanion.insert(key: e.key, value: e.value),
      ]);
    });
  }

  Future<Map<String, String>> rawBackedUp() async {
    final rows = await _db.select(_db.settings).get();
    final all = {for (final row in rows) row.key: row.value};
    return {
      for (final entry in all.entries)
        if (SettingKeys.isBackedUp(entry.key)) entry.key: entry.value,
    };
  }
}
