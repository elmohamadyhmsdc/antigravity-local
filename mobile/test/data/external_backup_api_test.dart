import 'dart:async';
import 'dart:io';

import 'package:antigravity_mobile/data/api/external_backup_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<File> tinyOriginal() async {
    final dir = await Directory.systemTemp.createTemp('backup-api-test-');
    addTearDown(() => dir.delete(recursive: true));
    return File('${dir.path}/video').writeAsString('abcd');
  }

  test('resumes a dropped chunk from the offset returned by the PC', () async {
    final file = await tinyOriginal();
    final dio = Dio();
    addTearDown(dio.close);
    final ranges = <String>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          ranges.add(options.headers['Content-Range'] as String);
          if (ranges.length == 1) {
            handler.reject(
              DioException.connectionError(
                requestOptions: options,
                reason: 'Wi-Fi dropped',
              ),
            );
            return;
          }
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: ranges.length == 2 ? 409 : 201,
              data: {
                if (ranges.length == 2) 'error': {'code': 'offset_mismatch'},
              },
              headers: Headers.fromMap({
                'upload-offset': [ranges.length == 2 ? '2' : '4'],
              }),
            ),
          );
        },
      ),
    );
    final offsets = <int>[];
    await ExternalBackupApi(dio, retryDelay: (_) async {}).uploadFileResumable(
      'run',
      'item',
      file,
      sha256: 'abc',
      size: 4,
      onOffset: offsets.add,
    );
    expect(ranges, ['bytes 0-3/4', 'bytes 0-3/4', 'bytes 2-3/4']);
    expect(offsets, [2, 4]);
  });

  for (final busy in [false, true]) {
    final code = busy ? 'backup_busy' : 'connectionError';
    test('surfaces $code after three retries with backoff', () async {
      final file = await tinyOriginal();
      final dio = Dio();
      addTearDown(dio.close);
      final delays = <Duration>[];
      var attempts = 0;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            attempts++;
            handler.reject(
              busy
                  ? DioException.badResponse(
                      requestOptions: options,
                      statusCode: 503,
                      response: Response<Map<String, dynamic>>(
                        requestOptions: options,
                        statusCode: 503,
                        data: {
                          'error': {
                            'code': code,
                            'message': 'The backup ledger is busy.',
                          },
                        },
                      ),
                    )
                  : DioException.connectionError(
                      requestOptions: options,
                      reason: 'Wi-Fi dropped',
                    ),
            );
          },
        ),
      );
      final api = ExternalBackupApi(
        dio,
        retryDelay: (delay) async {
          delays.add(delay);
        },
      );
      await expectLater(
        api.uploadFileResumable('run', 'item', file, sha256: 'abc', size: 4),
        throwsA(
          isA<ExternalBackupException>()
              .having((error) => error.code, 'code', code)
              .having((error) => error.pausesRun, 'pausesRun', true),
        ),
      );
      expect(attempts, 4);
      expect(delays, [
        const Duration(seconds: 2),
        const Duration(seconds: 5),
        const Duration(seconds: 10),
      ]);
    });
  }

  test('cancels promptly while waiting to retry a dropped chunk', () async {
    final file = await tinyOriginal();
    final dio = Dio();
    addTearDown(dio.close);
    final token = CancelToken();
    final backoffStarted = Completer<void>();
    final backoff = Completer<void>();
    addTearDown(() => backoff.complete());
    var attempts = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          attempts++;
          handler.reject(
            DioException.connectionError(
              requestOptions: options,
              reason: 'Wi-Fi dropped',
            ),
          );
        },
      ),
    );
    final api = ExternalBackupApi(
      dio,
      retryDelay: (_) {
        backoffStarted.complete();
        return backoff.future;
      },
    );
    final result = expectLater(
      api.uploadFileResumable(
        'run',
        'item',
        file,
        sha256: 'abc',
        size: 4,
        cancelToken: token,
      ),
      throwsA(
        isA<ExternalBackupException>().having(
          (error) => error.code,
          'code',
          'cancel',
        ),
      ),
    );
    await backoffStarted.future;
    token.cancel('Backup paused');
    await result;
    expect(attempts, 1);
  });

  test('uploads successive 4 MiB chunks and follows server offsets', () async {
    final dir = await Directory.systemTemp.createTemp('backup-api-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/video');
    await file.writeAsBytes(List.filled(4 * 1024 * 1024 + 4, 7));
    final dio = Dio();
    addTearDown(dio.close);
    final ranges = <String>[];
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          ranges.add(options.headers['Content-Range'] as String);
          final (status, offset) = switch (ranges.length) {
            1 => (409, 2),
            2 => (408, 4),
            3 => (201, 4194308),
            _ => throw StateError('Unexpected upload'),
          };
          handler.resolve(
            Response<void>(
              requestOptions: options,
              statusCode: status,
              headers: Headers.fromMap({
                'upload-offset': ['$offset'],
              }),
            ),
          );
        },
      ),
    );
    await ExternalBackupApi(
      dio,
    ).uploadFileResumable('run', 'item', file, sha256: 'abc', size: 4194308);
    expect(ranges, [
      'bytes 0-4194303/4194308',
      'bytes 2-4194305/4194308',
      'bytes 4-4194307/4194308',
    ]);
  });
  test('parses the filesystem limit and existing-backup flag', () async {
    final dio = Dio();
    addTearDown(dio.close);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          expect(options.queryParameters['root_folder'], 'Pictures');
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: {
                'drives': [
                  {
                    'letter': 'X',
                    'label': 'Archive',
                    'fs_type': 'FAT32',
                    'total_bytes': 8589934592,
                    'free_bytes': 4294967296,
                    'is_system': false,
                    'has_existing_backup': true,
                    'max_file_bytes': 4294967295,
                  },
                ],
              },
            ),
          );
        },
      ),
    );
    final drive = (await ExternalBackupApi(
      dio,
    ).listDrives(rootFolder: 'Pictures')).single;
    expect(drive.maxFileBytes, 4294967295);
    expect(drive.hasExistingBackup, isTrue);
  });

  for (final (status, code) in [
    (503, 'drive_disconnected'),
    (507, 'insufficient_storage'),
  ]) {
    test('surfaces $code as a recoverable run pause', () async {
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException.badResponse(
                statusCode: status,
                requestOptions: options,
                response: Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: status,
                  data: {
                    'error': {
                      'code': code,
                      'message': 'Test error',
                      'retryable': false,
                    },
                  },
                ),
              ),
            );
          },
        ),
      );
      await expectLater(
        ExternalBackupApi(dio).getRun('run'),
        throwsA(
          isA<ExternalBackupException>()
              .having((error) => error.status, 'status', status)
              .having((error) => error.code, 'code', code)
              .having((error) => error.pausesRun, 'pausesRun', true),
        ),
      );
    });
  }
}
