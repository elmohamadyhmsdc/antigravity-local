import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui';

import 'package:dio/dio.dart';

import 'api_exception.dart';
import 'action_api.dart';
import 'equipment_api.dart';
import 'bulk_transfer.dart';
import 'dtos/analyze.dart';
import 'dtos/grouping.dart';
import 'dtos/json_util.dart';
import 'dtos/system.dart';
import 'pinned_http.dart';
import 'dtos/jobs.dart';
import 'video_api.dart';
import 'studio_api.dart';
import 'external_backup_api.dart';
import 'resource_api.dart';
import 'dtos/resources.dart';
import 'dtos/targeted.dart';

export 'dtos/targeted.dart';

/// The PC a phone is paired with, and the secret that proves it.
class ServerSession {
  const ServerSession({
    required this.serverId,
    required this.name,
    required this.host,
    required this.port,
    required this.fingerprint,
    required this.token,
  });

  final String serverId;
  final String name;
  final String host;
  final int port;
  final String fingerprint;
  final String token;

  ServerSession copyWith({String? name, String? host, int? port}) =>
      ServerSession(
        serverId: serverId,
        name: name ?? this.name,
        host: host ?? this.host,
        port: port ?? this.port,
        fingerprint: fingerprint,
        token: token,
      );
}

/// Decoded response from `POST /v1/analyze/photo_edit_mask`.
class PhotoEditMaskResult {
  const PhotoEditMaskResult({
    required this.maskPngBytes,
    required this.width,
    required this.height,
    required this.coverage,
    required this.matched,
  });

  final Uint8List maskPngBytes;
  final int width;
  final int height;
  final double coverage;
  final bool matched;

  factory PhotoEditMaskResult.fromJson(Map<String, dynamic> json) {
    final width = integer(json, 'width', 'photo_edit_mask');
    final height = integer(json, 'height', 'photo_edit_mask');
    if (width < 1 || height < 1) {
      throw const FormatException('photo_edit_mask: invalid dimensions');
    }
    final b64 = field<String>(json, 'mask_png_b64', 'photo_edit_mask');
    return PhotoEditMaskResult(
      maskPngBytes: base64Decode(b64),
      width: width,
      height: height,
      coverage: number(json, 'coverage', 'photo_edit_mask'),
      matched: field<bool>(json, 'matched', 'photo_edit_mask'),
    );
  }
}

/// Calls the paired PC needs (all authenticated except [health]).
abstract interface class MobileApi {
  Future<Health> health();
  Future<Capabilities> capabilities();
  Future<AnalyzeImageResponse> analyzeImage(
    Uint8List jpegBytes, {
    String filename = 'photo.jpg',
    AnalyzeOptions options = const AnalyzeOptions(),
  });

  /// POST /v1/analyze/outlines - compute exact outlines for existing boxes without re-running detection.
  Future<List<List<Offset>?>> analyzeOutlines(
    Uint8List jpegBytes,
    List<OutlineTargetDto> targets, {
    String filename = 'photo.jpg',
  });

  /// POST /v1/analyze/garments - raw garment-tag scores per body (roadmap Phase 7). [bodies] are the stored
  /// boxes in image pixels. Evidence for labelling only; no tag is a filter.
  Future<AnalyzeGarmentsResponse> analyzeGarments(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies, {
    String filename = 'photo.jpg',
  });

  /// POST /v1/analyze/sensitive - exposed / covered body-part regions for a photo scanned before
  /// `return_sensitive` existed. [bodies] are the stored boxes in image pixels.
  Future<AnalyzeSensitiveResponse> analyzeSensitive(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies, {
    String filename = 'photo.jpg',
    bool embeddings = false,
  });

  /// POST /v1/analyze/marks - matches a marked tattoo patch against candidate patches (OpenCV on the PC,
  /// nothing stored). One answer per candidate, in order.
  Future<AnalyzeMarksResponse> analyzeMarks(
    Uint8List reference,
    List<Uint8List> candidates,
  );

  /// POST /v1/grouping/plan - a pure function on the PC (nothing is stored there).
  Future<GroupingPlanResponse> groupingPlan(
    GroupingPlanRequest request, {
    bool useBinaryF16 = false,
    CancelToken? cancelToken,
  });

  /// POST /v1/analyze/targeted - on-demand high-accuracy detection for bodies, areas, faces, and objects.
  Future<TargetedAnalysisResponse> analyzeTargeted(
    Uint8List imageBytes, {
    required String targetKind,
    BBox? roi,
    String? prompt,
    bool highRes = true,
  });

  /// POST /v1/analyze/face_embeddings_v2 - batched GlintR100 embeddings from 1..64 face crops.
  Future<FaceEmbeddingsV2Response> analyzeFaceEmbeddingsV2({
    required List<Uint8List> crops,
    List<List<List<double>>?> kps = const [],
  });

  /// POST /v1/analyze/pose_semantics - batched Florence-2 semantic tags/summary from 1..16 body crops.
  Future<AnalyzePoseSemanticsResponse> analyzePoseSemantics({
    required List<Uint8List> crops,
  });

  /// POST /v1/analyze/photo_edit_mask - smart person silhouette or pixel-precise watermark stroke mask.
  Future<PhotoEditMaskResult> photoEditMask(
    Uint8List imageBytes, {
    required String mode,
    Offset? point,
    Rect? roi,
    int maxMaskSide = 1024,
  });
}

/// The calls made before a token exists.
abstract interface class PairingApi {
  /// The fingerprint of whatever certificate [host]:[port] presents (to be confirmed by the user).
  Future<String> probeFingerprint(String host, int port);

  Future<PairResponse> completePairing({
    required String host,
    required int port,
    required String fingerprint,
    required String code,
    required String deviceName,
  });
}

ApiException _toApiException(Object error) {
  if (error is ApiException) return error;
  if (error is DioException) {
    final response = error.response;
    if (response != null) {
      final retryAfter = int.tryParse(
        response.headers.value('retry-after') ?? '',
      );
      return ApiException.fromEnvelope(
        response.statusCode ?? 500,
        response.data,
        retryAfter: retryAfter == null ? null : Duration(seconds: retryAfter),
      );
    }
    switch (error.type) {
      case DioExceptionType.cancel:
        return ApiException.cancelled();
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return ApiException.timeout();
      case DioExceptionType.badCertificate:
        return ApiException.certificate();
      default:
        break;
    }
    final inner = error.error;
    if (inner is HandshakeException || inner is TlsException) {
      return ApiException.certificate();
    }
    if (inner is SocketException) {
      return ApiException.network(
        'Could not reach the PC. Is the server running and is this phone on the same Wi-Fi? (${inner.osError?.message ?? inner.message})',
      );
    }
    return ApiException.network(error.message ?? 'Network error');
  }
  if (error is FormatException) return ApiException.badResponse(error.message);
  return ApiException.network('$error');
}

/// A pooled keep-alive connection the PC, Wi-Fi radio, or NAT already dropped: dart:io only
/// notices when the next request fails on the dead socket. Nothing reached the server, so
/// retrying once on a fresh TLS socket heals the drop invisibly.
bool isStaleConnectionError(Object error) {
  if (error is! DioException) return false;
  if (error.type == DioExceptionType.badCertificate ||
      error.type == DioExceptionType.cancel) {
    return false;
  }
  final inner = error.error;
  if (inner is HandshakeException) return false;
  if (inner is HttpException) {
    final msg = inner.message.toLowerCase();
    return msg.contains('connection closed') ||
        msg.contains('connection reset') ||
        msg.contains('broken pipe') ||
        msg.contains('connection terminated');
  }
  if (inner is SocketException) {
    final msg = '${inner.message} ${inner.osError?.message ?? ''}'
        .toLowerCase();
    return msg.contains('connection reset') ||
        msg.contains('broken pipe') ||
        msg.contains('software caused connection abort') ||
        msg.contains('connection closed') ||
        msg.contains('eof');
  }
  if (inner is TlsException) {
    final msg = inner.message.toLowerCase();
    return msg.contains('connection closed') ||
        msg.contains('bad file descriptor');
  }
  return false;
}

Future<T> _guard<T>(Future<T> Function() call) async {
  try {
    try {
      return await call();
    } catch (e) {
      if (!isStaleConnectionError(e)) rethrow;
      return await call();
    }
  } catch (e) {
    throw _toApiException(e);
  }
}

Map<String, dynamic> _json(Response<dynamic> response) {
  final data = response.data;
  if (data is Map<String, dynamic>) return data;
  throw ApiException.badResponse('expected a JSON object');
}

class HttpMobileApi
    implements
        MobileApi,
        VideoApi,
        VideoFrameApi,
        VideoTransferProgressApi,
        StudioApi,
        ResourceApi,
        EquipmentApi,
        ActionMatchApi {
  HttpMobileApi(
    this.session, {
    Dio? dio,
    Duration connectTimeout = const Duration(seconds: 8),
    this.onRecoverConnection,
  }) : _dio =
           dio ??
           createPinnedDio(
             host: session.host,
             port: session.port,
             fingerprint: session.fingerprint,
             token: session.token,
             connectTimeout: connectTimeout,
           );

  ServerSession session;
  final Dio _dio;
  final Future<bool> Function()? onRecoverConnection;

  /// Wraps every API call with automatic stale-socket healing (reset transport +
  /// retry once) and optional silent endpoint recovery if the PC's IP changed or
  /// the Wi-Fi link briefly dropped.
  Future<T> _guard<T>(
    Future<T> Function() call, {
    bool allowRecovery = true,
  }) async {
    try {
      try {
        return await call();
      } catch (e) {
        if (isStaleConnectionError(e)) {
          resetTransport();
          return await call();
        }
        rethrow;
      }
    } catch (e) {
      final apiError = _toApiException(e);
      final recover = onRecoverConnection;
      if (allowRecovery &&
          apiError.isOffline &&
          !apiError.isCancelled &&
          recover != null) {
        var recovered = false;
        try {
          recovered = await recover();
        } on Object {
          recovered = false;
        }
        if (recovered) {
          try {
            return await call();
          } catch (retryError) {
            throw _toApiException(retryError);
          }
        }
      }
      throw apiError;
    }
  }

  ExternalBackupApi get externalBackup => ExternalBackupApi(_dio);

  void close() => _dio.close(force: false);

  @override
  Future<Map<String, double?>> compareActions({
    required String kind,
    required List<Map<String, dynamic>> query,
    required List<({String id, List<Map<String, dynamic>> frames})> candidates,
    bool allowMirror = false,
  }) => _guard(() async {
    if (candidates.isEmpty || candidates.length > 64) {
      throw const FormatException('Choose1–64 action candidates.');
    }
    final response = _json(
      await _dio.post(
        '/v1/actions/match',
        data: {
          'kind': kind,
          'query': query,
          'allow_mirror': allowMirror,
          'candidates': [
            for (final c in candidates) {'id': c.id, 'frames': c.frames},
          ],
        },
      ),
    );
    if (response['version'] != 1 ||
        response['method'] != 'pose_geometry_temporal_v1' ||
        response['matches'] is! List) {
      throw const FormatException('Unknown action matcher response');
    }
    final expected = candidates.map((c) => c.id).toSet();
    final result = <String, double?>{};
    for (final raw in response['matches'] as List) {
      if (raw is! Map ||
          raw['id'] is! String ||
          !expected.contains(raw['id']) ||
          result.containsKey(raw['id'])) {
        throw const FormatException('Action candidate IDs do not match');
      }
      final score = raw['score'];
      if (score != null &&
          (score is! num || !score.isFinite || score < 0 || score > 1)) {
        throw const FormatException('Invalid action similarity');
      }
      result[raw['id'] as String] = (score as num?)?.toDouble();
    }
    if (result.length != expected.length) {
      throw const FormatException('Missing action comparisons');
    }
    return result;
  });

  @override
  Future<ResourceSnapshot> resources() => _guard(() async {
    final response = await _dio.get('/v1/resources');
    return ResourceSnapshot.fromJson(_json(response));
  });

  void resetTransport() {
    final old = _dio.httpClientAdapter;
    _dio.httpClientAdapter = pinnedHttpAdapter(session.fingerprint);
    old.close(force: false);
  }

  void relocate(ServerSession next) {
    if (next.serverId != session.serverId ||
        next.token != session.token ||
        next.fingerprint.toLowerCase() != session.fingerprint.toLowerCase()) {
      throw StateError('Reconnection cannot change a paired PC identity.');
    }
    session = next;
    _dio.options.baseUrl = baseUrl(next.host, next.port);
    resetTransport();
  }

  @override
  String get serverId => session.serverId;

  @override
  Future<({bool exists, int offset})> blobOffset(String sha256) =>
      _guard(() async {
        final r = await _dio.head(
          '/v1/blobs/$sha256',
          options: Options(validateStatus: (s) => s == 200 || s == 404),
        );
        final exists = r.statusCode == 200;
        final offset = int.tryParse(
          r.headers.value(exists ? 'content-length' : 'upload-offset') ?? '',
        );
        if (offset == null || offset < 0) {
          throw const FormatException('Invalid upload offset');
        }
        return (exists: exists, offset: offset);
      });

  @override
  Future<int> uploadChunk(
    String sha256,
    Uint8List bytes,
    int offset,
    int total,
  ) => uploadVideoChunk(sha256, bytes, offset, total, onProgress: (_) {});

  @override
  Future<int> uploadVideoChunk(
    String sha256,
    Uint8List bytes,
    int offset,
    int total, {
    required void Function(int sent) onProgress,
  }) => _guard(() async {
    final r = await _dio.put(
      '/v1/blobs/$sha256',
      data: binaryUploadBody(bytes),
      onSendProgress: (sent, _) => onProgress(sent),
      options: Options(
        contentType: 'application/octet-stream',
        // A 4 MiB chunk on a dropped Wi-Fi link must fail fast so the retry resumes from
        // Upload-Offset, instead of waiting out the 5-minute default.
        sendTimeout: const Duration(seconds: 90),
        headers: {
          Headers.contentLengthHeader: bytes.length,
          'Content-Range': 'bytes $offset-${offset + bytes.length - 1}/$total',
        },
        // 408 upload_stalled and 409 offset_mismatch both carry the offset to resume from.
        validateStatus: (s) =>
            s == 201 || s == 202 || s == 204 || s == 408 || s == 409,
      ),
    );
    if (r.statusCode == 204 || r.statusCode == 201) return total;
    final next = int.tryParse(r.headers.value('upload-offset') ?? '');
    if (next == null || next < 0 || next > total) {
      throw const FormatException('Invalid upload offset');
    }
    return next;
  });

  @override
  Future<VideoJobStatus> createVideoJob(Map<String, dynamic> request) => _guard(
    () async => VideoJobStatus.fromJson(
      _json(await _dio.post('/v1/jobs', data: request)),
    ),
  );

  @override
  Future<VideoJobStatus> videoJob(String id) => _guard(
    () async => VideoJobStatus.fromJson(
      _json(await _dio.get('/v1/jobs/${Uri.encodeComponent(id)}')),
    ),
  );

  @override
  Future<VideoFrameBatch> videoFrames(String id, {required int cursor}) =>
      _guard(
        () async => VideoFrameBatch.fromJson(
          _json(
            await _dio.get(
              '/v1/jobs/${Uri.encodeComponent(id)}/frames',
              queryParameters: {'cursor': cursor, 'limit': 8},
            ),
          ),
          cursor: cursor,
        ),
      );

  @override
  Future<VideoJobStatus> controlVideoJob(
    String id, {
    required bool resume,
  }) => _guard(
    () async => VideoJobStatus.fromJson(
      _json(
        await _dio.post(
          '/v1/jobs/${Uri.encodeComponent(id)}/${resume ? 'resume' : 'stop'}',
        ),
      ),
    ),
  );

  @override
  Future<VideoResultFile> videoResult(String id) => _guard(() async {
    final json = _json(
      await _dio.get('/v1/jobs/${Uri.encodeComponent(id)}/result'),
    );
    final files = json['files'];
    if (files is! List || files.length != 1) {
      throw const FormatException('Expected one video result');
    }
    return VideoResultFile.fromJson(
      Map<String, dynamic>.from(files.single as Map),
    );
  });

  @override
  Future<void> downloadVideoResult(String id, File target) => _guard(() async {
    await downloadResumableFile(
      _dio,
      '/v1/jobs/${Uri.encodeComponent(id)}/result/detections.ndjson',
      target,
    );
  });

  @override
  Future<void> downloadVideoWithProgress(
    String id,
    File target, {
    required void Function(int received) onProgress,
  }) => _guard(() async {
    await downloadResumableFile(
      _dio,
      '/v1/jobs/${Uri.encodeComponent(id)}/result/detections.ndjson',
      target,
      onProgress: onProgress,
    );
  });

  @override
  Future<void> deleteVideoJob(String id) => _guard(() async {
    await _dio.delete('/v1/jobs/${Uri.encodeComponent(id)}');
  });

  @override
  Future<StudioJobStatus> createStudioJob(Map<String, dynamic> request) =>
      _guard(
        () async => StudioJobStatus.fromJson(
          _json(await _dio.post('/v1/jobs', data: request)),
        ),
      );

  @override
  Future<StudioJobStatus> studioJob(String id) => _guard(
    () async => StudioJobStatus.fromJson(
      _json(await _dio.get('/v1/jobs/${Uri.encodeComponent(id)}')),
    ),
  );

  @override
  Future<StudioJobStatus> controlStudioJob(
    String id, {
    required bool resume,
  }) => _guard(
    () async => StudioJobStatus.fromJson(
      _json(
        await _dio.post(
          '/v1/jobs/${Uri.encodeComponent(id)}/${resume ? 'resume' : 'stop'}',
        ),
      ),
    ),
  );

  @override
  Stream<StudioJobStatus> studioEvents(String id) async* {
    final cancel = CancelToken();
    try {
      final response = await _guard(
        () => _dio.get<ResponseBody>(
          '/v1/jobs/${Uri.encodeComponent(id)}/events',
          cancelToken: cancel,
          options: Options(
            responseType: ResponseType.stream,
            receiveTimeout: const Duration(seconds: 45),
          ),
        ),
      );
      final lines = response.data!.stream
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (line.startsWith('data: ')) {
          yield StudioJobStatus.fromJson(
            jsonDecode(line.substring(6)) as Map<String, dynamic>,
          );
        }
      }
    } catch (e) {
      throw _toApiException(e);
    } finally {
      cancel.cancel();
    }
  }

  @override
  Future<StudioResultFile> studioResult(String id) => _guard(() async {
    final json = _json(
      await _dio.get('/v1/jobs/${Uri.encodeComponent(id)}/result'),
    );
    final files = json['files'];
    if (files is! List || files.length != 1 || files.single is! Map) {
      throw const FormatException('Expected one Studio result');
    }
    return StudioResultFile.fromJson({
      ...Map<String, dynamic>.from(files.single as Map),
      'meta': json['meta'] ?? const <String, dynamic>{},
    });
  });

  @override
  Future<void> downloadStudioResult(
    String id,
    String name,
    File target,
  ) => _guard(() async {
    await downloadResumableFile(
      _dio,
      '/v1/jobs/${Uri.encodeComponent(id)}/result/${Uri.encodeComponent(name)}',
      target,
    );
  });

  @override
  Future<Health> health() => _guard(
    () async => Health.fromJson(
      _json(
        await _dio.get(
          '/v1/health',
          options: Options(
            headers: {'Authorization': null},
            receiveTimeout: const Duration(seconds: 5),
          ),
        ),
      ),
    ),
    allowRecovery: false,
  );

  @override
  Future<Capabilities> capabilities() => _guard(
    () async => Capabilities.fromJson(
      _json(
        await _dio.get(
          '/v1/capabilities',
          options: Options(receiveTimeout: const Duration(seconds: 15)),
        ),
      ),
    ),
    allowRecovery: false,
  );

  @override
  Future<AnalyzeImageResponse> analyzeImage(
    Uint8List jpegBytes, {
    String filename = 'photo.jpg',
    AnalyzeOptions options = const AnalyzeOptions(),
  }) {
    return _guard(() async {
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          jpegBytes,
          filename: filename,
          contentType: DioMediaType('image', 'jpeg'),
        ),
        'options': jsonEncode(options.toJson()),
      });
      final response = await _dio.post('/v1/analyze/image', data: form);
      return AnalyzeImageResponse.fromJson(_json(response));
    });
  }

  @override
  Future<TargetedAnalysisResponse> analyzeTargeted(
    Uint8List imageBytes, {
    required String targetKind,
    BBox? roi,
    String? prompt,
    bool highRes = true,
  }) {
    return _guard(() async {
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          imageBytes,
          filename: 'photo.jpg',
          contentType: DioMediaType('image', 'jpeg'),
        ),
        'target_kind': targetKind,
        if (roi != null) 'roi': jsonEncode(roi.toJson()),
        if (prompt != null && prompt.isNotEmpty) 'prompt': prompt,
        'high_res': highRes,
      });
      final response = await _dio.post('/v1/analyze/targeted', data: form);
      return TargetedAnalysisResponse.fromJson(_json(response));
    });
  }

  @override
  Future<FaceEmbeddingsV2Response> analyzeFaceEmbeddingsV2({
    required List<Uint8List> crops,
    List<List<List<double>>?> kps = const [],
  }) {
    return _guard(() async {
      if (crops.isEmpty || crops.length > 64) {
        throw const FormatException('Send between 1 and 64 face crops.');
      }
      final form = FormData();
      for (var i = 0; i < crops.length; i++) {
        form.files.add(
          MapEntry(
            'crops',
            MultipartFile.fromBytes(
              crops[i],
              filename: 'face_$i.jpg',
              contentType: DioMediaType('image', 'jpeg'),
            ),
          ),
        );
      }
      if (kps.isNotEmpty) {
        form.fields.add(MapEntry('kps', jsonEncode(kps)));
      }
      final response = await _dio.post(
        '/v1/analyze/face_embeddings_v2',
        data: form,
      );
      return FaceEmbeddingsV2Response.fromJson(_json(response));
    });
  }

  @override
  Future<AnalyzePoseSemanticsResponse> analyzePoseSemantics({
    required List<Uint8List> crops,
  }) {
    return _guard(() async {
      if (crops.isEmpty || crops.length > 16) {
        throw const FormatException('Send between 1 and 16 body crops.');
      }
      final form = FormData();
      for (var i = 0; i < crops.length; i++) {
        form.files.add(
          MapEntry(
            'crops',
            MultipartFile.fromBytes(
              crops[i],
              filename: 'body_$i.jpg',
              contentType: DioMediaType('image', 'jpeg'),
            ),
          ),
        );
      }
      final response = await _dio.post('/v1/analyze/pose_semantics', data: form);
      return AnalyzePoseSemanticsResponse.fromJson(_json(response));
    });
  }

  @override
  Future<PhotoEditMaskResult> photoEditMask(
    Uint8List imageBytes, {
    required String mode,
    Offset? point,
    Rect? roi,
    int maxMaskSide = 1024,
  }) {
    return _guard(() async {
      final isPng =
          imageBytes.length >= 4 &&
          imageBytes[0] == 0x89 &&
          imageBytes[1] == 0x50 &&
          imageBytes[2] == 0x4E &&
          imageBytes[3] == 0x47;
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          imageBytes,
          filename: isPng ? 'photo.png' : 'photo.jpg',
          contentType: DioMediaType('image', isPng ? 'png' : 'jpeg'),
        ),
        'options': jsonEncode({
          'mode': mode,
          if (point != null)
            'point': [point.dx.clamp(0.0, 1.0), point.dy.clamp(0.0, 1.0)],
          if (roi != null)
            'roi': [
              roi.left.clamp(0.0, 1.0),
              roi.top.clamp(0.0, 1.0),
              roi.right.clamp(0.0, 1.0),
              roi.bottom.clamp(0.0, 1.0),
            ],
          'max_mask_side': maxMaskSide,
        }),
      });
      final response = await _dio.post(
        '/v1/analyze/photo_edit_mask',
        data: form,
        options: Options(receiveTimeout: const Duration(seconds: 60)),
      );
      return PhotoEditMaskResult.fromJson(_json(response));
    });
  }

  @override
  Future<List<List<Offset>?>> analyzeOutlines(
    Uint8List jpegBytes,
    List<OutlineTargetDto> targets, {
    String filename = 'photo.jpg',
  }) {
    return _guard(() async {
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          jpegBytes,
          filename: filename,
          contentType: DioMediaType('image', 'jpeg'),
        ),
        'targets': jsonEncode(targets.map((t) => t.toJson()).toList()),
      });
      final response = await _dio.post('/v1/analyze/outlines', data: form);
      final parsed = AnalyzeOutlinesResponse.fromJson(_json(response));
      return parsed.outlines;
    });
  }

  @override
  Future<AnalyzeSensitiveResponse> analyzeSensitive(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies, {
    String filename = 'photo.jpg',
    bool embeddings = false,
  }) {
    return _guard(() async {
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          jpegBytes,
          filename: filename,
          contentType: DioMediaType('image', 'jpeg'),
        ),
        'bodies': jsonEncode(bodies.map((b) => b.toJson()).toList()),
        if (embeddings) 'embeddings': 'true',
      });
      final response = await _dio.post('/v1/analyze/sensitive', data: form);
      return AnalyzeSensitiveResponse.fromJson(_json(response));
    });
  }

  @override
  Future<AnalyzeGarmentsResponse> analyzeGarments(
    Uint8List jpegBytes,
    List<SensitiveBodyTargetDto> bodies, {
    String filename = 'photo.jpg',
  }) {
    return _guard(() async {
      final form = FormData.fromMap({
        'image': MultipartFile.fromBytes(
          jpegBytes,
          filename: filename,
          contentType: DioMediaType('image', 'jpeg'),
        ),
        'bodies': jsonEncode(bodies.map((b) => b.toJson()).toList()),
      });
      final response = await _dio.post('/v1/analyze/garments', data: form);
      return AnalyzeGarmentsResponse.fromJson(_json(response));
    });
  }

  @override
  Future<EquipmentResponse> analyzeEquipment(
    Uint8List image,
    List<SensitiveBodyTargetDto> bodies,
  ) => _guard(() async {
    final form = FormData.fromMap({
      'image': MultipartFile.fromBytes(
        image,
        filename: 'photo.jpg',
        contentType: DioMediaType('image', 'jpeg'),
      ),
      'bodies': jsonEncode([for (final b in bodies) b.toJson()]),
    });
    final response = await _dio.post(
      '/v1/analyze/equipment',
      data: form,
      options: Options(receiveTimeout: const Duration(minutes: 5)),
    );
    return EquipmentResponse.fromJson(_json(response));
  });

  @override
  Future<AnalyzeMarksResponse> analyzeMarks(
    Uint8List reference,
    List<Uint8List> candidates,
  ) {
    return _guard(() async {
      final form = FormData.fromMap({
        'reference': MultipartFile.fromBytes(
          reference,
          filename: 'mark.jpg',
          contentType: DioMediaType('image', 'jpeg'),
        ),
        'candidates': [
          for (var i = 0; i < candidates.length; i++)
            MultipartFile.fromBytes(
              candidates[i],
              filename: 'c$i.jpg',
              contentType: DioMediaType('image', 'jpeg'),
            ),
        ],
      });
      final response = await _dio.post('/v1/analyze/marks', data: form);
      return AnalyzeMarksResponse.fromJson(_json(response));
    });
  }

  @override
  Future<GroupingPlanResponse> groupingPlan(
    GroupingPlanRequest request, {
    bool useBinaryF16 = false,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) throw ApiException.cancelled();
    // base64/float16 + gzip of thousands of embeddings is real work: keep it off the UI isolate
    final body = await _guard(
      () => Isolate.run(
        useBinaryF16 ? request.encodeBinaryGzip : request.encodeGzip,
      ),
    );
    if (cancelToken?.isCancelled == true) throw ApiException.cancelled();
    return _guard(() async {
      final response = await _dio.post(
        '/v1/grouping/plan',
        data: body,
        cancelToken: cancelToken,
        options: Options(
          contentType: useBinaryF16
              ? 'application/vnd.antigravity.grouping+bin'
              : 'application/json',
          headers: {'Content-Encoding': 'gzip'},
          receiveTimeout: const Duration(minutes: 10),
        ),
      );
      return GroupingPlanResponse.fromJson(_json(response));
    });
  }
}

class HttpPairingApi implements PairingApi {
  const HttpPairingApi();

  @override
  Future<String> probeFingerprint(String host, int port) =>
      _guard(() => probeCertificateFingerprint(host, port));

  @override
  Future<PairResponse> completePairing({
    required String host,
    required int port,
    required String fingerprint,
    required String code,
    required String deviceName,
  }) {
    return _guard(() async {
      final dio = createPinnedDio(
        host: host,
        port: port,
        fingerprint: fingerprint,
      );
      final response = await dio.post(
        '/v1/pair/complete',
        data: PairRequest(code: code, deviceName: deviceName).toJson(),
      );
      return PairResponse.fromJson(_json(response));
    });
  }
}
