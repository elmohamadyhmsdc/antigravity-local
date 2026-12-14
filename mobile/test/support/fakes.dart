import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:antigravity_mobile/app.dart';
import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/analyze.dart';
import 'package:antigravity_mobile/data/api/dtos/external_backup.dart';
import 'package:antigravity_mobile/data/api/dtos/grouping.dart';
import 'package:antigravity_mobile/data/api/dtos/system.dart';
import 'package:antigravity_mobile/data/api/external_backup_api.dart';
import 'package:antigravity_mobile/data/api/mobile_api.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/index/embedding_index.dart';
import 'package:antigravity_mobile/data/media/media_library.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/platform/platform_services.dart';
import 'package:antigravity_mobile/data/secrets/secret_store.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:antigravity_mobile/library_providers.dart';
import 'package:antigravity_mobile/providers.dart';
import 'package:antigravity_mobile/features/reface/reface_media.dart';
import 'package:antigravity_mobile/features/reface/reface_video_trimmer.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

import 'fixtures.dart';
import 'fake_video_controller.dart';

/// A valid 1x1 PNG, so Image.memory has something decodable in widget tests.
final tinyPng = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0xF8,
  0xFF,
  0xFF,
  0xFF,
  0x7F,
  0x00,
  0x09,
  0xFB,
  0x03,
  0xFD,
  0x2A,
  0x86,
  0xE3,
  0x8A,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

const testSession = ServerSession(
  serverId: 'srv_7f3a91c2',
  name: 'RTX-PC',
  host: '192.168.1.20',
  port: 8443,
  fingerprint:
      'ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34',
  token: 'agm_0123456789abcdef0123456789abcdef01234567',
);

class FakeMobileApi implements MobileApi {
  Capabilities capabilities_ = Capabilities.fromJson(
    fixture('Capabilities.idle'),
  );
  ApiException? capabilitiesError;
  ApiException? analyzeError;
  AnalyzeImageResponse analyzeResult = AnalyzeImageResponse.fromJson(
    fixture('AnalyzeImageResponse.two_faces_one_body'),
  );
  final analyzeCalls = <Uint8List>[];
  final analyzeOptions = <AnalyzeOptions>[];

  /// Scripted answers (e.g. one response per photo). Null = [analyzeResult] every time.
  Future<AnalyzeImageResponse> Function(Uint8List jpeg, AnalyzeOptions options)?
  analyzeHandler;

  final groupingCalls = <GroupingPlanRequest>[];
  final groupingBinaryFlags = <bool>[];
  ApiException? groupingError;
  FutureOr<GroupingPlanResponse> Function(GroupingPlanRequest request)?
  groupingHandler;

  @override
  Future<Capabilities> capabilities() async {
    if (capabilitiesError != null) throw capabilitiesError!;
    return capabilities_;
  }

  @override
  Future<Health> health() async => Health.fromJson(fixture('Health.ok'));

  TargetedAnalysisResponse targetedResult = const TargetedAnalysisResponse(
    targetKind: 'body',
    detections: [],
  );

  @override
  Future<TargetedAnalysisResponse> analyzeTargeted(
    Uint8List imageBytes, {
    required String targetKind,
    BBox? roi,
    String? prompt,
    bool highRes = true,
  }) async => targetedResult;

  final glintBatchCalls =
      <({List<Uint8List> crops, List<List<List<double>>?> kps})>[];
  ApiException? glintError;
  FaceEmbeddingsV2Response Function(
    List<Uint8List> crops,
    List<List<List<double>>?> kps,
  )?
  glintHandler;

  @override
  Future<FaceEmbeddingsV2Response> analyzeFaceEmbeddingsV2({
    required List<Uint8List> crops,
    List<List<List<double>>?> kps = const [],
  }) async {
    glintBatchCalls.add((crops: crops, kps: kps));
    if (glintError != null) throw glintError!;
    final handler = glintHandler;
    if (handler != null) return handler(crops, kps);
    return FaceEmbeddingsV2Response(
      modelV2Id: 'glintr100@1',
      embeddings: [
        for (var i = 0; i < crops.length; i++) _unitVec512(500 + i),
      ],
    );
  }

  final poseSemanticsBatchCalls = <List<Uint8List>>[];
  ApiException? poseSemanticsError;
  AnalyzePoseSemanticsResponse Function(List<Uint8List> crops)?
  poseSemanticsHandler;

  @override
  Future<AnalyzePoseSemanticsResponse> analyzePoseSemantics({
    required List<Uint8List> crops,
  }) async {
    poseSemanticsBatchCalls.add(crops);
    if (poseSemanticsError != null) throw poseSemanticsError!;
    final handler = poseSemanticsHandler;
    if (handler != null) return handler(crops);
    return AnalyzePoseSemanticsResponse(
      modelVersion: 1,
      bodies: [
        for (var i = 0; i < crops.length; i++)
          const PoseSemanticsBodyDto(
            tags: ['on_bed', 'ai_kneeling'],
            summary: 'Kneeling on a bed',
          ),
      ],
    );
  }

  final photoEditMaskCalls =
      <({String mode, Offset? point, Rect? roi, int maxMaskSide})>[];
  ApiException? photoEditMaskError;
  FutureOr<PhotoEditMaskResult> Function(
    Uint8List imageBytes, {
    required String mode,
    Offset? point,
    Rect? roi,
    int maxMaskSide,
  })?
  photoEditMaskHandler;
  PhotoEditMaskResult photoEditMaskResult = PhotoEditMaskResult(
    maskPngBytes: tinyPng,
    width: 1,
    height: 1,
    coverage: 0.25,
    matched: true,
  );

  @override
  Future<PhotoEditMaskResult> photoEditMask(
    Uint8List imageBytes, {
    required String mode,
    Offset? point,
    Rect? roi,
    int maxMaskSide = 1024,
  }) async {
    photoEditMaskCalls.add((
      mode: mode,
      point: point,
      roi: roi,
      maxMaskSide: maxMaskSide,
    ));
    if (photoEditMaskError != null) throw photoEditMaskError!;
    final handler = photoEditMaskHandler;
    if (handler != null) {
      return await handler(
        imageBytes,
        mode: mode,
        point: point,
        roi: roi,
        maxMaskSide: maxMaskSide,
      );
    }
    return photoEditMaskResult;
  }

  static Float32List _unitVec512(int seed) {
    final out = Float32List(512);
    var sum = 0.0;
    for (var i = 0; i < 512; i++) {
      final v = math.sin((seed + 1) * (i + 1) * 0.37);
      out[i] = v;
      sum += v * v;
    }
    final inv = 1.0 / math.sqrt(sum);
    for (var i = 0; i < 512; i++) {
      out[i] *= inv;
    }
    return out;
  }

  @override
  Future<AnalyzeImageResponse> analyzeImage(
    Uint8List jpegBytes, {
    String filename = 'photo.jpg',
    AnalyzeOptions options = const AnalyzeOptions(),
  }) async {
    analyzeCalls.add(jpegBytes);
    analyzeOptions.add(options);
    if (analyzeError != null) throw analyzeError!;
    final handler = analyzeHandler;
    if (handler != null) return handler(jpegBytes, options);
    return analyzeResult;
  }

  @override
  Future<List<List<Offset>?>> analyzeOutlines(
    Uint8List jpegBytes,
    List<OutlineTargetDto> targets, {
    String filename = 'photo.jpg',
  }) async => List.filled(targets.length, null);

  final garmentCalls = <List<SensitiveBodyTargetDto>>[];
  AnalyzeGarmentsResponse Function(int count)? garmentsHandler;

  @override
  Future<AnalyzeGarmentsResponse> analyzeGarments(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies, {
    String filename = 'photo.jpg',
  }) async {
    garmentCalls.add(bodies);
    final handler = garmentsHandler;
    if (handler != null) return handler(bodies.length);
    return AnalyzeGarmentsResponse(
      modelVersion: 1,
      bodies: [for (final _ in bodies) const []],
    );
  }

  final markCalls = <({Uint8List reference, List<Uint8List> candidates})>[];
  AnalyzeMarksResponse Function(int count)? marksHandler;

  @override
  Future<AnalyzeMarksResponse> analyzeMarks(
    Uint8List reference,
    List<Uint8List> candidates,
  ) async {
    markCalls.add((reference: reference, candidates: candidates));
    final handler = marksHandler;
    if (handler != null) return handler(candidates.length);
    return AnalyzeMarksResponse(
      results: [
        for (var i = 0; i < candidates.length; i++)
          MarkMatchDto(
            index: i,
            inliers: 0,
            matches: 0,
            inlierRatio: 0,
            mirrored: false,
          ),
      ],
    );
  }

  final sensitiveCalls = <List<SensitiveBodyTargetDto>>[];
  final sensitiveEmbeddingFlags = <bool>[];
  ApiException? sensitiveError;
  FutureOr<AnalyzeSensitiveResponse> Function(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies,
    bool embeddings,
  )?
  sensitiveHandler;
  AnalyzeSensitiveResponse sensitiveResult = const AnalyzeSensitiveResponse(
    modelVersion: 1,
    regions: [],
  );

  @override
  Future<AnalyzeSensitiveResponse> analyzeSensitive(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies, {
    String filename = 'photo.jpg',
    bool embeddings = false,
  }) async {
    sensitiveCalls.add(bodies);
    sensitiveEmbeddingFlags.add(embeddings);
    if (sensitiveError != null) throw sensitiveError!;
    final handler = sensitiveHandler;
    if (handler != null) return await handler(jpegBytes, bodies, embeddings);
    return sensitiveResult;
  }

  @override
  Future<GroupingPlanResponse> groupingPlan(
    GroupingPlanRequest request, {
    bool useBinaryF16 = false,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) throw ApiException.cancelled();
    groupingCalls.add(request);
    groupingBinaryFlags.add(useBinaryF16);
    if (groupingError != null) throw groupingError!;
    final handler = groupingHandler;
    if (handler == null) return GroupingPlanResponse(mode: request.mode);
    final work = Future<GroupingPlanResponse>.sync(() => handler(request));
    if (cancelToken == null) return work;
    work.ignore();
    return Future.any<GroupingPlanResponse>([
      work,
      cancelToken.whenCancel.then<GroupingPlanResponse>(
        (_) => throw ApiException.cancelled(),
      ),
    ]);
  }
}

/// The phone's photo library, made of byte arrays.
class FakeMediaLibrary implements MediaLibrary, VideoMediaLibrary, BackupMediaSource {
  FakeMediaLibrary({
    List<AlbumInfo>? albums,
    Map<String, List<AssetInfo>>? assets,
    Map<String, String>? uris,
    Map<String, File>? files,
  }) : _albums = albums ?? [],
       _assets = assets ?? {},
       uris = uris ?? {},
       files = files ?? {};

  final List<AlbumInfo> _albums;
  final Map<String, List<AssetInfo>> _assets;
  final Map<String, Uint8List> bytes = {};
  final Map<String, String> uris;
  final Map<String, File> files;
  final Set<String> unreadable = {};
  final Map<String, Object> failures = {};
  var access = true;
  final reads = <String>[];
  final maxSides = <int>[];
  var cacheClears = 0;

  @override
  Future<bool> requestBackupAccess() async => access;

  @override
  Stream<List<BackupAssetDescriptor>> allDeviceMedia({int pageSize = 400}) =>
      photos(_assets.keys.toSet(), pageSize: pageSize).map(
        (page) => [for (final asset in page) BackupAssetDescriptor(asset: asset)],
      );

  final backupOpens = <String>[];

  @override
  Future<BackupReadableFile> openRawForBackup(String assetId) async {
    backupOpens.add(assetId);
    final file = files[assetId];
    if (file == null || unreadable.contains(assetId)) {
      return const BackupReadableFile(null, reason: 'File is inaccessible');
    }
    return BackupReadableFile(file, size: await file.length());
  }

  @override
  Future<File?> videoFile(String assetId) async => files[assetId];

  @override
  Future<String?> videoUri(String assetId) async => uris[assetId];

  void addAlbum(AlbumInfo album, List<AssetInfo> assets) {
    _albums.add(album);
    _assets[album.id] = assets;
  }

  /// Photos appear in / disappear from an album (the user took pictures).
  void setAlbum(String id, List<AssetInfo> assets) => _assets[id] = assets;

  @override
  Future<bool> requestAccess() async => access;

  @override
  Future<List<AlbumInfo>> albums() async => _albums;

  @override
  Stream<List<AssetInfo>> photos(
    Set<String> albumIds, {
    int pageSize = 400,
  }) async* {
    for (final id in albumIds) {
      final list = _assets[id] ?? const <AssetInfo>[];
      for (var i = 0; i < list.length; i += pageSize) {
        yield list.sublist(i, math.min(list.length, i + pageSize));
      }
    }
  }

  @override
  Future<Uint8List?> downscaledJpeg(
    String assetId, {
    required int width,
    required int height,
    required int maxSide,
  }) async {
    reads.add(assetId);
    maxSides.add(maxSide);
    if (failures.containsKey(assetId)) {
      throw failures[assetId]!;
    }
    if (unreadable.contains(assetId)) return null;
    return bytes[assetId] ?? Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
  }

  @override
  Future<Uint8List?> thumbnail(
    String assetId, {
    required int width,
    required int height,
    int size = 256,
  }) async => bytes[assetId];

  @override
  Future<Uint8List?> viewerImage(String assetId, {int maxSide = 1800}) async =>
      bytes[assetId];

  @override
  Future<void> clearCache() async => cacheClears++;
}

List<AssetInfo> syntheticAssets(
  int count, {
  int idStart = 1,
  int modifiedAt = 1000,
}) => [
  for (var i = 0; i < count; i++)
    AssetInfo(
      id: 'asset-${idStart + i}',
      width: 1200,
      height: 800,
      modifiedAt: modifiedAt,
      takenAt: modifiedAt + i,
    ),
];

/// Records what the scan asked of the Android foreground service.
class RecordingKeepAlive implements ScanKeepAlive {
  final events = <String>[];

  @override
  Future<void> start({required String title, required String text}) async =>
      events.add('start');

  @override
  Future<void> update(String text) async => events.add('update');

  @override
  Future<void> stop() async => events.add('stop');
}

class FakePairingApi implements PairingApi {
  String fingerprint =
      'ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34ab12cd34';
  ApiException? probeError;
  ApiException? completeError;
  final probeCalls = <(String, int)>[];
  final completeCalls = <Map<String, Object?>>[];

  @override
  Future<String> probeFingerprint(String host, int port) async {
    probeCalls.add((host, port));
    if (probeError != null) throw probeError!;
    return fingerprint;
  }

  @override
  Future<PairResponse> completePairing({
    required String host,
    required int port,
    required String fingerprint,
    required String code,
    required String deviceName,
  }) async {
    completeCalls.add({
      'host': host,
      'port': port,
      'fingerprint': fingerprint,
      'code': code,
      'deviceName': deviceName,
    });
    if (completeError != null) throw completeError!;
    return PairResponse.fromJson(fixture('PairResponse.ok'));
  }
}

class FakePermissions implements PermissionsService {
  FakePermissions([Map<AppPermission, PermissionState>? initial])
    : states =
          initial ??
          {for (final p in AppPermission.values) p: PermissionState.denied};

  final Map<AppPermission, PermissionState> states;
  final requested = <AppPermission>[];
  var settingsOpened = 0;
  PermissionState onRequest = PermissionState.granted;

  @override
  Future<Map<AppPermission, PermissionState>> status() async => Map.of(states);

  @override
  Future<PermissionState> request(AppPermission permission) async {
    requested.add(permission);
    states[permission] = onRequest;
    return onRequest;
  }

  @override
  Future<bool> openSettings() async {
    settingsOpened++;
    return true;
  }
}

class FakePhotoPicker implements PhotoPicker {
  Uint8List? photo;
  var picks = 0;

  @override
  Future<Uint8List?> pickPhoto({int maxSide = 2560}) async {
    picks++;
    return photo;
  }
}

/// Everything a widget test needs: an in-memory database and fakes for every platform seam.
class TestEnv {
  TestEnv({this.session, FakeMobileApi? api})
    : api = api ?? FakeMobileApi(),
      db = AppDatabase(NativeDatabase.memory()),
      secrets = MemorySecretStore(),
      pairing = FakePairingApi(),
      permissions = FakePermissions(),
      picker = FakePhotoPicker(),
      tmp = Directory.systemTemp.createTempSync('ag_env_'),
      library = FakeMediaLibrary(),
      index = InMemoryEmbeddingIndex() {
    files = FileStore(Directory('${tmp.path}/crops'));
  }

  final ServerSession? session;
  final FakeMobileApi api;
  final AppDatabase db;
  final MemorySecretStore secrets;
  final FakePairingApi pairing;
  final FakePermissions permissions;
  final FakePhotoPicker picker;
  final Directory tmp;
  final FakeMediaLibrary library;
  final InMemoryEmbeddingIndex index;
  late final FileStore files;
  Future<RefaceTarget?> Function()? targetPicker;
  RefaceMediaSource? lastTargetSource;
  List<XFile> sourceMedia = [];
  final sampledVideoRanges =
      <({String path, Duration? start, Duration? end, int count})>[];
  FakeTrimVideoController? trimController;
  Future<List<Uint8List>> Function(File, Duration?, Duration?)? videoSampler;

  List<Override> get overrides => [
    databaseProvider.overrideWithValue(db),
    secretStoreProvider.overrideWithValue(secrets),
    initialSessionProvider.overrideWithValue(session),
    pairingApiProvider.overrideWithValue(pairing),
    mobileApiProvider.overrideWith(
      (ref) => ref.watch(sessionProvider) == null ? null : api,
    ),
    permissionsServiceProvider.overrideWithValue(permissions),
    photoPickerProvider.overrideWithValue(picker),
    refaceTargetPickerProvider.overrideWithValue((source) async {
      lastTargetSource = source;
      if (targetPicker != null) return targetPicker!();
      final photo = await picker.pickPhoto();
      return photo == null ? null : RefaceTarget.photo(photo);
    }),
    refaceVideoControllerProvider.overrideWithValue(
      (file) => trimController = FakeTrimVideoController(file),
    ),
    refaceSourcePickerProvider.overrideWithValue((_) async => sourceMedia),
    refaceVideoFramesProvider.overrideWithValue((
      file, {
      start,
      end,
      count = 12,
    }) async {
      sampledVideoRanges.add((
        path: file.path,
        start: start,
        end: end,
        count: count,
      ));
      return videoSampler == null ? [tinyPng] : videoSampler!(file, start, end);
    }),
    deviceNameProvider.overrideWith((ref) async => 'Test phone'),
    fileStoreProvider.overrideWithValue(files),
    mediaLibraryProvider.overrideWithValue(library),
    embeddingIndexProvider.overrideWithValue(index),
    scanKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    externalBackupKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    glintKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    poseSemanticsKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    pcTaskQueueKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    folderSyncKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    feedbackKeepAliveProvider.overrideWithValue(const NoKeepAlive()),
    autoResumeScanProvider.overrideWithValue(false),
  ];

  Future<SettingsSnapshot> settingsSnapshot() => AppSettings(db).load();

  Future<void> pump(
    WidgetTester tester, {
    List<Override> extra = const [],
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      ProviderScope(overrides: [...overrides, ...extra], child: const App()),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> dispose(WidgetTester tester) async {
    // unmount first so the polling provider cancels its timer, then close the database
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }
}

class FakeExternalBackupApi extends ExternalBackupApi {
  FakeExternalBackupApi() : super(Dio());

  static const drive = BackupDrive(
    letter: 'X', label: 'Archive', fileSystem: 'FAT32',
    totalBytes: 16 << 30, freeBytes: 8 << 30,
    isSystem: true, hasExistingBackup: true, maxFileBytes: 4294967295,
  );
  final plans = <BackupPlanItem>[];
  final planBatches = <List<BackupPlanItem>>[];
  final requests = <String>[];
  final uploads = <String>[];
  final unreadable = <String>[];
  final planStatus = <String, String>{};
  final uploadFailures = <String, Object>{};
  final offsets = <String, int>{};
  final reportedOffsets = <String, int>{};
  Future<void> Function(String key)? duringUpload;
  int finalized = 0;
  int archives = 0;

  @override
  Future<List<BackupDrive>> listDrives({String rootFolder = ExternalBackupApi.defaultRoot}) async =>
      [drive];

  @override
  Future<PcBackupRun> startOrResumeRun({
    required String drive, required String rootFolder, required String requestId,
  }) async {
    requests.add('$drive/$rootFolder/$requestId');
    return const PcBackupRun('pc-run', 'running', {});
  }

  @override
  Future<List<BackupPlanResult>> planBatch(String id, List<BackupPlanItem> items) async {
    planBatches.add(List.of(items));
    plans.addAll(items);
    return [
      for (final item in items)
        BackupPlanResult(
          itemKey: item.assetId, assetId: item.assetId,
          status: planStatus[item.assetId] ?? 'need_upload',
          targetPath: item.targetPath, offset: offsets[item.assetId] ?? 0,
        ),
    ];
  }

  @override
  Future<void> uploadFileResumable(
    String id, String key, File file, {
    required String sha256, required int size, int offset = 0,
    FutureOr<void> Function(int)? onOffset, CancelToken? cancelToken,
  }) async {
    uploads.add(key);
    reportedOffsets[key] = offset;
    await duringUpload?.call(key);
    if (cancelToken?.isCancelled ?? false) {
      throw const ExternalBackupException(null, 'cancel', 'Cancelled');
    }
    final error = uploadFailures[key];
    if (error != null) throw error;
    await onOffset?.call(size);
  }

  @override
  Future<void> recordUnreadable(String id, BackupPlanItem item, String reason) async {
    unreadable.add(item.assetId);
  }

  @override
  Future<PcBackupRun> finalize(String id) async {
    finalized++;
    return PcBackupRun(id, unreadable.isEmpty ? 'completed' : 'completed_with_errors', {});
  }

  @override
  Future<void> uploadDbBackup(String id, File file, {CancelToken? cancelToken}) async {
    if (!await file.exists()) throw StateError('Expected database archive');
    archives++;
  }
}
