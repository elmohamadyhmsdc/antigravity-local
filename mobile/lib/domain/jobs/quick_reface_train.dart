import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/api/dtos/embedding.dart';
import '../../data/api/dtos/system.dart';
import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../../data/repositories/artifact_context.dart';
import '../../data/repositories/curation_queries.dart';
import '../../data/repositories/dfm_repository.dart';
import '../../domain/curation/auto_dataset_curator.dart';
import '../../domain/curation/training_view.dart';
import '../../features/lora/lora_screens.dart' show datasetIdentityAnchor;
import '../../features/people/training_export_controller.dart'
    show cropSourceProvider;
import '../../features/studio/studio_helpers.dart' show privatePickedPhoto;
import '../../library_providers.dart';
import '../../studio_providers.dart';

/// Result of launching a one-tap Reface model training flow.
class QuickTrainLaunchResult {
  const QuickTrainLaunchResult({
    this.dfmJobId,
    this.loraJobId,
    this.reusedFaceset = false,
  });

  final String? dfmJobId;
  final String? loraJobId;
  final bool reusedFaceset;

  String? get primaryJobId => dfmJobId ?? loraJobId;
}

/// Curates a person's photos and enqueues one-tap DFM and/or Face LoRA training
/// with automatic prep-to-train chaining via [AutoTrainCoordinator].
class QuickRefaceTrainService {
  QuickRefaceTrainService(this.ref);

  final WidgetRef ref;

  static String defaultDfmModelName(
    String? name, {
    String architecture = 'amp',
    int resolution = 192,
  }) {
    final cleaned = (name ?? 'person')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final base = cleaned.isEmpty ? 'person' : cleaned;
    final candidate = '${base}_${architecture}_$resolution';
    return candidate.length > 64 ? candidate.substring(0, 64) : candidate;
  }

  static String defaultLoraTriggerWord(String? name, int personId) {
    final cleaned = (name ?? '')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final raw = cleaned.isEmpty || !RegExp(r'^[a-z]').hasMatch(cleaned)
        ? 'person_$personId'
        : cleaned;
    final padded = raw.length < 3 ? '${raw}_$personId' : raw;
    return padded.length > 64 ? padded.substring(0, 64) : padded;
  }

  static String? pickFaceLoraBaseCheckpoint(Capabilities caps) {
    final bases = caps.loraBaseCheckpoints;
    if (bases.isEmpty) return null;
    for (final base in bases) {
      final lower = base.toLowerCase();
      if (lower.contains('realistic') || lower.contains('photo')) {
        return base;
      }
    }
    return bases.first;
  }

  static String? glintAnchor(List<FaceRow> faces) {
    final withGlint = faces
        .where((f) => f.glintEmbedding != null && f.glintEmbedding!.isNotEmpty)
        .take(40)
        .toList();
    if (withGlint.isEmpty) return null;
    final mean = Float32List(embeddingDim);
    for (final face in withGlint) {
      try {
        final vector = vectorFromBlob(face.glintEmbedding!);
        if (vector.length != embeddingDim ||
            vector.any((v) => !v.isFinite) ||
            !face.qualityScore.isFinite) {
          continue;
        }
        final weight = math.max(face.qualityScore, 0.001);
        for (var i = 0; i < embeddingDim; i++) {
          mean[i] += vector[i] * weight;
        }
      } on FormatException {
        continue;
      }
    }
    final norm = math.sqrt(mean.fold<double>(0, (s, v) => s + v * v));
    if (!norm.isFinite || norm < 1e-8) return null;
    for (var i = 0; i < embeddingDim; i++) {
      mean[i] /= norm;
    }
    return encodeVector(mean);
  }

  /// One-tap Video Model (.dfm): reuses [existingFaceset] if available and valid
  /// on disk (unless [customCandidates] or [extraFiles] are supplied), otherwise
  /// builds a faceset and auto-chains `train_dfm`.
  Future<({String jobId, bool reusedFaceset})> buildAndTrainDfm({
    required Capabilities caps,
    required int personId,
    required String personName,
    String? modelName,
    String architecture = 'amp',
    int resolution = 192,
    int targetIterations = 50000,
    File? targetVideo,
    DfmFacesetRecord? existingFaceset,
    List<CurationCandidate>? customCandidates,
    List<File> extraFiles = const [],
  }) async {
    if (!caps.engines.dfmTrain) {
      throw const FormatException('DeepFaceLab training is unavailable on this PC.');
    }
    final resolvedName = (modelName == null || modelName.trim().isEmpty)
        ? defaultDfmModelName(
            personName,
            architecture: architecture,
            resolution: resolution,
          )
        : modelName.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(resolvedName)) {
      throw const FormatException(
        'Model name must be 1–64 letters, digits, underscores, or hyphens.',
      );
    }
    if (architecture == 'saehd' && targetVideo == null) {
      throw const FormatException(
        'Choose a target video for target-specific training.',
      );
    }

    final hasCustomSelection =
        customCandidates != null || extraFiles.isNotEmpty;
    final fileStore = ref.read(fileStoreProvider);
    DfmFacesetRecord? reusable = hasCustomSelection ? null : existingFaceset;
    if (!hasCustomSelection && reusable == null) {
      final saved = await ref
          .read(dfmRepositoryProvider)
          .watchFacesetsForPerson(personId)
          .first;
      if (saved.isNotEmpty) {
        reusable = saved.first;
      }
    }
    if (reusable != null) {
      final facesetFile = fileStore.resolve(reusable.path);
      if (await facesetFile.exists() && await facesetFile.length() > 0) {
        final batchSize = resolution == 128 ? 8 : (resolution == 192 ? 4 : 2);
        final jobId = await ref
            .read(studioRepositoryProvider)
            .enqueueTrainDfm(
              serverId: caps.serverId,
              params: {
                'model_name': resolvedName,
                'architecture': architecture,
                'resolution': resolution,
                'target_iterations': targetIterations,
                'batch_size': batchSize,
              },
              facesetZip: facesetFile,
              targetVideo: architecture == 'saehd' ? targetVideo : null,
              personId: personId,
              context: ArtifactContext(
                personId: personId,
                executionEngine: 'train_dfm',
              ),
            );
        ref.read(jobTrackerProvider).start();
        return (jobId: jobId, reusedFaceset: true);
      }
    }

    final faces = await ref
        .read(studioRepositoryProvider)
        .refaceSources(personId, modelId: caps.embeddingModelId);
    if (faces.isEmpty) {
      throw const FormatException(
        'No readable face images were found for this person.',
      );
    }

    final temporary = <File>[];
    try {
      final anchorV1 = datasetIdentityAnchor(faces, caps.embeddingModelId);
      final anchorV2 = glintAnchor(faces);

      final selectedCandidates =
          customCandidates ??
          const AutoDatasetCurator(
            mode: CurationDatasetMode.faceOnly,
            targetFaceOnlyCount: 96,
          )
              .curate(
                await ref
                    .read(curationQueriesProvider)
                    .loadCandidatesForPerson(personId),
              )
              .faces;

      const maxImages = 128;
      final files = <File>[];
      final mediaLib = ref.read(mediaLibraryProvider);
      final source = ref.read(cropSourceProvider);
      var openedSource = false;
      try {
        for (final c in selectedCandidates) {
          if (files.length >= maxImages) break;
          if (c.refId != null) {
            openedSource = true;
            final view = await readTrainingView(source, c);
            if (view != null) {
              final f = await privatePickedPhoto(ref, view.jpeg);
              temporary.add(f);
              files.add(f);
              continue;
            }
          }
          File? original;
          if (!c.isVideo && mediaLib is OriginalMediaLibrary) {
            original = await (mediaLib as OriginalMediaLibrary).originalFile(
              c.assetId,
            );
          }
          if (original == null || !await original.exists()) {
            final bytes = await mediaLib.viewerImage(c.assetId);
            if (bytes != null) {
              original = await privatePickedPhoto(ref, bytes);
              temporary.add(original);
            }
          }
          if (original != null && await original.exists()) {
            files.add(original);
          }
        }
      } finally {
        if (openedSource) await source.close();
      }

      for (final extra in extraFiles) {
        if (files.length >= maxImages) break;
        if (await extra.exists() && await extra.length() > 0) {
          files.add(extra);
        }
      }

      if (files.isEmpty && !hasCustomSelection) {
        for (final face in faces.take(96)) {
          final path = face.cropPath;
          if (path == null) continue;
          final crop = fileStore.resolve(path);
          if (await crop.exists() && await crop.length() > 0) {
            files.add(crop);
          }
        }
      }

      if (files.isEmpty) {
        throw const FormatException(
          'No readable face images were found for this person.',
        );
      }

      final label = personName.trim().replaceAll(RegExp(r'\s+'), '_');
      final maxFaces = math.max(96, files.length).clamp(8, maxImages);
      final prepJobId = await ref
          .read(studioRepositoryProvider)
          .enqueueBuildDfmFaceset(
            serverId: caps.serverId,
            params: {
              'anchor_embedding': anchorV1,
              'anchor_embedding_v2': ?anchorV2,
              if (label.isNotEmpty)
                'label': label.length > 64 ? label.substring(0, 64) : label,
              'max_faces': maxFaces,
            },
            images: files,
            personId: personId,
            context: ArtifactContext(
              personId: personId,
              identityModelId: caps.embeddingModelId,
              executionEngine: 'build_dfm_faceset',
            ),
          );

      await ref.read(autoTrainCoordinatorProvider).scheduleDfmAfterFaceset(
        prepJobId: prepJobId,
        serverId: caps.serverId,
        personId: personId,
        modelName: resolvedName,
        architecture: architecture,
        resolution: resolution,
        targetIterations: targetIterations,
        targetVideoPath: architecture == 'saehd' ? targetVideo?.path : null,
      );

      ref.read(jobTrackerProvider).start();
      return (jobId: prepJobId, reusedFaceset: false);
    } finally {
      for (final file in temporary) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          // Best-effort scratch cleanup.
        }
      }
    }
  }

  /// One-tap Photo Model (Face LoRA): auto-curates face photos, builds the
  /// dataset, and auto-chains `train_lora` immediately on completion.
  Future<String> buildAndTrainFaceLora({
    required Capabilities caps,
    required int personId,
    required String personName,
  }) async {
    if (!caps.engines.loraTrain) {
      throw const FormatException('LoRA training is unavailable on this PC.');
    }
    final baseCheckpoint = pickFaceLoraBaseCheckpoint(caps);
    if (baseCheckpoint == null) {
      throw const FormatException(
        'No LoRA base checkpoint is installed on this PC.',
      );
    }

    final candidates = await ref
        .read(curationQueriesProvider)
        .loadCandidatesForPerson(personId);
    final curated = const AutoDatasetCurator(
      mode: CurationDatasetMode.faceOnly,
    ).curate(candidates);
    if (curated.faces.length < 5) {
      throw const FormatException(
        'At least 5 sharp photos of this person are needed to train a Face LoRA.',
      );
    }

    final temporary = <File>[];
    try {
      final photos = <File>[];
      final views = <String>[];
      final outlines = <List<double>?>[];
      final mediaLib = ref.read(mediaLibraryProvider);
      final source = ref.read(cropSourceProvider);
      final useViews = caps.engines.loraFullBody;
      var openedSource = false;

      try {
        for (final c in curated.faces.take(24)) {
          if (useViews && c.refId != null) {
            openedSource = true;
            final view = await readTrainingView(source, c);
            if (view != null) {
              final f = await privatePickedPhoto(ref, view.jpeg);
              temporary.add(f);
              photos.add(f);
              views.add(view.view);
              outlines.add(view.outline);
              continue;
            }
          }
          File? file;
          if (mediaLib is OriginalMediaLibrary) {
            file = await (mediaLib as OriginalMediaLibrary).originalFile(
              c.assetId,
            );
          }
          if (file == null || !await file.exists()) {
            final bytes = await mediaLib.viewerImage(c.assetId);
            if (bytes != null) {
              file = await privatePickedPhoto(ref, bytes);
              temporary.add(file);
            }
          }
          if (file != null && await file.exists()) {
            photos.add(file);
            views.add('original');
            outlines.add(null);
          }
        }
      } finally {
        if (openedSource) await source.close();
      }

      if (photos.length < 5) {
        throw FormatException(
          'Only ${photos.length} readable photos were found (need at least 5).',
        );
      }

      final faces = await ref
          .read(studioRepositoryProvider)
          .sourceFaces(personId);
      const identityModel = 'buffalo_l@1';
      final anchor = datasetIdentityAnchor(faces, identityModel);
      final triggerWord = defaultLoraTriggerWord(personName, personId);

      final prepJobId = await ref
          .read(studioRepositoryProvider)
          .enqueueInputs(
            serverId: caps.serverId,
            type: 'build_lora_dataset',
            context: ArtifactContext(
              personId: personId,
              identityModelId: identityModel,
            ),
            params: {
              'trigger_word': triggerWord,
              'repeats': 20,
              'anchor_embedding': anchor,
              if (useViews) 'training_views': views,
              if (useViews && outlines.any((o) => o != null))
                'training_outlines': outlines,
              if (caps.engines.loraFaceOnly) 'dataset_mode': 'face_only',
              if (caps.hasOperationSupport) 'identity_model_id': identityModel,
            },
            inputs: {'images': photos},
            personId: personId,
          );

      await ref.read(autoTrainCoordinatorProvider).scheduleLoraAfterDataset(
        prepJobId: prepJobId,
        serverId: caps.serverId,
        personId: personId,
        baseCheckpoint: baseCheckpoint,
        preserveBodyFraming: caps.engines.loraFullBody,
        identityModelId: identityModel,
        sendIdentityModelId: caps.hasOperationSupport,
      );

      ref.read(jobTrackerProvider).start();
      return prepJobId;
    } finally {
      for (final file in temporary) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          // Best-effort scratch cleanup.
        }
      }
    }
  }
}
