import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import 'bulk_transfer.dart';
import 'dtos/external_backup.dart';

class ExternalBackupException implements Exception {
  const ExternalBackupException(this.status, this.code, this.message);
  final int? status;
  final String code, message;

  bool get pausesRun =>
      status == null || status == 401 || status == 503 || status == 507;

  @override
  String toString() => message;
}

class ExternalBackupApi {
  ExternalBackupApi(this._dio, {Future<void> Function(Duration)? retryDelay})
    : _retryDelay = retryDelay ?? Future<void>.delayed;

  static const chunkBytes = 4 * 1024 * 1024;
  static const defaultRoot = 'AntigravityBackup';
  static const _backoff = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
  ];
  final Dio _dio;
  final Future<void> Function(Duration) _retryDelay;

  String _runPath(String id) => '/v1/backup/runs/${Uri.encodeComponent(id)}';

  Future<List<BackupDrive>> listDrives({
    String rootFolder = defaultRoot,
  }) async {
    final response = await _request(
      () => _dio.get<Map<String, dynamic>>(
        '/v1/backup/drives',
        queryParameters: {'root_folder': rootFolder},
      ),
    );
    return [
      for (final drive in response.data!['drives'] as List)
        BackupDrive.fromJson(drive as Map<String, dynamic>),
    ];
  }

  Future<PcBackupRun> startOrResumeRun({
    required String drive,
    required String rootFolder,
    required String requestId,
  }) async {
    final response = await _request(
      () => _dio.post<Map<String, dynamic>>(
        '/v1/backup/runs',
        data: {
          'drive_letter': drive,
          'root_folder': rootFolder,
          'request_id': requestId,
        },
      ),
    );
    return PcBackupRun.fromJson(response.data!);
  }

  Future<PcBackupRun> getRun(String id) async => PcBackupRun.fromJson(
    (await _request(() => _dio.get<Map<String, dynamic>>(_runPath(id)))).data!,
  );

  Future<List<BackupPlanResult>> planBatch(
    String id,
    List<BackupPlanItem> items,
  ) async {
    final response = await _request(
      () => _dio.post<Map<String, dynamic>>(
        '${_runPath(id)}/plan',
        data: {'items': items.map((item) => item.toJson()).toList()},
      ),
    );
    return [
      for (final result in response.data!['items'] as List)
        BackupPlanResult.fromJson(result as Map<String, dynamic>),
    ];
  }

  Future<void> recordUnreadable(
    String id,
    BackupPlanItem item,
    String reason,
  ) => _request(
    () => _dio.post<Object?>(
      '${_runPath(id)}/unreadable',
      data: {'item': item.toJson(), 'reason': reason},
    ),
  );

  Future<PcBackupRun> finalize(String id) async => PcBackupRun.fromJson(
    (await _request(
      () => _dio.post<Map<String, dynamic>>('${_runPath(id)}/finalize'),
    )).data!,
  );

  static Future<String> hashFile(File file, {void Function()? check}) async {
    final bytes = file.openRead().map((block) {
      check?.call();
      return block;
    });
    return (await sha256.bind(bytes).first).toString();
  }

  Future<void> uploadFileResumable(
    String id,
    String key,
    File file, {
    required String sha256,
    required int size,
    int offset = 0,
    FutureOr<void> Function(int)? onOffset,
    CancelToken? cancelToken,
  }) async {
    var recoveryAttempts = 0;
    final handle = await file.open();
    try {
      while (true) {
        // A completed staging file can exist if the PC stopped before committing.
        final start = size == 0 ? 0 : min(offset, size - 1);
        await handle.setPosition(start);
        final length = min(chunkBytes, size - start);
        final bytes = await handle.read(length);
        if (bytes.length != length) {
          throw const FileSystemException('Media changed while backing up.');
        }
        final response = await _request(
          () => _retryChunk(
            () => _dio.put<Object?>(
              '${_runPath(id)}/items/${Uri.encodeComponent(key)}/chunk',
              data: binaryUploadBody(bytes),
              cancelToken: cancelToken,
              options: Options(
                validateStatus: (status) =>
                    const [201, 202, 408, 409].contains(status),
                contentType: 'application/octet-stream',
                receiveTimeout: start + length == size
                    ? const Duration(minutes: 30)
                    : const Duration(seconds: 45),
                sendTimeout: const Duration(seconds: 90),
                headers: {
                  'Content-Length': length,
                  'X-Content-SHA256': sha256,
                  if (size > 0)
                    'Content-Range': 'bytes $start-${start + length - 1}/$size',
                },
              ),
            ),
            cancelToken,
          ),
        );
        final serverOffset = int.tryParse(
          response.headers.value('upload-offset') ?? '',
        );
        if (response.statusCode == 201) {
          await onOffset?.call(size);
          return;
        }
        if (serverOffset == null ||
            serverOffset < 0 ||
            serverOffset > size ||
            (response.statusCode == 202 && serverOffset != start + length)) {
          throw const ExternalBackupException(
            502,
            'invalid_offset',
            'The PC returned an invalid upload offset.',
          );
        }
        if (response.statusCode == 202) {
          recoveryAttempts = 0;
        } else if (++recoveryAttempts > 5) {
          throw const ExternalBackupException(
            null,
            'upload_stalled',
            'The media transfer could not resume.',
          );
        }
        offset = serverOffset;
        await onOffset?.call(offset);
      }
    } finally {
      await handle.close();
    }
  }

  Future<Response<T>> _retryChunk<T>(
    Future<Response<T>> Function() send,
    CancelToken? cancelToken,
  ) async {
    for (var attempt = 0; ; attempt++) {
      final cancellation = cancelToken?.cancelError;
      if (cancellation != null) throw cancellation;
      try {
        return await send();
      } on DioException catch (error) {
        if (attempt == _backoff.length || !_isTransient(error)) rethrow;
        final delay = _retryDelay(_backoff[attempt]);
        if (cancelToken == null) {
          await delay;
        } else {
          await Future.any<void>([
            delay,
            cancelToken.whenCancel.then<void>((error) => throw error),
          ]);
        }
      }
    }
  }

  bool _isTransient(DioException error) {
    final response = error.response;
    if (response?.statusCode == 503) {
      return _errorEntry(response?.data)?['code'] == 'backup_busy';
    }
    if (response?.statusCode != null) return false;
    return switch (error.type) {
      DioExceptionType.connectionError ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => true,
      DioExceptionType.unknown =>
        error.error is SocketException || error.error is HttpException,
      _ => false,
    };
  }

  Map<dynamic, dynamic>? _errorEntry(Object? data) {
    final entry = data is Map ? data['error'] : null;
    return entry is Map ? entry : null;
  }

  Future<void> uploadDbBackup(
    String id,
    File file, {
    CancelToken? cancelToken,
  }) async {
    final length = await file.length();
    await _request(
      () => _dio.put<Object?>(
        '${_runPath(id)}/db-backup',
        data: file.openRead(),
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/octet-stream',
          headers: {'Content-Length': length},
          sendTimeout: const Duration(minutes: 30),
        ),
      ),
    );
  }

  Future<Response<T>> _request<T>(Future<Response<T>> Function() send) async {
    try {
      return await send();
    } on DioException catch (error) {
      final response = error.response;
      final entry = _errorEntry(response?.data);
      throw ExternalBackupException(
        response?.statusCode,
        entry != null ? entry['code'] as String : error.type.name,
        entry != null
            ? entry['message'] as String
            : (error.message ?? 'The PC connection was interrupted.'),
      );
    }
  }
}
