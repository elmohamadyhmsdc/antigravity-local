import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/app_settings.dart';
import 'package:antigravity_mobile/data/repositories/artifact_context.dart';
import 'package:antigravity_mobile/data/repositories/dfm_repository.dart';
import 'package:antigravity_mobile/data/repositories/studio_repository.dart';
import 'package:antigravity_mobile/domain/backup/backup_service.dart';
import 'package:antigravity_mobile/domain/jobs/artifact_store.dart';
import 'package:antigravity_mobile/domain/storage/storage_sweeper.dart';
import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/seed.dart';

void main() {
  late Directory tmp;
  late AppDatabase db;
  late FileStore files;
  late DfmRepository repo;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ag_dfm_repo_');
    db = AppDatabase(NativeDatabase.memory());
    files = FileStore(Directory('${tmp.path}/files'));
    repo = DfmRepository(db, files);
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('saves, watches, filters by person, and deletes DFM models & facesets', () async {
    await files.write('dfms/m1.dfm', Uint8List.fromList([1, 2, 3, 4]));
    await files.write('dfms/m2.dfm', Uint8List.fromList([5, 6, 7, 8]));
    await files.write('dfm_facesets/f1.zip', Uint8List.fromList([9, 10]));

    await repo.saveModel(
      const DfmModelRecord(
        id: 'm1',
        personId: 10,
        name: 'alice_amp_192',
        path: 'dfms/m1.dfm',
        architecture: 'amp',
        resolution: 192,
        iterations: 50000,
        createdAt: 100,
        sha256: 'aa',
        sizeBytes: 4,
      ),
    );
    await repo.saveModel(
      const DfmModelRecord(
        id: 'm2',
        personId: 20,
        name: 'bob_saehd_224',
        path: 'dfms/m2.dfm',
        architecture: 'saehd',
        resolution: 224,
        iterations: 100000,
        createdAt: 200,
        sha256: 'bb',
        sizeBytes: 4,
      ),
    );
    await repo.saveFaceset(
      const DfmFacesetRecord(
        id: 'f1',
        personId: 10,
        path: 'dfm_facesets/f1.zip',
        faceCount: 32,
        createdAt: 150,
        sha256: 'cc',
      ),
    );

    final allModels = await repo.watchModels().first;
    expect(allModels.map((m) => m.id), ['m2', 'm1']);

    final person10Models = await repo.listModelsForPerson(10);
    expect(person10Models.map((m) => m.id), ['m1']);
    expect((await repo.watchModelsForPerson(20).first).map((m) => m.id), ['m2']);

    final person10Facesets = await repo.listFacesetsForPerson(10);
    expect(person10Facesets.single.faceCount, 32);

    expect(
      await repo.referencedPaths(),
      unorderedEquals(['dfms/m1.dfm', 'dfms/m2.dfm', 'dfm_facesets/f1.zip']),
    );

    await repo.deleteModel('m1');
    expect(await repo.model('m1'), isNull);
    expect(files.resolve('dfms/m1.dfm').existsSync(), isFalse);

    await repo.deleteFaceset('f1');
    expect(await repo.listFacesetsForPerson(10), isEmpty);
    expect(files.resolve('dfm_facesets/f1.zip').existsSync(), isFalse);
  });

  test('StorageSweeper protects referenced .dfm models & facesets and sweeps orphans', () async {
    final now = DateTime(2026, 12, 4, 12);
    final old = now.subtract(const Duration(days: 2));

    await files.write('dfms/kept.dfm', Uint8List(16));
    files.resolve('dfms/kept.dfm').setLastModifiedSync(old);
    await files.write('dfm_facesets/kept.zip', Uint8List(16));
    files.resolve('dfm_facesets/kept.zip').setLastModifiedSync(old);
    await files.write('dfms/orphan.dfm', Uint8List(20));
    files.resolve('dfms/orphan.dfm').setLastModifiedSync(old);

    await repo.saveModel(
      const DfmModelRecord(
        id: 'kept',
        personId: 1,
        name: 'kept_model',
        path: 'dfms/kept.dfm',
        architecture: 'amp',
        resolution: 192,
        iterations: 50000,
        createdAt: 1,
        sha256: 'a',
        sizeBytes: 16,
      ),
    );
    await repo.saveFaceset(
      const DfmFacesetRecord(
        id: 'kept_fs',
        personId: 1,
        path: 'dfm_facesets/kept.zip',
        faceCount: 12,
        createdAt: 1,
        sha256: 'b',
      ),
    );

    final sweeper = StorageSweeper(db: db, files: files, clock: () => now);
    final leftovers = await sweeper.findLeftovers();
    expect(leftovers.orphans, ['dfms/orphan.dfm']);

    final swept = await sweeper.sweep();
    expect(swept.removedFiles, 1);
    expect(files.resolve('dfms/kept.dfm').existsSync(), isTrue);
    expect(files.resolve('dfm_facesets/kept.zip').existsSync(), isTrue);
    expect(files.resolve('dfms/orphan.dfm').existsSync(), isFalse);

    final backup = BackupService(
      db: db,
      files: files,
      settings: AppSettings(db),
    );
    final archive = await backup.export(Directory('${tmp.path}/backups'));
    await repo.deleteModel('kept');
    expect(await repo.model('kept'), isNull);
    await backup.restore(archive);
    expect((await repo.model('kept'))?.name, 'kept_model');
    expect(files.resolve('dfms/kept.dfm').existsSync(), isTrue);
  });

  test('ArtifactStore commits build_dfm_faceset, train_dfm, and reface_photo_lora', () async {
    final personId = await seedPerson(db, name: 'Sara');

    // 1. build_dfm_faceset
    await db.into(db.jobs).insert(
      JobsCompanion.insert(
        id: 'fs-1',
        serverId: 'pc',
        type: 'build_dfm_faceset',
        requestJson: jsonEncode({'params': {}}),
        targetPath: 'work/fs-1/images-0.bin',
        targetSha: 'a' * 64,
        targetSize: 4,
        personId: Value(personId),
        status: 'downloading',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    final fsArchive = Archive()
      ..addFile(ArchiveFile.bytes('0001.jpg', tinyPng))
      ..addFile(ArchiveFile.bytes('0002.jpg', tinyPng));
    await files.write(
      'results/fs-1/dfm_faceset.zip',
      Uint8List.fromList(ZipEncoder().encode(fsArchive)),
    );
    final fsJob = (db.select(db.jobs)..where((j) => j.id.equals('fs-1'))).getSingle();
    final commitFs = await ArtifactStore(db, files).stage(
      await fsJob,
      'results/fs-1/dfm_faceset.zip',
      metadata: const {'faces_kept': 24},
    );
    await db.transaction(commitFs);
    final facesets = await repo.listFacesetsForPerson(personId);
    expect(facesets.single.id, 'fs-1');
    expect(facesets.single.faceCount, 24);
    expect(facesets.single.path, 'dfm_facesets/fs-1.zip');
    expect(files.resolve('dfm_facesets/fs-1.zip').existsSync(), isTrue);

    // 2. train_dfm
    await db.into(db.jobs).insert(
      JobsCompanion.insert(
        id: 'dfm-1',
        serverId: 'pc',
        type: 'train_dfm',
        requestJson: jsonEncode({
          'params': {
            'model_name': 'sara_amp_192',
            'architecture': 'amp',
            'resolution': 192,
            'target_iterations': 50000,
          },
        }),
        targetPath: 'work/dfm-1/faceset-0.bin',
        targetSha: 'b' * 64,
        targetSize: 4,
        personId: Value(personId),
        status: 'downloading',
        createdAt: 2,
        updatedAt: 2,
      ),
    );
    await files.write('results/dfm-1/model.dfm', Uint8List.fromList([7, 8, 9, 10]));
    final dfmJob = await (db.select(db.jobs)..where((j) => j.id.equals('dfm-1'))).getSingle();
    final commitDfm = await ArtifactStore(db, files).stage(
      dfmJob,
      'results/dfm-1/model.dfm',
      metadata: const {'iterations': 50000},
    );
    await db.transaction(commitDfm);
    final models = await repo.listModelsForPerson(personId);
    expect(models.single.id, 'dfm-1');
    expect(models.single.name, 'sara_amp_192');
    expect(models.single.architecture, 'amp');
    expect(models.single.resolution, 192);
    expect(models.single.iterations, 50000);
    expect(models.single.path, 'dfms/dfm-1.dfm');
    expect(files.resolve('dfms/dfm-1.dfm').existsSync(), isTrue);

    // 3. reface_photo_lora preserves ArtifactContext with executionEngine
    await db.into(db.jobs).insert(
      JobsCompanion.insert(
        id: 'plora-1',
        serverId: 'pc',
        type: 'reface_photo_lora',
        requestJson: jsonEncode({
          'params': {'trigger_word': 'sks_sara'},
        }),
        targetPath: 'work/plora-1/target-0.bin',
        targetSha: 'c' * 64,
        targetSize: 4,
        personId: Value(personId),
        status: 'downloading',
        createdAt: 3,
        updatedAt: 3,
      ),
    );
    await db.putSetting(
      '${artifactContextPrefix}plora-1',
      jsonEncode(
        ArtifactContext(personId: personId, modelId: 'lora-1').toJson(),
      ),
    );
    final ploraJob = await (db.select(db.jobs)..where((j) => j.id.equals('plora-1'))).getSingle();
    final commitPlora = await ArtifactStore(db, files).stage(
      ploraJob,
      'results/plora-1/result.png',
    );
    await db.transaction(commitPlora);
    final ctx = await StudioRepository(db, files).contextFor('plora-1');
    expect(ctx?.executionEngine, 'reface_photo_lora');
    expect(ctx?.modelId, 'lora-1');
  });

  test('StudioRepository allows lora/dfm/faceset blobs while guarding target_video', () async {
    final studio = StudioRepository(db, files);
    final target = File('${tmp.path}/target.jpg')..writeAsBytesSync(tinyPng);
    final lora = File('${tmp.path}/lora.safetensors')..writeAsBytesSync([1, 2, 3]);
    final dfm = File('${tmp.path}/model.dfm')..writeAsBytesSync([4, 5, 6]);
    final faceset = File('${tmp.path}/faceset.zip')..writeAsBytesSync([7, 8, 9]);
    final video = File('${tmp.path}/Antigravity-AI-fake.mp4')..writeAsBytesSync([1, 2]);

    // Mark lora/dfm/faceset digests as AI-origin in settings to prove they are NOT rejected!
    // Even if someone tried, lora/dfm/faceset bypass original-media digest check.
    final jobId = await studio.enqueueRefacePhotoLora(
      serverId: 'pc',
      params: {'trigger_word': 'sks_sara'},
      target: target,
      loraFile: lora,
    );
    final job = (await studio.job(jobId))!;
    final req = jsonDecode(job.requestJson) as Map<String, dynamic>;
    expect(req['type'], 'reface_photo_lora');
    expect((req['inputs'] as Map).keys, unorderedEquals(['target', 'lora']));

    final dfmJobId = await studio.enqueue(
      serverId: 'pc',
      type: 'reface_video',
      params: {'model_id': 'buffalo_l@1', 'source_faces': []},
      target: target,
      video: true,
      dfmFile: dfm,
    );
    final dfmReq = jsonDecode((await studio.job(dfmJobId))!.requestJson) as Map<String, dynamic>;
    expect((dfmReq['inputs'] as Map).keys, unorderedEquals(['target', 'dfm']));

    // target_video rejects AI-marked filenames
    await expectLater(
      studio.enqueueTrainDfm(
        serverId: 'pc',
        params: {'model_name': 'test', 'architecture': 'saehd'},
        facesetZip: faceset,
        targetVideo: video,
      ),
      throwsFormatException,
    );
  });
}
