import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/api/api_exception.dart';
import 'package:antigravity_mobile/data/api/dtos/jobs.dart';
import 'package:antigravity_mobile/data/api/studio_api.dart';
import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/studio_repository.dart';
import 'package:antigravity_mobile/domain/backup/backup_service.dart';
import 'package:antigravity_mobile/domain/jobs/job_tracker.dart';
import 'package:antigravity_mobile/domain/scan/scan_state.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

class FakeStudioApi extends FakeMobileApi implements StudioApi {
  @override
  String get serverId => 'test-pc';
  int offset = 0;
  bool losePost = false, corrupt = false, loseAck = false;
  int creates = 0, deletes = 0;
  int failUploadTimes = 0;
  int uploadAttempts = 0;
  String status = 'completed';
  final requests = <String, String>{};
  Future<void> Function()? beforeDelete;
  Future<void> Function()? duringPost;
  ApiException? deleteError;
  Stream<StudioJobStatus>? eventStream;

  StudioJobStatus state(String id) => StudioJobStatus.fromJson({
    'job_id': id,
    'status': status,
    'progress': status == 'completed' ? 1.0 : .4,
    'message': 'Rendering',
  });
  @override
  Future<({bool exists, int offset})> blobOffset(String sha256) async =>
      (exists: offset > 0 && failUploadTimes == 0, offset: offset);
  @override
  Future<int> uploadChunk(
    String sha256,
    Uint8List bytes,
    int start,
    int total,
  ) async {
    uploadAttempts++;
    if (failUploadTimes > 0) {
      failUploadTimes--;
      offset = start + (bytes.length ~/ 2);
      throw ApiException.network('Network is unreachable');
    }
    return offset = total;
  }
  @override
  Future<StudioJobStatus> createStudioJob(Map<String, dynamic> request) async {
    creates++;
    final id = requests.putIfAbsent(
      request['client_job_id'] as String,
      () => 'studio_${requests.length}',
    );
    await duringPost?.call();
    if (losePost) {
      losePost = false;
      throw ApiException.network('POST response lost');
    }
    return state(id);
  }

  @override
  Future<StudioJobStatus> studioJob(String id) async => state(id);
  @override
  Future<StudioJobStatus> controlStudioJob(
    String id, {
    required bool resume,
  }) async {
    status = resume ? 'running' : 'paused';
    return state(id);
  }

  @override
  Stream<StudioJobStatus> studioEvents(String id) =>
      eventStream ?? const Stream.empty();
  @override
  Future<StudioResultFile> studioResult(String id) async =>
      StudioResultFile.fromJson({
        'name': 'result.png',
        'mime': 'image/png',
        'size': tinyPng.length,
        'sha256': sha256.convert(tinyPng).toString(),
      });
  @override
  Future<void> downloadStudioResult(String id, String name, File target) async {
    await target.writeAsBytes(corrupt ? [1, 2, 3] : tinyPng);
  }

  @override
  Future<void> deleteVideoJob(String id) async {
    await beforeDelete?.call();
    deletes++;
    if (deleteError != null) throw deleteError!;
    if (loseAck) {
      loseAck = false;
      throw ApiException.network('ACK response lost');
    }
    requests.removeWhere((key, value) => value == id);
  }

  @override
  Future<VideoJobStatus> createVideoJob(Map<String, dynamic> request) =>
      throw UnimplementedError();
  @override
  Future<VideoJobStatus> videoJob(String id) => throw UnimplementedError();
  @override
  Future<VideoJobStatus> controlVideoJob(String id, {required bool resume}) =>
      throw UnimplementedError();
  @override
  Future<VideoResultFile> videoResult(String id) => throw UnimplementedError();
  @override
  Future<void> downloadVideoResult(String id, File target) =>
      throw UnimplementedError();
}

class FakePoseAuditApi extends FakeStudioApi {
  final report = utf8.encode('{"total_frames":8}');

  @override
  Future<StudioResultFile> studioResult(String id) async =>
      StudioResultFile.fromJson({
        'name': 'reface_poses.json',
        'mime': 'application/json',
        'size': report.length,
        'sha256': sha256.convert(report).toString(),
      });

  @override
  Future<void> downloadStudioResult(String id, String name, File target) async {
    await target.writeAsBytes(report);
  }
}

void main() {
  late Directory tmp;
  late AppDatabase db;
  late FileStore files;
  late StudioRepository repository;
  late FakeStudioApi api;
  late JobTracker tracker;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ag_jobs_test_');
    db = AppDatabase(NativeDatabase.memory());
    files = FileStore(Directory('${tmp.path}/private'));
    repository = StudioRepository(db, files);
    api = FakeStudioApi();
    tracker = JobTracker(
      repository: repository,
      api: () => api,
      keepAlive: const NoKeepAlive(),
      interval: const Duration(days: 1),
    );
  });
  tearDown(() async {
    tracker.dispose();
    await db.close();
    await tmp.delete(recursive: true);
  });

  Future<String> enqueue() async {
    final target = File('${tmp.path}/photo.jpg');
    await target.writeAsBytes(tinyPng);
    return repository.enqueue(
      serverId: api.serverId,
      type: 'reface_image_v3',
      params: {'source_faces': []},
      target: target,
      video: false,
    );
  }

  test('pose audit stores its verified report before ACK without copying the input', () async {
    final poseApi = FakePoseAuditApi();
    api = poseApi;
    final target = File('${tmp.path}/clip.mp4');
    await target.writeAsBytes([1, 2, 3, 4]);
    final id = await repository.enqueueInputs(
      serverId: api.serverId,
      type: 'measure_reface_poses',
      params: {'media_kind': 'video'},
      inputs: {'target': [target]},
    );
    final staged = (await repository.job(id))!.targetPath;
    api.beforeDelete = () async {
      final job = (await repository.job(id))!;
      expect(job.status, 'completed');
      expect(await files.resolve(job.targetPath).readAsBytes(), poseApi.report);
    };
    await tracker.synchronizeOnce();
    expect((await repository.job(id))!.acknowledged, isTrue);
    expect(await files.resolve(staged).exists(), isFalse);
    expect(await files.resolve('results/$id/original.jpg').exists(), isFalse);
    expect(await db.select(db.results).get(), isEmpty);
  });

  test('approved references cannot be used if the target file bytes changed', () async {
    final target = File('${tmp.path}/changed.jpg');
    await target.writeAsBytes([1, 2, 3, 4]);
    await expectLater(
      repository.enqueue(
        serverId: api.serverId,
        type: 'reface_image',
        params: {},
        target: target,
        video: false,
        expectedTargetSha: sha256.convert([4, 3, 2, 1]).toString(),
      ),
      throwsFormatException,
    );
    expect(await db.select(db.jobs).get(), isEmpty);
  });

  test(
    'lost POST response and app restart reuse the same request; verified result precedes ACK',
    () async {
      final id = await enqueue();
      api.losePost = true;
      await tracker.synchronizeOnce();
      expect((await repository.job(id))!.remoteId, isNull);
      expect(api.requests.length, 1);
      tracker.dispose();
      tracker = JobTracker(
        repository: repository,
        api: () => api,
        keepAlive: const NoKeepAlive(),
      );
      api.beforeDelete = () async {
        expect((await db.select(db.results).get()).single.id, id);
        expect(
          await files
              .resolve((await db.select(db.results).get()).single.path)
              .exists(),
          isTrue,
        );
      };
      await tracker.synchronizeOnce();
      expect(api.creates, 2);
      expect((await repository.job(id))!.acknowledged, isTrue);
      expect((await repository.job(id))!.status, 'completed');
      expect(api.requests, isEmpty);
    },
  );

  test(
    'corrupt result is never ACKed or committed and download can be retried',
    () async {
      final id = await enqueue();
      api.corrupt = true;
      await tracker.synchronizeOnce();
      expect(await db.select(db.results).get(), isEmpty);
      expect(api.deletes, 0);
      expect((await repository.job(id))!.status, 'downloading');
      api.corrupt = false;
      await tracker.synchronizeOnce();
      expect(api.deletes, 1);
      expect((await db.select(db.results).get()).length, 1);
    },
  );

  test(
    'lost ACK response retries cleanup without importing the result twice',
    () async {
      final id = await enqueue();
      api.loseAck = true;
      await tracker.synchronizeOnce();
      expect((await repository.job(id))!.status, 'completed');
      expect((await repository.job(id))!.acknowledged, isFalse);
      await tracker.synchronizeOnce();
      expect(api.deletes, 2);
      expect(api.creates, 1);
      expect((await db.select(db.results).get()).length, 1);
    },
  );

  test(
    'server cleanup failure preserves the local result and retries ACK only',
    () async {
      final id = await enqueue();
      api.deleteError = const ApiException(
        code: 'internal',
        message: 'Cleanup failed',
        statusCode: 500,
      );
      await tracker.synchronizeOnce();
      expect((await repository.job(id))!.status, 'completed');
      expect((await repository.job(id))!.acknowledged, isFalse);
      expect(await db.select(db.results).get(), hasLength(1));
      api.deleteError = null;
      await tracker.synchronizeOnce();
      expect(api.creates, 1);
      expect(api.deletes, 2);
      expect((await repository.job(id))!.acknowledged, isTrue);
    },
  );

  test(
    'deleting a private result does not abandon a pending server cleanup',
    () async {
      final id = await enqueue();
      api.loseAck = true;
      await tracker.synchronizeOnce();
      final result = (await db.select(db.results).get()).single;
      await repository.deleteResult(result);
      expect((await repository.job(id))!.acknowledged, isFalse);
      await tracker.synchronizeOnce();
      expect((await repository.job(id))!.acknowledged, isTrue);
      expect(await db.select(db.results).get(), isEmpty);
      expect(api.creates, 1);
      expect(api.deletes, 2);
    },
  );

  test(
    'a failed SSE cancellation does not fail a saved result or ACK',
    () async {
      final events = StreamController<StudioJobStatus>(
        onCancel: () => throw ApiException.network('SSE socket closed'),
      );
      api.eventStream = events.stream;
      api.status = 'running';
      final id = await enqueue();
      await tracker.synchronizeOnce();
      api.status = 'completed';
      await tracker.synchronizeOnce();
      expect((await repository.job(id))!.status, 'completed');
      expect((await repository.job(id))!.acknowledged, isTrue);
      expect(await db.select(db.results).get(), hasLength(1));
      await events.close();
    },
  );

  test(
    'pause while POST is in flight leaves both phone and PC paused',
    () async {
      final id = await enqueue();
      api.status = 'queued';
      api.duringPost = () async {
        await tracker.pause((await repository.job(id))!);
      };
      await tracker.synchronizeOnce();
      expect((await repository.job(id))!.status, 'paused');
      expect(api.status, 'paused');
      expect((await repository.job(id))!.remoteId, isNotNull);
      expect(api.deletes, 0);
    },
  );

  test(
    'backup carries private outputs and originals, excludes live jobs and work inputs',
    () async {
      final id = await enqueue();
      await tracker.synchronizeOnce();
      await enqueue();
      final service = BackupService(
        db: db,
        files: files,
        settings: AppSettings(db),
      );
      final backup = await service.export(Directory('${tmp.path}/backups'));
      expect((await service.inspect(backup)).rows['results'], 1);
      await service.restore(backup);
      expect(await db.select(db.jobs).get(), isEmpty);
      final restored = (await db.select(db.results).get()).single;
      expect(restored.id, id);
      expect(await files.resolve(restored.path).readAsBytes(), tinyPng);
      expect(await files.resolve(restored.originalPath).readAsBytes(), tinyPng);
      expect(
        (await files.allFiles()).any((e) => e.$1.startsWith('work/')),
        isFalse,
      );
    },
  );

  test('unsafe result names and private paths are rejected', () {
    expect(
      () => StudioResultFile.fromJson({
        'name': '../../x',
        'mime': 'image/png',
        'size': 1,
        'sha256': 'a' * 64,
      }),
      throwsFormatException,
    );
    for (final path in [
      '../outside',
      '/outside',
      'C:/outside',
      'faces\\..\\outside',
    ]) {
      expect(() => files.resolve(path), throwsFormatException);
    }
  });

  test('transient upload network error auto-resumes from server offset and clears error', () async {
    final id = await enqueue();
    api.failUploadTimes = 2;
    await tracker.synchronizeOnce();
    final job = (await repository.job(id))!;
    expect(api.uploadAttempts, 3);
    expect(job.status, 'completed');
    expect(job.error, isNull);
    expect(job.acknowledged, isTrue);
  });

  test('idle synchronizeOnce does not repeatedly call keepAlive.stop', () async {
    var starts = 0;
    var stops = 0;
    final spy = _SpyKeepAlive(
      onStart: () => starts++,
      onStop: () => stops++,
    );
    final idleTracker = JobTracker(
      repository: repository,
      api: () => api,
      keepAlive: spy,
      interval: const Duration(hours: 1),
    );
    addTearDown(idleTracker.dispose);
    await idleTracker.synchronizeOnce();
    await idleTracker.synchronizeOnce();
    await idleTracker.synchronizeOnce();
    expect(starts, 0);
    expect(stops, 0);
  });
}

class _SpyKeepAlive implements ScanKeepAlive {
  _SpyKeepAlive({required this.onStart, required this.onStop});
  final void Function() onStart;
  final void Function() onStop;
  @override
  Future<void> start({required String title, required String text}) async =>
      onStart();
  @override
  Future<void> update(String text) async {}
  @override
  Future<void> stop() async => onStop();
}
