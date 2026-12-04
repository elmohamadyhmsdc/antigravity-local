import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';

import '../api/dtos/embedding.dart' show vectorFromBlob;
import '../db/app_database.dart';
import '../files/file_store.dart';
import '../../domain/identity/identity_selection.dart';
import '../../domain/scan/video_scan.dart';
import 'artifact_context.dart';
import 'ai_media_repository.dart';

class StudioRepository {
  StudioRepository(this.db, this.files);
  final AppDatabase db;
  final FileStore files;

  Future<ArtifactContext?> contextFor(String id) async {
    final row =
        await (db.select(db.settings)
              ..where((s) => s.key.equals('$artifactContextPrefix$id')))
            .getSingleOrNull();
    return ArtifactContext.decode(row?.value);
  }

  Future<String?> identityModelForDataset(String id) async {
    final exists = await (db.select(
      db.datasets,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
    return exists == null ? null : (await contextFor(id))?.identityModelId;
  }

  Future<String?> identityModelForLora(String id) async {
    final exists = await (db.select(
      db.loras,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
    return exists == null ? null : (await contextFor(id))?.identityModelId;
  }

  Stream<ArtifactContext?> watchContext(String id) =>
      (db.select(db.settings)
            ..where((s) => s.key.equals('$artifactContextPrefix$id')))
          .watchSingleOrNull()
          .map((row) => ArtifactContext.decode(row?.value));

  Stream<List<ResultRow>> watchResultsForMedia(
    int mediaId, {
    String? assetId,
  }) => db
      .customSelect(
        'SELECT r.*, c.value AS gallery_context FROM results r '
        'LEFT JOIN settings c ON c.key = ? || r.id '
        'ORDER BY r.created_at DESC',
        variables: [Variable.withString(artifactContextPrefix)],
        readsFrom: {db.results, db.settings},
      )
      .watch()
      .map(
        (rows) => [
          for (final row in rows)
            if (_matchesMedia(
              ArtifactContext.decode(
                row.readNullable<String>('gallery_context'),
              ),
              mediaId,
              assetId,
            ))
              db.results.map(row.data),
        ],
      );

  static bool _matchesMedia(
    ArtifactContext? context,
    int mediaId,
    String? assetId,
  ) =>
      context?.mediaId == mediaId ||
      context?.referenceMediaId == mediaId ||
      (assetId != null && context?.assetId == assetId);

  Future<List<String>> deletionItems(ResultRow row) async {
    final model = await (db.select(
      db.loras,
    )..where((item) => item.id.equals(row.id))).getSingleOrNull();
    final dataset = await (db.select(
      db.datasets,
    )..where((item) => item.id.equals(row.id))).getSingleOrNull();
    return [
      'Saved result and its private files',
      if (model != null) 'Trained LoRA: ${model.triggerWord}',
      if (dataset != null) 'Training dataset: ${dataset.triggerWord}',
    ];
  }

  Stream<List<JobRow>> watchJobs() => (db.select(
    db.jobs,
  )..orderBy([(j) => OrderingTerm.desc(j.createdAt)])).watch();
  Stream<JobRow?> watchJob(String id) =>
      (db.select(db.jobs)..where((j) => j.id.equals(id))).watchSingleOrNull();
  Future<JobRow?> job(String id) =>
      (db.select(db.jobs)..where((j) => j.id.equals(id))).getSingleOrNull();
  Stream<List<JobEventRow>> watchEvents(String id) =>
      (db.select(db.jobEvents)
            ..where((e) => e.jobId.equals(id))
            ..orderBy([(e) => OrderingTerm.desc(e.id)])
            ..limit(100))
          .watch();
  Stream<List<ResultRow>> watchResults() => (db.select(
    db.results,
  )..orderBy([(r) => OrderingTerm.desc(r.createdAt)])).watch();
  Stream<ResultRow?> watchResult(String id) => (db.select(
    db.results,
  )..where((r) => r.id.equals(id))).watchSingleOrNull();

  /// Smaller faces (px as the PC measured them) are not identity sources: the PC's own identity builder
  /// uses 80 too.
  static const sourceFaceMinPx = 80.0;

  /// The faces an identity is built from: this person's, best quality first. Faces the user hid, or
  /// that are marked as nobody's, and faces too small to carry an identity are not sources.
  Future<List<FaceRow>> sourceFaces(int personId) =>
      (db.select(db.faces)
            ..where(
              (f) =>
                  f.personId.equals(personId) &
                  f.hidden.equals(false) &
                  f.facePx.isBiggerOrEqualValue(sourceFaceMinPx) &
                  (f.ownership.isNull() | f.ownership.equals('none').not()),
            )
            ..orderBy([(f) => OrderingTerm.desc(f.qualityScore)])
            ..limit(100))
          .get();

  /// Current human face observations that may be reused by Reface.
  Future<List<FaceRow>> refaceSources(
    int personId, {
    Iterable<int>? faceIds,
    String? modelId,
  }) async {
    final ids = faceIds?.toSet();
    if (ids != null && ids.isEmpty) return const [];
    final rows = await db
        .customSelect(
          '''
      SELECT f.*
      FROM faces f
      WHERE f.person_id = ? AND f.kind = 'person' AND f.hidden = 0
        AND f.review_dismissed = 0 AND f.ownership IS NOT 'none'
        AND f.face_px >= ?
        AND NOT EXISTS (
          SELECT 1 FROM review_doubtful d
          WHERE d.face_id = f.id AND d.person_id = f.person_id
        )
        ${modelId == null ? '' : 'AND f.model_id = ?'}
        ${ids == null ? '' : 'AND f.id IN (${List.filled(ids.length, '?').join(',')})'}
      ORDER BY f.quality_score DESC, f.id
      LIMIT 100
      ''',
          variables: [
            Variable.withInt(personId),
            Variable.withReal(sourceFaceMinPx),
            if (modelId != null) Variable.withString(modelId),
            if (ids != null)
              for (final id in ids) Variable.withInt(id),
          ],
          readsFrom: {db.faces, db.reviewDoubtful},
        )
        .get();
    return [for (final row in rows) db.faces.map(row.data)];
  }

  /// Saved album profiles remain usable while their source faces still belong to this person.
  Future<String?> savedRefaceProfile(int personId, String modelId) =>
      db.transaction(() async {
        final json = await db.setting('identity_bundle_$personId');
        if (json == null) return null;
        try {
          final bundle = jsonDecode(json);
          if (bundle is! Map ||
              bundle['schema_version'] != '1.0' ||
              bundle['algorithm_version'] != 'identity_v1' ||
              bundle['primary_embedding'] is! List ||
              (bundle['primary_embedding'] as List).length != 512) {
            return null;
          }
          final stored = await db.setting(identityBundleSourcesKey(personId));
          if (stored != null && stored.isNotEmpty) {
            final context = ArtifactContext.decode(stored);
            if (context == null ||
                context.sourceFaceIds.isEmpty ||
                context.personId != personId ||
                context.identityModelId != modelId) {
              return null;
            }
            final faces = await refaceSources(
              personId,
              faceIds: context.sourceFaceIds,
              modelId: modelId,
            );
            if (faces.length != context.sourceFaceIds.length) return null;
          }
          return json;
        } on FormatException {
          return null;
        }
      });

  /// [count] faces for the default source selection: only faces that really look like the person (a
  /// stranger grouped in by mistake is left out - the swap would learn their face), no near-identical
  /// pictures, then the best one first and each time the face that adds the most (quality plus how far
  /// its head pose is from the ones already picked), so the identity sees profiles and tilted heads, not
  /// twenty frontal shots of one sitting. See [selectIdentity].
  static List<FaceRow> diverseSources(List<FaceRow> faces, int count) {
    final byId = {for (final f in faces) f.id: f};
    final candidates = <IdentityFace>[];
    for (final f in faces) {
      try {
        candidates.add(
          IdentityFace(
            id: f.id,
            embedding: vectorFromBlob(f.embedding),
            quality: f.qualityScore,
            yaw: f.yaw,
            pitch: f.pitch,
          ),
        );
      } on FormatException {
        // a damaged vector is no source
      }
    }
    final selection = selectIdentity(candidates, top: count);
    return [for (final f in selection.kept) byId[f.id]!];
  }

  static List<Map<String, dynamic>> encodeFaces(
    Iterable<FaceRow> faces,
    String modelId,
  ) {
    final chosen = faces.toList();
    if (chosen.isEmpty || chosen.any((f) => f.modelId != modelId)) {
      throw const FormatException(
        'Choose source faces that use the PC embedding model.',
      );
    }
    return [
      for (final f in chosen)
        {
          'embedding': base64Encode(f.embedding),
          'quality': f.qualityScore,
          'pose': {
            'yaw': f.yaw ?? 0,
            'pitch': f.pitch ?? 0,
            'roll': f.roll ?? 0,
          },
        },
    ];
  }

  Future<String> enqueue({
    required String serverId,
    required String type,
    required Map<String, dynamic> params,
    required File target,
    required bool video,
    File? identityBundle,
    File? dfmFile,
    int? personId,
    ArtifactContext? context,
    String? expectedTargetSha,
  }) async {
    return enqueueInputs(
      serverId: serverId,
      type: type,
      params: params,
      inputs: {
        'target': [target],
        if (identityBundle != null) 'identity_bundle': [identityBundle],
        if (dfmFile != null) 'dfm': [dfmFile],
      },
      personId: personId,
      context: context,
      expectedTargetSha: expectedTargetSha,
    );
  }

  Future<String> enqueueRefacePhotoLora({
    required String serverId,
    required Map<String, dynamic> params,
    required File target,
    required File loraFile,
    File? identityBundle,
    int? personId,
    ArtifactContext? context,
    String? expectedTargetSha,
  }) {
    return enqueueInputs(
      serverId: serverId,
      type: 'reface_photo_lora',
      params: params,
      inputs: {
        'target': [target],
        'lora': [loraFile],
        if (identityBundle != null) 'identity_bundle': [identityBundle],
      },
      personId: personId,
      context: context,
      expectedTargetSha: expectedTargetSha,
    );
  }

  Future<String> enqueueBuildDfmFaceset({
    required String serverId,
    required Map<String, dynamic> params,
    required List<File> images,
    int? personId,
    ArtifactContext? context,
  }) {
    return enqueueInputs(
      serverId: serverId,
      type: 'build_dfm_faceset',
      params: params,
      inputs: {'images': images},
      personId: personId,
      context: context,
    );
  }

  Future<String> enqueueTrainDfm({
    required String serverId,
    required Map<String, dynamic> params,
    required File facesetZip,
    File? targetVideo,
    int? personId,
    ArtifactContext? context,
  }) {
    return enqueueInputs(
      serverId: serverId,
      type: 'train_dfm',
      params: params,
      inputs: {
        'faceset': [facesetZip],
        if (targetVideo != null) 'target_video': [targetVideo],
      },
      personId: personId,
      context: context,
    );
  }

  Future<String> enqueueInputs({
    required String serverId,
    required String type,
    required Map<String, dynamic> params,
    required Map<String, List<File>> inputs,
    int? personId,
    ArtifactContext? context,
    String? expectedTargetSha,
  }) async {
    if (inputs.isEmpty || inputs.values.any((list) => list.isEmpty)) {
      throw const FormatException('Choose input files.');
    }
    final contextIds = {
      if (context?.mediaId != null) context!.mediaId!,
      if (context?.referenceMediaId != null) context!.referenceMediaId!,
    };
    final aiMedia = AiMediaRepository(db, null);
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';
    final stagedFiles = <String, String>{};
    final stagedPaths = <String>[];
    final wireInputs = <String, dynamic>{};
    String? firstPath, firstSha;
    var firstSize = 0;
    try {
      for (final slot in inputs.entries) {
        final hashes = <String>[];
        for (var index = 0; index < slot.value.length; index++) {
          final relative = 'work/$id/${slot.key}-$index.bin';
          stagedPaths.add(relative);
          final staged = files.resolve(relative);
          await staged.parent.create(recursive: true);
          await slot.value[index].copy(staged.path);
          final size = await staged.length();
          if (size <= 0) throw const FormatException('An input file is empty.');
          final hash = await isolatedFileSha256(staged.path);
          if (const {
            'target',
            'target_video',
            'images',
            'video',
            'reference',
            'refs',
            'items',
          }.contains(slot.key)) {
            if (slot.value[index].uri.pathSegments.last.startsWith(
              'Antigravity-AI-',
            )) {
              throw const FormatException(
                'AI-generated media is excluded from analysis.',
              );
            }
            await aiMedia.requireOriginalDigest(hash);
          }
          stagedFiles[hash] = relative;
          if (slot.key == 'target' &&
              expectedTargetSha != null &&
              hash != expectedTargetSha) {
            throw const FormatException(
              'The target file changed. Reopen it and prepare new references.',
            );
          }
          hashes.add(hash);
          firstPath ??= relative;
          firstSha ??= hash;
          if (firstSize == 0) firstSize = size;
        }
        wireInputs[slot.key] = const ['images', 'refs'].contains(slot.key)
            ? hashes
            : hashes.single;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.transaction(() async {
        if (contextIds.isNotEmpty &&
            (await (db.select(db.media)..where(
                      (m) => m.id.isIn(contextIds) & m.aiOrigin.isNotNull(),
                    ))
                    .get())
                .isNotEmpty) {
          throw const FormatException(
            'AI-generated media is excluded from analysis.',
          );
        }
        await db
            .into(db.jobs)
            .insert(
              JobsCompanion.insert(
                id: id,
                serverId: serverId,
                type: type,
                requestJson: jsonEncode({
                  'client_job_id': id,
                  'type': type,
                  'inputs': wireInputs,
                  'params': params,
                }),
                targetPath: firstPath!,
                targetSha: firstSha!,
                targetSize: firstSize,
                inputFiles: Value(jsonEncode(stagedFiles)),
                personId: Value(personId),
                status: 'uploading',
                createdAt: now,
                updatedAt: now,
              ),
            );
        if (context != null) {
          await db
              .into(db.settings)
              .insertOnConflictUpdate(
                SettingsCompanion.insert(
                  key: '$artifactContextPrefix$id',
                  value: jsonEncode(context.toJson()),
                ),
              );
        }
      });
      return id;
    } catch (_) {
      for (final relative in stagedPaths) {
        await files.delete(relative);
      }
      rethrow;
    }
  }

  Future<void> update(String id, JobsCompanion row) => db.transaction(() async {
    final before = await job(id);
    if (before == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await (db.update(db.jobs)..where((j) => j.id.equals(id))).write(
      row.copyWith(
        updatedAt: row.updatedAt.present ? row.updatedAt : Value(now),
      ),
    );
    final status = row.status.present ? row.status.value : before.status;
    final message = row.message.present ? row.message.value : before.message;
    final error = row.error.present ? row.error.value : before.error;
    if (status != before.status ||
        (message != null && message != before.message) ||
        (error != null && error != before.error)) {
      final text = error ?? message;
      await db
          .into(db.jobEvents)
          .insert(
            JobEventsCompanion.insert(
              jobId: id,
              status: status,
              message: Value(text?.substring(0, min(text.length, 512))),
              createdAt: now,
            ),
          );
      await db.customUpdate(
        'DELETE FROM job_events WHERE job_id = ? AND id NOT IN '
        '(SELECT id FROM job_events WHERE job_id = ? ORDER BY id DESC LIMIT 100)',
        variables: [Variable.withString(id), Variable.withString(id)],
        updates: {db.jobEvents},
      );
    }
  });

  Future<void> favourite(ResultRow row) =>
      (db.update(db.results)..where((r) => r.id.equals(row.id))).write(
        ResultsCompanion(favourite: Value(!row.favourite)),
      );

  Future<void> deleteResult(ResultRow row) async {
    final datasetFiles = await (db.select(
      db.datasetItems,
    )..where((i) => i.datasetId.equals(row.id))).get();
    await db.transaction(() async {
      await (db.delete(db.results)..where((r) => r.id.equals(row.id))).go();
      // A pending server cleanup must still be retried after the local result
      // is deleted. Completed jobs retry ACK only; they never download again.
      await update(row.id, const JobsCompanion(status: Value('completed')));
      await (db.delete(db.loras)..where((l) => l.id.equals(row.id))).go();
      await (db.delete(db.datasets)..where((d) => d.id.equals(row.id))).go();
      await (db.delete(
        db.settings,
      )..where((s) => s.key.equals('$artifactContextPrefix${row.id}'))).go();
    });
    await files.deleteAll([row.path, row.originalPath]);
    await files.deleteAll(datasetFiles.map((i) => i.path));
  }
}
