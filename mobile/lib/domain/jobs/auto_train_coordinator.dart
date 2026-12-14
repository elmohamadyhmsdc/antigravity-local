import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../data/db/app_database.dart';
import '../../data/files/file_store.dart';
import '../../data/repositories/artifact_context.dart';
import '../../data/repositories/lora_repository.dart';
import '../../data/repositories/studio_repository.dart';

/// Persists pending one-tap training follow-ups in `settings` so that as soon as
/// a `build_dfm_faceset` or `build_lora_dataset` job finishes and downloads,
/// `JobTracker` automatically enqueues `train_dfm` or `train_lora` without
/// requiring the user to stay on screen or tap a second button.
class AutoTrainCoordinator {
  AutoTrainCoordinator({
    required this.db,
    required this.files,
    required this.studio,
    required this.lora,
  });

  final AppDatabase db;
  final FileStore files;
  final StudioRepository studio;
  final LoraRepository lora;

  static const _prefix = 'auto_train.';
  static const _recommendedLoraSteps = 1200;

  static String settingKey(String prepJobId) => '$_prefix$prepJobId';

  Future<void> scheduleDfmAfterFaceset({
    required String prepJobId,
    required String serverId,
    required int personId,
    required String modelName,
    String architecture = 'amp',
    int resolution = 192,
    int targetIterations = 50000,
    String? targetVideoPath,
  }) async {
    await db.putSetting(
      settingKey(prepJobId),
      jsonEncode({
        'kind': 'dfm',
        'server_id': serverId,
        'person_id': personId,
        'model_name': modelName,
        'architecture': architecture,
        'resolution': resolution,
        'target_iterations': targetIterations,
        'target_video_path': ?targetVideoPath,
      }),
    );
  }

  Future<void> scheduleLoraAfterDataset({
    required String prepJobId,
    required String serverId,
    required int personId,
    required String baseCheckpoint,
    int networkDim = 32,
    int maxResolution = 512,
    double learningRate = 0.0001,
    bool preserveBodyFraming = true,
    String? identityModelId,
    bool sendIdentityModelId = false,
  }) async {
    await db.putSetting(
      settingKey(prepJobId),
      jsonEncode({
        'kind': 'lora',
        'server_id': serverId,
        'person_id': personId,
        'base_checkpoint': baseCheckpoint,
        'network_dim': networkDim,
        'max_resolution': maxResolution,
        'learning_rate': learningRate,
        'preserve_body_framing': preserveBodyFraming,
        'identity_model_id': ?identityModelId,
        'send_identity_model_id': sendIdentityModelId,
      }),
    );
  }

  /// Checks whether [prepJobId] has a pending auto-train follow-up. If so,
  /// consumes it and enqueues the training job, returning the new job ID.
  Future<String?> handleCompletedJob(String prepJobId) async {
    final key = settingKey(prepJobId);
    final raw = await db.setting(key);
    if (raw == null || raw.isEmpty) return null;
    await (db.delete(db.settings)..where((s) => s.key.equals(key))).go();

    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final spec = Map<String, dynamic>.from(decoded);
    final kind = spec['kind'] as String?;

    if (kind == 'dfm') {
      return _enqueueDfm(prepJobId, spec);
    }
    if (kind == 'lora') {
      return _enqueueLora(prepJobId, spec);
    }
    return null;
  }

  Future<String?> _enqueueDfm(
    String prepJobId,
    Map<String, dynamic> spec,
  ) async {
    final serverId = spec['server_id'] as String?;
    final personId = spec['person_id'] as int?;
    final modelName = spec['model_name'] as String?;
    if (serverId == null || personId == null || modelName == null) return null;

    final architecture = (spec['architecture'] as String?) ?? 'amp';
    final resolution = (spec['resolution'] as int?) ?? 192;
    final targetIterations = (spec['target_iterations'] as int?) ?? 50000;
    final targetVideoPath = spec['target_video_path'] as String?;

    final facesetFile = files.resolve('dfm_facesets/$prepJobId.zip');
    if (!await facesetFile.exists() || await facesetFile.length() <= 0) {
      return null;
    }

    File? targetVideo;
    if (architecture == 'saehd') {
      if (targetVideoPath == null) return null;
      final candidate = File(targetVideoPath);
      if (!await candidate.exists()) return null;
      targetVideo = candidate;
    }

    final batchSize = resolution == 128 ? 8 : (resolution == 192 ? 4 : 2);
    return studio.enqueueTrainDfm(
      serverId: serverId,
      params: {
        'model_name': modelName,
        'architecture': architecture,
        'resolution': resolution,
        'target_iterations': targetIterations,
        'batch_size': batchSize,
      },
      facesetZip: facesetFile,
      targetVideo: targetVideo,
      personId: personId,
      context: ArtifactContext(
        personId: personId,
        executionEngine: 'train_dfm',
      ),
    );
  }

  Future<String?> _enqueueLora(
    String prepJobId,
    Map<String, dynamic> spec,
  ) async {
    final serverId = spec['server_id'] as String?;
    final personId = spec['person_id'] as int?;
    final baseCheckpoint = spec['base_checkpoint'] as String?;
    if (serverId == null || personId == null || baseCheckpoint == null) {
      return null;
    }

    final dataset = await lora.dataset(prepJobId);
    if (dataset == null) return null;
    final items = await lora.watchItems(prepJobId).first;
    final includedCount = items.where((i) => i.included).length;
    if (includedCount < 5) return null;

    final dim = (spec['network_dim'] as int?) ?? 32;
    final resolution = (spec['max_resolution'] as int?) ?? 512;
    final lr = (spec['learning_rate'] as num?)?.toDouble() ?? 0.0001;
    final preserveBodyFraming = (spec['preserve_body_framing'] as bool?) ?? true;
    final identityModelId = spec['identity_model_id'] as String?;
    final sendIdentityModelId = (spec['send_identity_model_id'] as bool?) ?? false;

    final epochs = math.max(
      1,
      math.min(
        10,
        _recommendedLoraSteps ~/ math.max(1, includedCount * dataset.repeats),
      ),
    );

    File? zip;
    try {
      zip = await lora.exportDataset(prepJobId);
      return await studio.enqueueInputs(
        serverId: serverId,
        type: 'train_lora',
        context: ArtifactContext(
          personId: personId,
          datasetId: dataset.id,
          identityModelId: identityModelId,
          loraBaseCheckpoint: baseCheckpoint,
        ),
        params: {
          'trigger_word': dataset.triggerWord,
          'output_name': 'character',
          'base_checkpoint': baseCheckpoint,
          'epochs': epochs,
          'network_dim': dim,
          'network_alpha': dim ~/ 2,
          'learning_rate': lr,
          'max_resolution': resolution,
          'batch_size': 1,
          if (preserveBodyFraming) 'preserve_body_framing': true,
          if (identityModelId != null && sendIdentityModelId)
            'identity_model_id': identityModelId,
        },
        inputs: {
          'dataset': [zip],
        },
        personId: personId,
      );
    } finally {
      if (zip != null && await zip.exists()) {
        try {
          await zip.delete();
        } on FileSystemException {
          // Best-effort temp archive cleanup.
        }
      }
    }
  }
}
