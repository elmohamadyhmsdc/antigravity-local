import 'dart:convert';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../data/db/app_database.dart';
import '../../data/files/file_store.dart';
import '../../data/repositories/artifact_context.dart';
import '../../data/repositories/dfm_repository.dart';
import '../scan/video_scan.dart' show isolatedFileSha256;

/// Imports only verified archives into private paths. Rows are committed with the owning result.
class ArtifactStore {
  ArtifactStore(this.db, this.files);
  final AppDatabase db;
  final FileStore files;

  Future<Future<void> Function()> stage(
    JobRow job,
    String relative, {
    Map<String, dynamic> metadata = const {},
  }) async {
    final request = jsonDecode(job.requestJson) as Map<String, dynamic>;
    final params = request['params'] as Map<String, dynamic>;
    final returnedModel = metadata['identity_model_id'];
    final requestedModel = params['identity_model_id'];
    if (returnedModel != null &&
        (!const ['buffalo_l@1', 'ccip-caformer24@1'].contains(returnedModel) ||
            (requestedModel != null && returnedModel != requestedModel))) {
      throw const FormatException(
        'Result identity model does not match the request.',
      );
    }
    Future<void> commitContext({String? resultId}) async {
      final key = '$artifactContextPrefix${job.id}';
      final row = await (db.select(
        db.settings,
      )..where((s) => s.key.equals(key))).getSingleOrNull();
      final existing = ArtifactContext.decode(row?.value);
      final engine = metadata['engine'] is String
          ? metadata['engine'] as String
          : (job.type == 'reface_photo_lora' ? 'reface_photo_lora' : null);
      final warnings = metadata['warnings'] is List
          ? [
              for (final w in metadata['warnings'])
                if (w is String) w,
            ].take(8).toList()
          : <String>[];
      if (existing == null &&
          returnedModel == null &&
          engine == null &&
          warnings.isEmpty) {
        return;
      }
      final json = {...?existing?.toJson()};
      if (returnedModel != null) json['identityModelId'] = returnedModel;
      if (engine != null) json['executionEngine'] = engine;
      if (warnings.isNotEmpty) json['qualityWarnings'] = warnings;
      await db.putSetting(
        '$artifactContextPrefix${resultId ?? job.id}',
        jsonEncode(json),
      );
    }

    if (job.type == 'train_lora') {
      return () async {
        await commitContext();
        await db
            .into(db.loras)
            .insertOnConflictUpdate(
              LorasCompanion.insert(
                id: job.id,
                personId: Value(job.personId),
                path: relative,
                triggerWord: params['trigger_word'] as String,
                createdAt: DateTime.now().millisecondsSinceEpoch,
              ),
            );
      };
    }
    if (job.type == 'build_identity') {
      return () async {
        await commitContext();
        final file = files.resolve(relative);
        if (await file.exists()) {
          final content = await file.readAsString();
          final parsed = jsonDecode(content) as Map<String, dynamic>;
          if (parsed['schema_version'] != '1.0' ||
              !parsed.containsKey('primary_embedding')) {
            throw const FormatException('Invalid identity bundle artifact.');
          }
          await db.transaction(() async {
            final personId = job.personId;
            if (personId != null) {
              final contextJson = await db.setting('$artifactContextPrefix${job.id}');
              final context = ArtifactContext.decode(contextJson);
              await db.putSetting('identity_bundle_$personId', content);
              await db.putSetting(
                identityBundleSourcesKey(personId),
                context != null && context.sourceFaceIds.isNotEmpty
                    ? jsonEncode(context.toJson())
                    : '',
              );
            }
            await db.putSetting('identity_bundle_${job.id}', content);
          });
        }
      };
    }
    if (job.type == 'build_dfm_faceset') {
      final sourceFile = files.resolve(relative);
      if (!await sourceFile.exists() || await sourceFile.length() <= 0) {
        throw const FormatException('DFM faceset archive is missing or empty.');
      }
      final stream = InputFileStream(sourceFile.path);
      var imageCount = 0;
      try {
        final archive = ZipDecoder().decodeStream(stream);
        if (archive.isEmpty || archive.length > 2048) {
          throw const FormatException('Invalid DFM faceset archive.');
        }
        for (final entry in archive.files) {
          if (!entry.isFile) continue;
          files.resolve('dfm_facesets/${job.id}/${entry.name}');
          final ext = p.posix.extension(entry.name).toLowerCase();
          if (const ['.jpg', '.jpeg', '.png'].contains(ext)) {
            imageCount++;
          }
        }
      } finally {
        await stream.close();
      }
      final kept = metadata['faces_kept'] is int
          ? metadata['faces_kept'] as int
          : imageCount;
      if (kept <= 0) {
        throw const FormatException('The DFM faceset contains no faces.');
      }
      final destRelative = 'dfm_facesets/${job.id}.zip';
      final destFile = files.resolve(destRelative);
      await destFile.parent.create(recursive: true);
      if (relative != destRelative) {
        await sourceFile.copy(destFile.path);
      }
      final sha = await isolatedFileSha256(destFile.path);
      return () async {
        await commitContext();
        await DfmRepository(db, files).saveFaceset(
          DfmFacesetRecord(
            id: job.id,
            personId: job.personId,
            path: destRelative,
            faceCount: kept,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            sha256: sha,
          ),
        );
      };
    }
    if (job.type == 'train_dfm') {
      final sourceFile = files.resolve(relative);
      if (!await sourceFile.exists()) {
        throw const FormatException('Trained DFM artifact is missing.');
      }
      final sizeBytes = await sourceFile.length();
      if (sizeBytes <= 0) {
        throw const FormatException('Trained DFM artifact is empty.');
      }
      final destRelative = 'dfms/${job.id}.dfm';
      final destFile = files.resolve(destRelative);
      await destFile.parent.create(recursive: true);
      if (relative != destRelative) {
        await sourceFile.copy(destFile.path);
      }
      final sha = await isolatedFileSha256(destFile.path);
      final name = metadata['model_name'] is String
          ? metadata['model_name'] as String
          : (params['model_name'] is String
                ? params['model_name'] as String
                : 'dfm_${job.id}');
      final architecture = metadata['architecture'] is String
          ? metadata['architecture'] as String
          : (params['architecture'] is String
                ? params['architecture'] as String
                : 'amp');
      final resolution = metadata['resolution'] is int
          ? metadata['resolution'] as int
          : (params['resolution'] is int ? params['resolution'] as int : 192);
      final iterations = metadata['iterations'] is int
          ? metadata['iterations'] as int
          : (params['target_iterations'] is int
                ? params['target_iterations'] as int
                : 50000);
      return () async {
        await commitContext();
        await DfmRepository(db, files).saveModel(
          DfmModelRecord(
            id: job.id,
            personId: job.personId,
            name: name,
            path: destRelative,
            architecture: architecture,
            resolution: resolution,
            iterations: iterations,
            createdAt: DateTime.now().millisecondsSinceEpoch,
            sha256: sha,
            sizeBytes: sizeBytes,
          ),
        );
      };
    }
    if (!const [
      'build_lora_dataset',
      'generate_lora_images',
    ].contains(job.type)) {
      return commitContext;
    }
    final stream = InputFileStream(files.resolve(relative).path);
    try {
      final archive = ZipDecoder().decodeStream(stream);
      if (archive.length > 2048) {
        throw const FormatException('Too many files in result bundle.');
      }
      var size = 0;
      final items = <({String path, String caption, int size, String sha})>[];
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        files.resolve(
          'bundles/${job.id}/${entry.name}',
        ); // reject paths before basename conversion
        size += entry.size;
        if (size > 512 * 1024 * 1024 || entry.size > 32 * 1024 * 1024) {
          throw const FormatException('Result bundle is too large.');
        }
        final ext = p.posix.extension(entry.name).toLowerCase();
        if (ext == '.txt') continue;
        if (!const ['.jpg', '.jpeg', '.png'].contains(ext)) {
          throw const FormatException('Unexpected result bundle file.');
        }
        final name = p.posix.basename(entry.name);
        final path =
            '${job.type == 'build_lora_dataset' ? 'datasets' : 'portraits'}/${job.id}/$name';
        if (items.any((item) => item.path == path)) {
          throw const FormatException('Duplicate result image name.');
        }
        final captionEntry = archive.findFile(
          '${p.posix.withoutExtension(entry.name)}.txt',
        );
        if (job.type == 'build_lora_dataset' &&
            (captionEntry == null || captionEntry.size > 8192)) {
          throw const FormatException(
            'A dataset caption is missing or too long.',
          );
        }
        final caption = captionEntry == null
            ? ''
            : utf8.decode(captionEntry.content);
        final bytes = entry.content;
        await files.write(path, bytes);
        items.add((
          path: path,
          caption: caption,
          size: bytes.length,
          sha: sha256.convert(bytes).toString(),
        ));
      }
      if (items.isEmpty) {
        throw const FormatException('The result bundle contains no images.');
      }
      return () async {
        await commitContext();
        if (job.type == 'build_lora_dataset') {
          await db
              .into(db.datasets)
              .insertOnConflictUpdate(
                DatasetsCompanion.insert(
                  id: job.id,
                  personId: Value(job.personId),
                  triggerWord: params['trigger_word'] as String,
                  repeats: Value((params['repeats'] as int?) ?? 20),
                  createdAt: DateTime.now().millisecondsSinceEpoch,
                ),
              );
          await (db.delete(
            db.datasetItems,
          )..where((i) => i.datasetId.equals(job.id))).go();
          for (final item in items) {
            await db
                .into(db.datasetItems)
                .insert(
                  DatasetItemsCompanion.insert(
                    datasetId: job.id,
                    path: item.path,
                    caption: item.caption,
                  ),
                );
          }
        } else {
          for (var index = 0; index < items.length; index++) {
            final item = items[index];
            await commitContext(resultId: '${job.id}-$index');
            await db
                .into(db.results)
                .insertOnConflictUpdate(
                  ResultsCompanion.insert(
                    id: '${job.id}-$index',
                    type: job.type,
                    path: item.path,
                    originalPath: item.path,
                    mime: 'image/png',
                    sizeBytes: item.size,
                    sha256: item.sha,
                    personId: Value(job.personId),
                    createdAt: DateTime.now().millisecondsSinceEpoch,
                  ),
                );
          }
        }
      };
    } finally {
      await stream.close();
    }
  }
}
