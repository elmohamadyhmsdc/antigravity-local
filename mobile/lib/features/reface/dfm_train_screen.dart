import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/api/dtos/embedding.dart';
import '../../data/api/dtos/system.dart';
import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../../data/repositories/artifact_context.dart';
import '../../data/repositories/curation_queries.dart';
import '../../data/repositories/dfm_repository.dart';
import '../../domain/curation/auto_dataset_curator.dart';
import '../../domain/curation/training_view.dart';
import '../../domain/jobs/quick_reface_train.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../jobs/jobs_screen.dart' show jobStatusLabel, jobTypeLabel;
import '../lora/lora_screens.dart' show datasetIdentityAnchor;
import '../people/training_export_controller.dart' show cropSourceProvider;
import '../settings/background_screen.dart';
import '../shared/image_preview.dart';
import '../shared/person_picker.dart';
import '../shared/screen_layout.dart';
import '../studio/studio_helpers.dart';
import 'dfm_faceset_review_screen.dart';
import 'reface_media.dart';

/// Builds a faceset from a person's gallery faces and trains a reusable `.dfm` video model.
class DfmTrainScreen extends ConsumerStatefulWidget {
  const DfmTrainScreen({super.key, this.personId});

  final int? personId;

  @override
  ConsumerState<DfmTrainScreen> createState() => _DfmTrainScreenState();
}

class _DfmTrainScreenState extends ConsumerState<DfmTrainScreen> {
  int? _personId;
  String? _personName;
  List<FaceRow> _faces = const [];
  int _glintFaceCount = 0;
  List<CurationCandidate> _autoPickedFaces = const [];
  DfmFacesetSelection _selection = const DfmFacesetSelection();

  String _architecture = 'amp';
  int _resolution = 192;
  int _iterations = 50000;
  File? _targetVideo;
  String? _selectedFacesetId;
  final TextEditingController _nameController = TextEditingController();

  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _personId = widget.personId;
    if (widget.personId != null) {
      Future<void>.microtask(() => _loadPerson(widget.personId!));
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  String _defaultModelName(String? name) {
    final cleaned = (name ?? 'person')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final base = cleaned.isEmpty ? 'person' : cleaned;
    final candidate = '${base}_${_architecture}_$_resolution';
    return candidate.length > 64 ? candidate.substring(0, 64) : candidate;
  }

  Future<void> _loadPerson(int id) async {
    try {
      final caps = studioCapabilities(ref.read(serverStatusProvider).value);
      final modelId = caps?.embeddingModelId ?? 'buffalo_l@1';
      final faces = await ref
          .read(studioRepositoryProvider)
          .refaceSources(id, modelId: modelId);
      final db = ref.read(databaseProvider);
      final person = await (db.select(
        db.persons,
      )..where((p) => p.id.equals(id))).getSingleOrNull();
      if (person == null || person.kind != 'person') {
        throw const FormatException(
          'DFM training is available for people only.',
        );
      }
      final candidates = await ref
          .read(curationQueriesProvider)
          .loadCandidatesForPerson(id);
      final curated = const AutoDatasetCurator(
        mode: CurationDatasetMode.faceOnly,
        targetFaceOnlyCount: 96,
      ).curate(candidates);
      if (!mounted) return;
      final glintCount = faces
          .where(
            (f) => f.glintEmbedding != null && f.glintEmbedding!.isNotEmpty,
          )
          .length;
      setState(() {
        _personId = id;
        _personName = person.name ?? 'Person $id';
        _faces = faces;
        _glintFaceCount = glintCount;
        _autoPickedFaces = List<CurationCandidate>.unmodifiable(curated.faces);
        _selection = DfmFacesetSelection(
          candidates: List<CurationCandidate>.unmodifiable(curated.faces),
        );
        _error = null;
        if (_nameController.text.trim().isEmpty) {
          _nameController.text = _defaultModelName(_personName);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pickPerson() async {
    final l10n = AppLocalizations.of(context);
    final picked = await pickPerson(
      context,
      allowNew: false,
      title: l10n.dfmPickPerson,
    );
    if (picked?.personId != null && mounted) {
      _nameController.clear();
      await _loadPerson(picked!.personId!);
    }
  }

  Future<void> _pickTargetVideo() async {
    final source = await chooseRefaceMediaSource(context);
    if (source == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final target = await ref.read(refaceTargetPickerProvider)(source);
      if (target == null || !mounted) return;
      if (target.video == null) {
        throw const FormatException(
          'Choose a video file for target-specific training.',
        );
      }
      await ref.read(aiMediaRepositoryProvider).requireOriginal(target.video!);
      if (!mounted) return;
      setState(() => _targetVideo = target.video);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _glintAnchor(List<FaceRow> faces) {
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

  Future<void> _reviewTrainingPhotos() async {
    final personId = _personId;
    if (personId == null || _busy) return;
    final updated = await Navigator.of(context).push<DfmFacesetSelection>(
      MaterialPageRoute(
        builder: (_) => DfmFacesetReviewScreen(
          personId: personId,
          personName: _personName ?? 'Person $personId',
          initialSelection: _selection,
          autoPicked: _autoPickedFaces,
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _selection = updated);
    }
  }

  Future<void> _buildFaceset(Capabilities caps) async {
    final personId = _personId;
    if (personId == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final temporary = <File>[];
    try {
      final anchorV1 = datasetIdentityAnchor(_faces, caps.embeddingModelId);
      final anchorV2 = _glintAnchor(_faces);

      final selectedCandidates = _selection.customized || !_selection.isEmpty
          ? _selection.candidates
          : const AutoDatasetCurator(
                  mode: CurationDatasetMode.faceOnly,
                  targetFaceOnlyCount: 96,
                )
                .curate(
                  await ref
                      .read(curationQueriesProvider)
                      .loadCandidatesForPerson(personId),
                )
                .faces;

      final files = <File>[];
      final mediaLib = ref.read(mediaLibraryProvider);
      final source = ref.read(cropSourceProvider);
      var openedSource = false;
      try {
        for (final c in selectedCandidates) {
          if (files.length >= kDfmMaxFacesetImages) break;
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

      for (final extra in _selection.extraFiles) {
        if (files.length >= kDfmMaxFacesetImages) break;
        if (await extra.exists() && await extra.length() > 0) {
          files.add(extra);
        }
      }

      if (files.isEmpty && !_selection.customized) {
        final store = ref.read(fileStoreProvider);
        for (final face in _faces.take(96)) {
          final path = face.cropPath;
          if (path == null) continue;
          final crop = store.resolve(path);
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

      if (!mounted) return;
      await prepareBackgroundForWork(context, ref);
      if (!mounted) return;

      final label = (_personName ?? 'person').trim().replaceAll(
        RegExp(r'\s+'),
        '_',
      );
      final maxFaces = math
          .max(96, files.length)
          .clamp(8, kDfmMaxFacesetImages);
      final jobId = await ref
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
      ref.read(jobTrackerProvider).start();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Faceset build queued.'),
          action: SnackBarAction(
            label: 'Activity',
            onPressed: () => context.push('${Routes.jobs}/$jobId'),
          ),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      for (final file in temporary) {
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException {
          // Best-effort scratch cleanup.
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _buildAndTrain(
    Capabilities caps,
    DfmFacesetRecord? selectedFaceset,
  ) async {
    final personId = _personId;
    if (personId == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await prepareBackgroundForWork(context, ref);
      if (!mounted) return;
      final res = await QuickRefaceTrainService(ref).buildAndTrainDfm(
        caps: caps,
        personId: personId,
        personName: _personName ?? 'Person $personId',
        modelName: _nameController.text.trim(),
        architecture: _architecture,
        resolution: _resolution,
        targetIterations: _iterations,
        targetVideo: _architecture == 'saehd' ? _targetVideo : null,
        existingFaceset: _selection.customized ? null : selectedFaceset,
        customCandidates: _selection.customized ? _selection.candidates : null,
        extraFiles: _selection.customized ? _selection.extraFiles : const [],
      );
      if (!mounted) return;
      if (res.reusedFaceset) {
        context.push('${Routes.jobs}/${res.jobId}');
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Faceset build & .dfm training queued automatically.',
            ),
            action: SnackBarAction(
              label: 'Activity',
              onPressed: () => context.push('${Routes.jobs}/${res.jobId}'),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startTraining(
    Capabilities caps,
    DfmFacesetRecord faceset,
  ) async {
    final personId = _personId;
    if (personId == null || _busy) return;
    final modelName = _nameController.text.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(modelName)) {
      setState(
        () => _error =
            'Model name must be 1–64 letters, digits, underscores, or hyphens.',
      );
      return;
    }
    if (_architecture == 'saehd' && _targetVideo == null) {
      setState(
        () => _error = 'Choose a target video for target-specific training.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final facesetFile = ref.read(fileStoreProvider).resolve(faceset.path);
      if (!await facesetFile.exists() || await facesetFile.length() <= 0) {
        throw const FormatException(
          'The selected faceset file is missing from phone storage.',
        );
      }
      if (!mounted) return;
      await prepareBackgroundForWork(context, ref);
      if (!mounted) return;

      final batchSize = _resolution == 128 ? 8 : (_resolution == 192 ? 4 : 2);
      final jobId = await ref
          .read(studioRepositoryProvider)
          .enqueueTrainDfm(
            serverId: caps.serverId,
            params: {
              'model_name': modelName,
              'architecture': _architecture,
              'resolution': _resolution,
              'target_iterations': _iterations,
              'batch_size': batchSize,
            },
            facesetZip: facesetFile,
            targetVideo: _architecture == 'saehd' ? _targetVideo : null,
            personId: personId,
            context: ArtifactContext(
              personId: personId,
              executionEngine: 'train_dfm',
            ),
          );
      ref.read(jobTrackerProvider).start();
      if (mounted) {
        context.push('${Routes.jobs}/$jobId');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final caps = studioCapabilities(ref.watch(serverStatusProvider).value);
    final personId = _personId;
    final facesets = personId == null
        ? const <DfmFacesetRecord>[]
        : (ref.watch(dfmFacesetsForPersonProvider(personId)).value ??
              const <DfmFacesetRecord>[]);
    final models = personId == null
        ? const <DfmModelRecord>[]
        : (ref.watch(dfmModelsProvider).value ?? const <DfmModelRecord>[])
              .where((m) => m.personId == personId)
              .toList();
    final activeJobs = personId == null
        ? const <JobRow>[]
        : (ref.watch(jobsProvider).value ?? const <JobRow>[])
              .where(
                (j) =>
                    j.personId == personId &&
                    (j.type == 'build_dfm_faceset' || j.type == 'train_dfm') &&
                    j.status != 'completed',
              )
              .toList();

    final selectedFaceset = facesets.isEmpty
        ? null
        : facesets.firstWhere(
            (f) => f.id == _selectedFacesetId,
            orElse: () => facesets.first,
          );

    return Scaffold(
      appBar: AppBar(title: Text(l10n.dfmTrainTitle)),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          ScreenIntro(title: l10n.dfmTrainTitle, body: l10n.dfmTrainHint),
          if (_error != null) ...[
            StatusNotice(
              message: _error!,
              icon: Icons.error_outline,
              isError: true,
            ),
            const SizedBox(height: 12),
          ],
          if (caps == null) ...[
            StatusNotice(
              message: l10n.studioNeedsPc,
              icon: Icons.computer_outlined,
            ),
            const SizedBox(height: 12),
          ] else if (!caps.engines.dfmTrain) ...[
            StatusNotice(
              message: l10n.dfmTrainUnavailable,
              icon: Icons.warning_amber_outlined,
            ),
            const SizedBox(height: 12),
          ],
          if (_busy) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
          ],

          // 1. Choose Person
          SurfaceSection(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '1. ${l10n.dfmPickPerson}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const Key('dfm-pick-person'),
                  onPressed: _busy ? null : _pickPerson,
                  icon: const Icon(Icons.person_outline),
                  label: Text(_personName ?? l10n.dfmPickPerson),
                ),
                if (personId != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    l10n.dfmSharpFacesCount(_faces.length),
                    key: const Key('dfm-face-count'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _glintFaceCount > 0
                        ? l10n.dfmGlintPurityReady(_glintFaceCount)
                        : l10n.dfmArcFacePurity,
                    key: const Key('dfm-glint-status'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${_selection.totalCount} training ${_selection.totalCount == 1 ? 'photo' : 'photos'}${_selection.customized ? ' · Edited' : ' · Auto-picked'}',
                          key: const Key('dfm-selected-count'),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    ],
                  ),
                  if (_selection.candidates.isNotEmpty ||
                      _selection.extraFiles.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 60,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: math.min(8, _selection.totalCount),
                        separatorBuilder: (_, _) => const SizedBox(width: 6),
                        itemBuilder: (context, index) {
                          if (index < _selection.candidates.length) {
                            return ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: SizedBox(
                                width: 60,
                                height: 60,
                                child: DfmAssetThumbnail(
                                  assetId:
                                      _selection.candidates[index].assetId,
                                  size: 128,
                                ),
                              ),
                            );
                          }
                          final fileIdx = index - _selection.candidates.length;
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: 60,
                              height: 60,
                              child: PreviewImage.file(
                                _selection.extraFiles[fileIdx],
                                fit: BoxFit.cover,
                                cacheWidth: 128,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const Key('dfm-review-photos'),
                    onPressed: _busy ? null : _reviewTrainingPhotos,
                    icon: const Icon(Icons.photo_library_outlined),
                    label: Text(
                      _selection.customized
                          ? 'Edit training photos (${_selection.totalCount})'
                          : 'Review & edit training photos',
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 2. Training Mode
          SurfaceSection(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ExpansionTile(
                  key: const PageStorageKey('dfm-pro-settings'),
                  title: Text(l10n.refaceProSettings),
                  subtitle: Text(
                    _architecture == 'amp'
                        ? l10n.dfmAnyVideo
                        : l10n.dfmOneVideo,
                  ),
                  children: [
                    Text(
                      '2. ${l10n.dfmArchitectureLabel}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<String>(
                      key: const Key('dfm-arch-selector'),
                      segments: [
                        ButtonSegment<String>(
                          value: 'amp',
                          label: Text(l10n.dfmArchAmp),
                        ),
                        ButtonSegment<String>(
                          value: 'saehd',
                          label: Text(l10n.dfmArchSaehd),
                        ),
                      ],
                      selected: {_architecture},
                      onSelectionChanged: _busy
                          ? null
                          : (s) {
                              setState(() {
                                _architecture = s.first;
                                if (_personName != null) {
                                  _nameController.text = _defaultModelName(
                                    _personName,
                                  );
                                }
                              });
                            },
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _architecture == 'amp'
                          ? l10n.dfmArchAmpDesc
                          : l10n.dfmArchSaehdDesc,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (_architecture == 'saehd') ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        key: const Key('dfm-pick-target-video'),
                        onPressed: _busy ? null : _pickTargetVideo,
                        icon: const Icon(Icons.video_file_outlined),
                        label: Text(
                          _targetVideo == null
                              ? l10n.dfmPickTargetVideo
                              : _targetVideo!.uri.pathSegments.last,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      l10n.dfmResolutionLabel,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<int>(
                      key: const Key('dfm-resolution-selector'),
                      segments: const [
                        ButtonSegment<int>(value: 128, label: Text('128px')),
                        ButtonSegment<int>(value: 192, label: Text('192px')),
                        ButtonSegment<int>(value: 224, label: Text('224px')),
                      ],
                      selected: {_resolution},
                      onSelectionChanged: _busy
                          ? null
                          : (s) {
                              setState(() {
                                _resolution = s.first;
                                if (_personName != null) {
                                  _nameController.text = _defaultModelName(
                                    _personName,
                                  );
                                }
                              });
                            },
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.dfmIterationsLabel,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<int>(
                      key: const Key('dfm-iterations-selector'),
                      segments: const [
                        ButtonSegment<int>(value: 25000, label: Text('25k')),
                        ButtonSegment<int>(value: 50000, label: Text('50k')),
                        ButtonSegment<int>(value: 100000, label: Text('100k')),
                      ],
                      selected: {_iterations},
                      onSelectionChanged: _busy
                          ? null
                          : (s) => setState(() => _iterations = s.first),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('dfm-model-name'),
                  controller: _nameController,
                  enabled: !_busy,
                  maxLength: 64,
                  decoration: InputDecoration(
                    labelText: l10n.dfmModelNameLabel,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 3. Build & Train
          SurfaceSection(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '3. Build & Train',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const Key('dfm-build-and-train'),
                  onPressed:
                      _busy ||
                          caps == null ||
                          !caps.engines.dfmTrain ||
                          personId == null ||
                          (_selection.customized
                              ? _selection.isEmpty
                              : (_faces.isEmpty && selectedFaceset == null)) ||
                          (_architecture == 'saehd' && _targetVideo == null)
                      ? null
                      : () => _buildAndTrain(caps, selectedFaceset),
                  icon: const Icon(Icons.bolt_rounded),
                  label: Text(
                    selectedFaceset != null && !_selection.customized
                        ? l10n.dfmStartTraining
                        : 'Build faceset & train .dfm (1 tap)',
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const Key('dfm-build-faceset'),
                  onPressed:
                      _busy ||
                          caps == null ||
                          personId == null ||
                          (_selection.customized
                              ? _selection.isEmpty
                              : _faces.isEmpty)
                      ? null
                      : () => _buildFaceset(caps),
                  icon: const Icon(Icons.collections_bookmark_outlined),
                  label: Text(l10n.dfmBuildFaceset),
                ),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  key: const Key('dfm-start-training'),
                  onPressed:
                      _busy ||
                          caps == null ||
                          !caps.engines.dfmTrain ||
                          personId == null ||
                          selectedFaceset == null ||
                          (_architecture == 'saehd' && _targetVideo == null)
                      ? null
                      : () => _startTraining(caps, selectedFaceset),
                  icon: const Icon(Icons.model_training),
                  label: Text(l10n.dfmStartTraining),
                ),
              ],
            ),
          ),

          if (activeJobs.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              l10n.dfmActiveVideoTraining,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            for (final job in activeJobs)
              ListTile(
                leading: const Icon(Icons.pending_actions_outlined),
                title: Text(jobTypeLabel(l10n, job.type)),
                subtitle: Text(
                  '${jobStatusLabel(l10n, job.status)} · ${(job.progress * 100).round()}%',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('${Routes.jobs}/${job.id}'),
              ),
          ],

          if (personId != null) ...[
            const SizedBox(height: 20),
            Text(
              l10n.dfmSavedFacesets,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (facesets.isEmpty)
              Text(l10n.dfmNoFacesets)
            else
              for (final fs in facesets)
                ListTile(
                  key: Key('dfm-faceset-${fs.id}'),
                  leading: Icon(
                    selectedFaceset?.id == fs.id
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  title: Text('${fs.faceCount} aligned faces'),
                  subtitle: Text(fs.id),
                  onTap: () => setState(() => _selectedFacesetId = fs.id),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () =>
                        ref.read(dfmRepositoryProvider).deleteFaceset(fs.id),
                  ),
                ),
            const SizedBox(height: 20),
            Text(
              l10n.dfmSavedModels,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (models.isEmpty)
              Text(l10n.dfmNoModels)
            else
              for (final model in models)
                Card(
                  key: Key('dfm-model-${model.id}'),
                  child: ListTile(
                    leading: const Icon(Icons.smart_display_outlined),
                    title: Text(model.name),
                    subtitle: Text(
                      '${model.architecture.toUpperCase()} · ${model.resolution}px · ${(model.iterations / 1000).round()}k iters',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          key: Key('dfm-use-${model.id}'),
                          onPressed: () => context.push(
                            '${Routes.studioReface}?person=$personId&dfm=${Uri.encodeQueryComponent(model.id)}',
                          ),
                          child: Text(l10n.dfmUseInReface),
                        ),
                        IconButton(
                          key: Key('dfm-delete-${model.id}'),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => ref
                              .read(dfmRepositoryProvider)
                              .deleteModel(model.id),
                        ),
                      ],
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}
