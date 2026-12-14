import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antigravity_mobile/data/db/app_database.dart';
import 'package:antigravity_mobile/data/files/file_store.dart';
import 'package:antigravity_mobile/data/repositories/lora_repository.dart';
import 'package:antigravity_mobile/data/repositories/studio_repository.dart';
import 'package:antigravity_mobile/domain/jobs/auto_train_coordinator.dart';
import 'package:antigravity_mobile/domain/jobs/quick_reface_train.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late AppDatabase db;
  late FileStore files;
  late StudioRepository studio;
  late LoraRepository lora;
  late AutoTrainCoordinator coordinator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('ag_auto_train_');
    db = AppDatabase(NativeDatabase.memory());
    files = FileStore(Directory('${tmp.path}/files'));
    studio = StudioRepository(db, files);
    lora = LoraRepository(db, files);
    coordinator = AutoTrainCoordinator(
      db: db,
      files: files,
      studio: studio,
      lora: lora,
    );
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('chains build_dfm_faceset completion into train_dfm once', () async {
    final personId = await db.into(db.persons).insert(
      PersonsCompanion.insert(
        name: const Value('Alice'),
        createdAt: 100,
      ),
    );
    const prepJobId = 'fs-job-1';
    await files.write(
      'dfm_facesets/$prepJobId.zip',
      Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 1, 2, 3, 4]),
    );

    await coordinator.scheduleDfmAfterFaceset(
      prepJobId: prepJobId,
      serverId: 'srv-1',
      personId: personId,
      modelName: 'alice_amp_192',
      architecture: 'amp',
      resolution: 192,
      targetIterations: 50000,
    );

    final trainJobId = await coordinator.handleCompletedJob(prepJobId);
    expect(trainJobId, isNotNull);

    final job = await studio.job(trainJobId!);
    expect(job, isNotNull);
    expect(job!.type, 'train_dfm');
    expect(job.personId, personId);
    final req = jsonDecode(job.requestJson) as Map<String, dynamic>;
    final params = req['params'] as Map<String, dynamic>;
    expect(params['model_name'], 'alice_amp_192');
    expect(params['architecture'], 'amp');
    expect(params['resolution'], 192);
    expect(params['target_iterations'], 50000);
    expect(params['batch_size'], 4);

    // Consumed: calling again does not double-enqueue.
    expect(await coordinator.handleCompletedJob(prepJobId), isNull);
  });

  test('chains build_lora_dataset completion into train_lora once', () async {
    final personId = await db.into(db.persons).insert(
      PersonsCompanion.insert(
        name: const Value('Bob'),
        createdAt: 100,
      ),
    );
    const prepJobId = 'ds-job-1';
    await db.into(db.datasets).insert(
      DatasetsCompanion.insert(
        id: prepJobId,
        personId: Value(personId),
        triggerWord: 'person_$personId',
        repeats: const Value(20),
        createdAt: 100,
      ),
    );
    for (var i = 0; i < 6; i++) {
      final rel = 'datasets/$prepJobId/img_$i.jpg';
      await files.write(rel, Uint8List.fromList([0xff, 0xd8, 0xff, i]));
      await db.into(db.datasetItems).insert(
        DatasetItemsCompanion.insert(
          datasetId: prepJobId,
          path: rel,
          caption: 'person_$personId portrait',
          included: const Value(true),
        ),
      );
    }

    await coordinator.scheduleLoraAfterDataset(
      prepJobId: prepJobId,
      serverId: 'srv-1',
      personId: personId,
      baseCheckpoint: 'sd15_realistic_base.safetensors',
      identityModelId: 'buffalo_l@1',
      sendIdentityModelId: true,
    );

    final trainJobId = await coordinator.handleCompletedJob(prepJobId);
    expect(trainJobId, isNotNull);

    final job = await studio.job(trainJobId!);
    expect(job, isNotNull);
    expect(job!.type, 'train_lora');
    expect(job.personId, personId);
    final req = jsonDecode(job.requestJson) as Map<String, dynamic>;
    final params = req['params'] as Map<String, dynamic>;
    expect(params['trigger_word'], 'person_$personId');
    expect(params['base_checkpoint'], 'sd15_realistic_base.safetensors');
    expect(params['epochs'], 10);
    expect(params['identity_model_id'], 'buffalo_l@1');

    // Consumed: calling again does not double-enqueue.
    expect(await coordinator.handleCompletedJob(prepJobId), isNull);
  });

  test('sanitizes Arabic and short names for DFM and LoRA defaults', () {
    expect(
      QuickRefaceTrainService.defaultDfmModelName('أحمد'),
      'person_amp_192',
    );
    expect(
      QuickRefaceTrainService.defaultLoraTriggerWord('أحمد', 7),
      'person_7',
    );
    expect(
      QuickRefaceTrainService.defaultLoraTriggerWord('Al', 9),
      'al_9',
    );
    expect(
      QuickRefaceTrainService.defaultLoraTriggerWord('Sarah Doe', 3),
      'sarah_doe',
    );
  });
}
