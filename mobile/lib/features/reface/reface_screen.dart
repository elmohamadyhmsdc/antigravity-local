import '../shared/image_preview.dart';
import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/router.dart';
import '../../data/api/dtos/analyze.dart';
import '../../data/api/dtos/system.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/dfm_repository.dart';
import '../../data/repositories/studio_repository.dart';
import '../../data/repositories/artifact_context.dart';
import '../../data/repositories/media_queries.dart';
import '../shared/media_target.dart';
import '../../l10n/app_localizations.dart';
import '../shared/screen_layout.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../shared/crop_image.dart';
import '../shared/person_picker.dart';
import '../shared/empty_state.dart';
import '../settings/background_screen.dart';
import 'reface_media.dart';
import 'reface_video_trimmer.dart';
import 'reface_faces.dart';
import 'reface_face_choices.dart';
import 'reface_options.dart';
import 'reface_preflight_card.dart';
import '../../domain/reface/reface_preflight.dart';
import '../../domain/reface/reface_time.dart';
import '../../domain/geometry/outline.dart';

class RefaceScreen extends ConsumerStatefulWidget {
  const RefaceScreen({
    super.key,
    this.personId,
    this.faceId,
    this.identitySetId,
    this.targetMediaId,
    this.targetDetectionId,
    this.initialDfmId,
    this.initialLoraId,
  });
  final int? personId;
  final int? faceId;
  final int? identitySetId;
  final int? targetMediaId;
  final int? targetDetectionId;
  final String? initialDfmId;
  final String? initialLoraId;
  @override
  ConsumerState<RefaceScreen> createState() => _RefaceScreenState();
}

class _RefaceScreenState extends ConsumerState<RefaceScreen> {
  int _step = 0;
  Uint8List? _photo;
  File? _video;
  AnalyzeImageResponse? _analysis;
  MediaDetection? _contextTarget;
  int? _contextMediaId;
  String? _contextAssetId;
  final _targets = <int>{};
  bool _replaceAllFaces = false;
  final _sources = <int>{};
  List<FaceRow> _faces = [];
  int? _person;
  String? _personName;
  int? _identitySet;
  late var _identityMode = widget.initialDfmId != null
      ? 'dfm'
      : (widget.initialLoraId != null ? 'photo_lora' : 'photos');
  late var _manualIdentity =
      widget.initialDfmId != null || widget.initialLoraId != null;
  var _showIdentityChoices = false;
  var _qualityProfile = 'detail';
  String? _dfm;
  var _restorer = 'auto';
  var _preset = 'natural';
  bool _parser = true, _occluder = true, _busy = false;
  bool _useIdentityBundle = true;
  bool _use3dGeometry = false;
  double _identityBoost = .5;
  bool _identityBoostTouched = false;
  late String? _selectedLoraId = widget.initialLoraId;
  double _loraStrength = 0.62;
  double _loraWeight = 0.85;
  bool _loraHybridSwap = true;
  String _colorTransfer = 'mkl';
  late String? _selectedPhoneDfmId = widget.initialDfmId;
  String? _error;
  VideoTrimSelection? _videoTrim;
  int _targetRevision = 0;
  Timer? _targetScanTimer;
  int _targetScanGeneration = 0;
  bool _detectingTarget = false;
  double _targetScanProgress = 0;
  String? _targetScanError;
  Duration _previewPosition = Duration.zero;
  List<RefaceFaceGroup> _videoFaces = [];
  String? _targetModelId;
  bool _useImportedSource = false;
  bool _directSource = false;
  final List<RefaceFaceGroup> _importedSources = [];
  int? _importedSource;
  String? _importedModelId;
  int _importedMediaCount = 0;

  /// "Before we start": the target's face sizes and poses against the source's, from what the phone already
  /// measured (no PC). Null when there is nothing to compare (a trained identity, or sources read from media).
  RefacePreflight? _preflight() {
    if (_identityMode == 'dfm' ||
        _identityMode == 'photo_lora' ||
        _useImportedSource) {
      return null;
    }
    final targets = <PreflightTarget>[];
    if (_video == null) {
      final faces = _analysis?.faces ?? const <DetectedFace>[];
      final picked = _replaceAllFaces
          ? [for (var i = 0; i < faces.length; i++) i]
          : _targets.toList();
      for (final i in picked) {
        if (i < 0 || i >= faces.length) continue;
        final q = faces[i].quality;
        targets.add(
          PreflightTarget(
            facePx: q.facePx,
            yaw: q.pose?.yaw,
            pitch: q.pose?.pitch,
          ),
        );
      }
    } else {
      final picked = _replaceAllFaces
          ? [for (var i = 0; i < _videoFaces.length; i++) i]
          : _targets.toList();
      for (final i in picked) {
        if (i < 0 || i >= _videoFaces.length) continue;
        // one entry per distinct appearance the scan sampled of this person
        for (final face in _videoFaces[i].samples) {
          final q = face.quality;
          targets.add(
            PreflightTarget(
              facePx: q.facePx,
              yaw: q.pose?.yaw,
              pitch: q.pose?.pitch,
            ),
          );
        }
      }
    }
    final sources = <PreflightSource>[
      for (final f in _faces)
        if (_sources.contains(f.id))
          PreflightSource(yaw: f.yaw, pitch: f.pitch, facePx: f.facePx),
    ];
    return RefacePreflight(targets: targets, sources: sources);
  }

  Map<String, dynamic> _targetSelection() => {
    if (!_replaceAllFaces && _video == null)
      'target_faces': [
        for (final i in _targets) _analysis!.faces[i].bbox.toJson(),
      ],
    if (!_replaceAllFaces && _video != null)
      ...encodeVideoTargetSelection(_videoFaces, _targets),
    if (_videoTrim case final trim?) ...{
      'start_time': trim.startSeconds,
      'end_time': trim.endSeconds,
    },
  };

  /// How long each quality choice would take for this photo or clip ("about 40 s"), from what the PC reports
  /// it typically needs per face. Empty when the PC does not say or the request is not sized yet.
  Map<String, String> _takes(Capabilities? caps) {
    if (caps == null ||
        _identityMode == 'dfm' ||
        _identityMode == 'photo_lora') {
      return const {};
    }
    final video = _video != null;
    final trim = _videoTrim;
    final frames = video
        ? (trim == null ? 0 : RefaceTime.framesOf(trim.end - trim.start))
        : 1;
    final picked = _replaceAllFaces
        ? (video ? _videoFaces.length : _analysis?.faces.length ?? 0)
        : _targets.length;
    return {
      for (final entry
          in (video ? caps.refaceVideoMs : caps.refacePhotoMs).entries)
        if (RefaceTime.processing(
              msPerFace: entry.value,
              frames: frames,
              faces: picked,
            )
            case final cost?)
          entry.key: RefaceTime.words(cost),
    };
  }

  @override
  void dispose() {
    _targetScanGeneration++;
    _targetScanTimer?.cancel();
    super.dispose();
  }

  void _trimChanged(VideoTrimSelection trim) {
    if (!mounted ||
        (_videoTrim?.start == trim.start && _videoTrim?.end == trim.end)) {
      return;
    }
    final generation = ++_targetScanGeneration;
    _targetScanTimer?.cancel();
    setState(() {
      _videoTrim = trim;
      _videoFaces = [];
      _targets.clear();
      _detectingTarget = !_replaceAllFaces;
      _targetScanProgress = 0;
      _targetScanError = null;
    });
    if (_replaceAllFaces) return;
    _targetScanTimer = Timer(
      const Duration(milliseconds: 500),
      () => _detectVideoFaces(generation, trim),
    );
  }

  void _setReplaceAllFaces(bool value) {
    _targetScanTimer?.cancel();
    final generation = ++_targetScanGeneration;
    final trim = _videoTrim;
    final rescan =
        !value && _video != null && trim != null && _videoFaces.isEmpty;
    setState(() {
      _replaceAllFaces = value;
      _detectingTarget = rescan;
      _targetScanProgress = 0;
      _targetScanError = null;
      _error = null;
    });
    if (rescan) {
      _detectVideoFaces(generation, trim);
    } else if (!value && _photo != null && _analysis == null) {
      _pickPhoto(_photo!);
    }
  }

  Future<void> _detectVideoFaces(
    int generation,
    VideoTrimSelection trim, {
    bool append = false,
    int count = 12,
  }) async {
    if (!mounted || generation != _targetScanGeneration) return;
    final l10n = AppLocalizations.of(context);
    bool current() => mounted && generation == _targetScanGeneration;
    try {
      final api = ref.read(mobileApiProvider);
      if (api == null || _video == null) {
        throw FormatException(l10n.studioNeedsPc);
      }
      final frames = await ref.read(refaceVideoFramesProvider)(
        _video!,
        start: trim.start,
        end: trim.end,
        count: count,
      );
      if (!current()) return;
      if (frames.isEmpty) {
        throw FormatException(l10n.videoUnavailableBody);
      }
      final groups = append
          ? _videoFaces.map(RefaceFaceGroup.copy).toList()
          : <RefaceFaceGroup>[];
      final selection = append ? Set<int>.of(_targets) : <int>{};
      String? model = append ? _targetModelId : null;
      for (var i = 0; i < frames.length; i++) {
        if (!current()) return;
        final result = await api.analyzeImage(
          frames[i],
          options: const AnalyzeOptions(minQuality: 0, detectBodies: false),
        );
        if (!current()) return;
        if (model != null && model != result.modelId) {
          throw const FormatException(
            'The face model changed. Detect the target again.',
          );
        }
        model = result.modelId;
        mergeRefaceFaces(groups, result.faces, selected: selection);
        setState(() => _targetScanProgress = (i + 1) / frames.length);
      }
      if (current()) {
        setState(() {
          _videoFaces = groups;
          _targetModelId = model;
          _targets
            ..clear()
            ..addAll(selection);
          if (groups.length == 1) _targets.add(0);
          _error = null;
        });
      }
    } catch (error) {
      if (current()) {
        setState(() {
          _targetScanError = error is PlatformException
              ? (error.message ?? l10n.videoUnavailableBody)
              : error is TimeoutException
              ? l10n.refaceVideoReadTimeout
              : '$error';
          _error = _targetScanError;
        });
      }
    } finally {
      if (current()) setState(() => _detectingTarget = false);
    }
  }

  void _detectShownFrame() {
    final trim = _videoTrim;
    if (trim == null) return;
    _targetScanTimer?.cancel();
    final generation = ++_targetScanGeneration;
    final position = Duration(
      microseconds: _previewPosition.inMicroseconds.clamp(
        trim.start.inMicroseconds,
        trim.end.inMicroseconds - 1000,
      ),
    );
    setState(() {
      _detectingTarget = true;
      _targetScanProgress = 0;
      _targetScanError = null;
      _error = null;
    });
    _detectVideoFaces(
      generation,
      VideoTrimSelection(
        start: position,
        end: position + const Duration(milliseconds: 1),
        duration: trim.duration,
      ),
      append: true,
      count: 1,
    );
  }

  Future<void> _addSourceMedia() async {
    final l10n = AppLocalizations.of(context);
    final location = await chooseRefaceMediaSource(context);
    if (location == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final api = ref.read(mobileApiProvider);
      if (api == null) {
        throw FormatException(l10n.studioNeedsPc);
      }
      final media = await ref.read(refaceSourcePickerProvider)(location);
      if (media.isEmpty || !mounted) return;
      // Work on a copy: cancellation/failure cannot leave a half-imported identity.
      final groups = [
        for (final group in _importedSources) RefaceFaceGroup.copy(group),
      ];
      var model = _importedModelId;
      for (final file in media) {
        if (file.path.isNotEmpty) {
          await ref
              .read(aiMediaRepositoryProvider)
              .requireOriginal(File(file.path));
        } else {
          await ref
              .read(aiMediaRepositoryProvider)
              .requireOriginalBytes(await file.readAsBytes());
        }
        final frames = await isVideoTarget(file)
            ? await ref.read(refaceVideoFramesProvider)(
                File(file.path),
                count: 12,
              )
            : [await file.readAsBytes()];
        if (!mounted) return;
        if (frames.isEmpty) {
          throw FormatException(l10n.videoUnavailableBody);
        }
        for (final frame in frames) {
          final result = await api.analyzeImage(
            frame,
            options: const AnalyzeOptions(minQuality: 0, detectBodies: false),
          );
          if (!mounted) return;
          if (model != null && model != result.modelId) {
            throw const FormatException(
              'The face model changed. Clear the source photos and choose them again.',
            );
          }
          model = result.modelId;
          final faces = result.faces
              .where((face) => face.quality.score > 0 && face.detScore >= .5)
              .toList();
          mergeRefaceFaces(groups, faces);
        }
      }
      if (!mounted) return;
      setState(() {
        _importedSources
          ..clear()
          ..addAll(groups);
        _importedModelId = model;
        _importedMediaCount += media.length;
        _importedSource = groups.length == 1 ? 0 : null;
        _useImportedSource = true;
        _person = null;
        _personName = null;
        _identitySet = null;
        _sources.clear();
        _faces = [];
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.targetMediaId != null) {
      Future<void>.microtask(_loadContextTarget);
    }
    if (widget.faceId != null) {
      Future<void>.microtask(() => _loadFace(widget.faceId!));
    } else if (widget.personId != null) {
      Future<void>.microtask(() async {
        await _loadPerson(widget.personId!);
        if (mounted && widget.identitySetId != null) {
          final identities = await ref.read(identitySetsProvider.future);
          if (mounted &&
              identities.any(
                (item) =>
                    item.id == widget.identitySetId &&
                    item.personId == widget.personId,
              )) {
            await _useIdentity(widget.identitySetId!);
          }
        }
      });
    }
  }

  Future<void> _loadContextTarget() async {
    if (mounted) setState(() => _busy = true);
    try {
      final source = await ref
          .read(mediaActionSourceProvider)
          .resolve(
            widget.targetMediaId!,
            targetDetectionId: widget.targetDetectionId,
          );
      if (!mounted) return;
      _contextTarget = source.target;
      if (source.target?.figure == 'character') {
        throw const FormatException('Reface is available for people only.');
      }
      _contextMediaId = source.media.id;
      _contextAssetId = source.media.assetId;
      if (source.isVideo) {
        setState(() {
          _video = source.originalFile;
          _videoTrim = null;
          _targetRevision++;
          _photo = null;
          _analysis = null;
          _targets.clear();
        });
      } else {
        await _pickPhoto(source.photoBytes!, target: source.target);
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  double _effectiveIdentityBoost(Capabilities? caps) =>
      (!_identityBoostTouched &&
          _video != null &&
          (caps?.engines.refaceVideoV2 ?? false))
      ? 0.0
      : _identityBoost;

  void _chooseIdentityMode(String value) {
    setState(() {
      _identityMode = value;
      _manualIdentity = true;
      if (value == 'dfm') {
        _qualityProfile = 'balanced';
      }
      _restorer = 'auto';
      _preset = 'natural';
      _parser = _qualityProfile != 'fast';
    });
  }

  void _applyAutoBestQuality() {
    setState(() {
      _manualIdentity = false;
      _qualityProfile = 'detail';
      _restorer = 'auto';
      _preset = 'natural';
      _parser = true;
      _occluder = true;
      _loraHybridSwap = true;
      _colorTransfer = 'mkl';
    });
  }

  bool get _isAutoBestQuality =>
      !_manualIdentity &&
      _qualityProfile == 'detail' &&
      _restorer == 'auto' &&
      _preset == 'natural' &&
      _parser &&
      _occluder &&
      _loraHybridSwap &&
      _colorTransfer == 'mkl';

  String _autoQualityReason() {
    if (_identityMode == 'photo_lora') {
      return 'Using trained Photo LoRA + Hybrid Swap + Occlusion protection';
    }
    if (_identityMode == 'dfm') {
      return 'Using trained Video Model (.dfm) + Occlusion protection';
    }
    return _video == null
        ? 'Using Most detail + Multi-angle face match + Occlusion protection'
        : 'Using Most detail + Smooth video color match + Occlusion protection';
  }

  void _chooseQualityProfile(String value) {
    setState(() {
      _qualityProfile = value;
      _restorer = 'auto';
      _parser = value != 'fast';
    });
  }

  Future<void> _loadPerson(int id) async {
    try {
      final modelId =
          _caps(ref.read(serverStatusProvider).value)?.embeddingModelId ??
          'buffalo_l@1';
      final faces = await ref
          .read(studioRepositoryProvider)
          .refaceSources(id, modelId: modelId);
      final db = ref.read(databaseProvider);
      final person = await (db.select(
        db.persons,
      )..where((p) => p.id.equals(id))).getSingleOrNull();
      if (person == null || person.kind != 'person') {
        throw const FormatException('Reface is available for people only.');
      }
      final name = person.name;
      if (!mounted) return;
      setState(() {
        _person = id;

        _directSource = false;
        _useImportedSource = false;
        _useIdentityBundle = true;
        _identitySet = null;
        _personName = name;
        _error = null;
        _faces = faces;
        _sources.clear();
        _sources.addAll(
          StudioRepository.diverseSources(faces, 20).map((f) => f.id),
        );
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _loadFace(int id) async {
    try {
      final db = ref.read(databaseProvider);
      final face = await (db.select(
        db.faces,
      )..where((f) => f.id.equals(id))).getSingle();
      if (face.kind != 'person') {
        throw const FormatException('Reface is available for people only.');
      }
      if (!mounted) return;
      setState(() {
        _directSource = true;

        _person = face.personId;
        _personName = 'Face ${face.id}';
        _faces = [face];
        _sources
          ..clear()
          ..add(face.id);
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _saveIdentity() async {
    final l = AppLocalizations.of(context);
    var draft = '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.identitySave),
        content: TextField(
          key: const Key('identity-name'),
          onChanged: (value) => draft = value,
          autofocus: true,
          maxLength: 80,
          decoration: InputDecoration(labelText: l.identityName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, draft),
            child: Text(l.save),
          ),
        ],
      ),
    );
    if (name == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final id = await ref
          .read(identityRepositoryProvider)
          .save(name: name, personId: _person!, faceIds: _sources);
      if (mounted) {
        setState(() {
          _identitySet = id;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useIdentity(int id) async {
    setState(() => _busy = true);
    try {
      final faces = await ref.read(identityRepositoryProvider).faces(id);
      if (!mounted) return;
      setState(() {
        // Include saved faces even if they are outside the person's top 100.
        final byId = {
          for (final f in _faces) f.id: f,
          for (final f in faces) f.id: f,
        };
        _faces = byId.values.toList();
        _sources
          ..clear()
          ..addAll(faces.map((f) => f.id));
        _identitySet = id;
        _useIdentityBundle = false;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteIdentity() async {
    final l = AppLocalizations.of(context);
    final id = _identitySet;
    if (id == null ||
        !await confirm(
          context,
          title: l.identityDelete,
          body: l.identityDeleteBody,
          confirmLabel: l.identityDelete,
          cancelLabel: l.cancel,
          destructive: true,
        )) {
      return;
    }
    try {
      await ref.read(identityRepositoryProvider).delete(id);
      if (mounted) setState(() => _identitySet = null);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pickPhoto(Uint8List bytes, {MediaDetection? target}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(aiMediaRepositoryProvider).requireOriginalBytes(bytes);
      if (!mounted) return;
      final api = ref.read(mobileApiProvider);
      if (mounted) {
        setState(() {
          _photo = bytes;
          _video = null;
          _videoTrim = null;
          _analysis = null;
          _targets.clear();
        });
      }
      if (api == null || _replaceAllFaces) return;
      final result = await api.analyzeImage(
        bytes,
        options: const AnalyzeOptions(minQuality: 0, detectBodies: false),
      );
      if (!mounted) return;
      setState(() {
        _analysis = result;
        _targetModelId = result.modelId;
        if (target != null) {
          final matched = matchTargetFace(result, target);
          if (matched != null) {
            _targets.add(matched);
          } else {
            _error = 'Select the target person in this photo.';
          }
        } else if (result.faces.length == 1) {
          _targets.add(0);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickTarget() async {
    final source = await chooseRefaceMediaSource(context);
    if (source == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final target = await ref.read(refaceTargetPickerProvider)(source);
      if (target == null || !mounted) return;
      _contextTarget = null;
      _contextMediaId = null;
      _contextAssetId = null;
      _targetScanGeneration++;
      _targetScanTimer?.cancel();
      _detectingTarget = false;
      _targetScanError = null;
      _videoFaces = [];
      if (target.photo != null) {
        await _pickPhoto(target.photo!);
      } else if (target.video != null) {
        await ref
            .read(aiMediaRepositoryProvider)
            .requireOriginal(target.video!);
        if (!mounted) return;
        setState(() {
          _video = target.video;
          _videoTrim = null;
          _targetRevision++;
          _photo = null;
          _analysis = null;
          _targets.clear();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Capabilities? _caps(ServerStatus? status) => switch (status) {
    ServerReady(:final capabilities) => capabilities,
    ServerBusy(:final capabilities) => capabilities,
    _ => null,
  };

  Future<String?> _savedIdentityBundle(Capabilities caps) async {
    final personId = _person;
    if (!_useIdentityBundle ||
        personId == null ||
        _identityMode == 'dfm' ||
        _directSource ||
        _useImportedSource ||
        !caps.engines.identityBundle) {
      return null;
    }
    return ref
        .read(studioRepositoryProvider)
        .savedRefaceProfile(personId, caps.embeddingModelId);
  }

  Future<void> _buildIdentity(
    Capabilities caps, {
    required bool fromGallery,
  }) async {
    final personId = _person;
    if (personId == null || _busy || !caps.engines.identityBundle) return;
    final l = AppLocalizations.of(context);
    final location = fromGallery
        ? null
        : await chooseRefaceMediaSource(context);
    if ((!fromGallery && location == null) || !mounted || _person != personId) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    Directory? staging;
    try {
      final repo = ref.read(studioRepositoryProvider);
      final inputs = <File>[];
      final faceIds = <int>[];
      if (fromGallery) {
        final faces = await repo.refaceSources(
          personId,
          faceIds: _sources,
          modelId: caps.embeddingModelId,
        );
        for (final face in faces) {
          if (inputs.length == 64) break;
          final path = face.cropPath;
          if (path == null) continue;
          try {
            final file = repo.files.resolve(path);
            if (await file.length() == 0) continue;
            inputs.add(file);
            faceIds.add(face.id);
          } on FileSystemException {
            // Crops can be evicted or removed after the face was selected.
          } on FormatException {
            // Older libraries can contain paths that no longer resolve.
          }
        }
      } else {
        final picked = await ref.read(refaceSourcePickerProvider)(location!);
        if (picked.isEmpty || !mounted) return;
        for (final source in picked) {
          if (await isVideoTarget(source)) {
            staging ??= await (await getTemporaryDirectory()).createTemp(
              'identity-',
            );
            final frames = await ref.read(refaceVideoFramesProvider)(
              File(source.path),
            );
            for (final frame in frames) {
              if (inputs.length == 64) break;
              final file = File('${staging.path}/${inputs.length}.jpg');
              inputs.add(await file.writeAsBytes(frame));
            }
          } else {
            inputs.add(File(source.path));
          }
          if (inputs.length == 64) break;
        }
      }
      if (!mounted) return;
      if (inputs.isEmpty) {
        throw FormatException(
          fromGallery
              ? l.refaceProfileNoCrops
              : 'Choose clear source photos or a readable video.',
        );
      }
      await prepareBackgroundForWork(context, ref);
      if (!mounted) return;
      await repo.enqueueInputs(
        serverId: caps.serverId,
        type: 'build_identity',
        params: const {},
        inputs: {'images': inputs},
        personId: personId,
        context: fromGallery
            ? ArtifactContext(
                personId: personId,
                identityModelId: caps.embeddingModelId,
                sourceFaceIds: faceIds,
              )
            : null,
      );
      if (!mounted) return;
      ref.read(jobTrackerProvider).start();
      setState(() => _useIdentityBundle = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Identity build queued. Follow its progress in Studio.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException {
        // The durable queue owns its staged copies.
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _validate(AppLocalizations l10n, {bool hasBundle = false}) {
    String? error;
    if (_step == 0) {
      if (_video == null &&
          (_photo == null || (!_replaceAllFaces && _analysis == null))) {
        error = l10n.chooseTargetRequired;
      } else if (_video == null && !_replaceAllFaces && _targets.isEmpty) {
        error = l10n.selectFaceRequired;
      } else if (_video != null) {
        if (!_replaceAllFaces && _detectingTarget) {
          error = l10n.refaceFindingFaces;
        } else if (!_replaceAllFaces &&
            (_videoFaces.isEmpty || _targets.isEmpty)) {
          error = l10n.selectFaceRequired;
        }
        final trim = _videoTrim;
        if (trim == null) {
          error = l10n.refaceTrimLoading;
        } else if (trim.startSeconds < 0 ||
            trim.endSeconds <= trim.startSeconds ||
            trim.endSeconds > 86400) {
          error = l10n.invalidTrimRange;
        }
      }
    }
    if (_step == 1 && _identityMode == 'photo_lora') {
      if (_person == null || _selectedLoraId == null) {
        error = l10n.selectIdentityRequired;
      }
    } else if (_step == 1 && _identityMode == 'dfm') {
      if (_selectedPhoneDfmId == null && _dfm == null) {
        error = l10n.selectIdentityRequired;
      }
    } else if (_step == 1 &&
        _identityMode != 'dfm' &&
        (_useImportedSource
            ? _importedSource == null
            : ((!_directSource && _person == null) ||
                  (_sources.isEmpty && !hasBundle)))) {
      error = l10n.selectIdentityRequired;
    }
    setState(() => _error = error);
    return error == null;
  }

  Future<void> _submit(Capabilities caps, {bool preview = false}) async {
    if (_busy) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    File? temporary;
    File? bundleFile;
    try {
      await prepareBackgroundForWork(context, ref);
      if (!mounted) return;
      if (ref.read(studioApiProvider) == null) {
        throw FormatException(l10n.studioNeedsPc);
      }
      if ((!_replaceAllFaces && _targetModelId != caps.embeddingModelId) ||
          (_useImportedSource &&
              _identityMode != 'dfm' &&
              _importedModelId != caps.embeddingModelId)) {
        throw const FormatException(
          'The face model changed. Detect the target and source again.',
        );
      }
      if (!_replaceAllFaces &&
          _video != null &&
          (_videoFaces.isEmpty || _targets.isEmpty)) {
        throw FormatException(l10n.selectFaceRequired);
      }
      var file = _video;
      if (file == null) {
        final tmp = await getTemporaryDirectory();
        temporary = File(
          '${tmp.path}/reface-${DateTime.now().microsecondsSinceEpoch}.jpg',
        );
        await temporary.writeAsBytes(_photo!, flush: true);
        file = temporary;
      }
      if (await file.length() > caps.limits.maxUploadMb * 1024 * 1024) {
        throw FormatException(l10n.fileTooLarge);
      }
      if (!mounted) return;
      final identityBundle =
          (_identityMode == 'photos' ||
              (_identityMode == 'photo_lora' && _loraHybridSwap))
          ? await _savedIdentityBundle(caps)
          : null;
      final source = <Map<String, dynamic>>[];
      if ((_identityMode == 'photos' ||
              (_identityMode == 'photo_lora' &&
                  _loraHybridSwap &&
                  _sources.isNotEmpty)) &&
          identityBundle == null) {
        if (_useImportedSource) {
          source.addAll(_importedSources[_importedSource!].encode());
        } else {
          final db = ref.read(databaseProvider);
          final faces = _directSource
              ? await (db.select(
                  db.faces,
                )..where((f) => f.id.isIn(_sources))).get()
              : await ref
                    .read(studioRepositoryProvider)
                    .refaceSources(
                      _person!,
                      faceIds: _sources,
                      modelId: caps.embeddingModelId,
                    );
          if (faces.length != _sources.length) {
            throw FormatException(l10n.refaceProfileSourcesChanged);
          }
          source.addAll(
            StudioRepository.encodeFaces(
              faces.take(100),
              caps.embeddingModelId,
            ),
          );
        }
      }
      if (identityBundle != null) {
        final tmp = await getTemporaryDirectory();
        bundleFile = File(
          '${tmp.path}/reface-identity-${DateTime.now().microsecondsSinceEpoch}.json',
        );
        await bundleFile.writeAsString(identityBundle);
      }
      final matchedTarget = _analysis == null
          ? null
          : matchTargetFace(_analysis!, _contextTarget);
      final selectedContext =
          !_replaceAllFaces &&
              _targets.length == 1 &&
              matchedTarget != null &&
              _targets.contains(matchedTarget)
          ? _contextTarget
          : null;

      final String id;
      if (_identityMode == 'photo_lora') {
        final loras = ref.read(lorasProvider).value ?? const <LoraRow>[];
        final selectedLora = loras
            .where((l) => l.id == _selectedLoraId)
            .firstOrNull;
        if (selectedLora == null) {
          throw FormatException(l10n.selectIdentityRequired);
        }
        final loraFile = ref.read(fileStoreProvider).resolve(selectedLora.path);
        if (!await loraFile.exists()) {
          throw FormatException(l10n.refaceModelFileUnavailable);
        }
        final loraParams = <String, dynamic>{
          'trigger_word': selectedLora.triggerWord,
          'strength': double.parse(_loraStrength.toStringAsFixed(2)),
          'lora_scale': double.parse(_loraWeight.toStringAsFixed(2)),
          'init_mode': _loraHybridSwap ? 'hybrid_swap' : 'target',
          'use_occluder': _occluder,
          if (!_replaceAllFaces)
            'target_faces': [
              for (final i in _targets) _analysis!.faces[i].bbox.toJson(),
            ],
          if (_loraHybridSwap && source.isNotEmpty) 'source_faces': source,
        };
        id = await ref
            .read(studioRepositoryProvider)
            .enqueueRefacePhotoLora(
              serverId: caps.serverId,
              params: loraParams,
              target: file,
              loraFile: loraFile,
              identityBundle: bundleFile,
              personId: _person,
              context: ArtifactContext(
                mediaId: _contextMediaId,
                assetId: _contextAssetId,
                detectionId: selectedContext?.id,
                targetPersonId: selectedContext?.personId,
                personId: _person,
                modelId: selectedLora.id,
                executionEngine: 'reface_photo_lora',
                sourceFaceIds: _loraHybridSwap ? _sources.toList() : const [],
              ),
            );
      } else {
        File? dfmFile;
        if (_identityMode == 'dfm' && _selectedPhoneDfmId != null) {
          final phoneDfms =
              ref.read(dfmModelsProvider).value ?? const <DfmModelRecord>[];
          final phoneDfm = phoneDfms
              .where((m) => m.id == _selectedPhoneDfmId)
              .firstOrNull;
          if (phoneDfm == null) {
            throw FormatException(l10n.refaceModelFileUnavailable);
          }
          dfmFile = ref.read(fileStoreProvider).resolve(phoneDfm.path);
          if (!await dfmFile.exists()) {
            throw FormatException(l10n.refaceModelFileUnavailable);
          }
        }
        final useVideoV2 = _video != null && caps.engines.refaceVideoV2;
        final effectiveBoost = _effectiveIdentityBoost(caps);
        final effective3dGeometry = useVideoV2 ? false : _use3dGeometry;
        final params = <String, dynamic>{
          'source_faces': source,
          'model_id': caps.embeddingModelId,
          if (_identityMode != 'dfm') 'restorer': _restorer,
          'use_parser': _parser,
          'use_occluder': _occluder,
          'realism_preset': _preset,
          'quality_profile': _qualityProfile,
          if (caps.engines.refaceGeometry && effective3dGeometry)
            'use_3d_geometry': true,
          if (_identityMode != 'dfm') 'identity_boost': effectiveBoost,
          'preview': preview,
          if (_identityMode == 'dfm' && dfmFile == null) 'dfm_model': _dfm,
          if (useVideoV2) ...{
            'pipeline_version': 'v2',
            'color_transfer': _colorTransfer,
            'use_glint_tracking': caps.engines.faceGlintV2,
            'landmark_smoothing': 'zero_phase',
          },
          ..._targetSelection(),
        };
        id = await ref
            .read(studioRepositoryProvider)
            .enqueue(
              serverId: caps.serverId,
              type: 'reface_${_video == null ? 'image' : 'video'}',
              params: params,
              target: file,
              video: _video != null,
              identityBundle: bundleFile,
              dfmFile: dfmFile,
              personId: _person,
              context: ArtifactContext(
                mediaId: _contextMediaId,
                assetId: _contextAssetId,
                detectionId: selectedContext?.id,
                targetPersonId: selectedContext?.personId,
                personId: _identityMode == 'dfm' || _useImportedSource
                    ? null
                    : _person,
                sourceFaceIds: _identityMode == 'dfm' || _useImportedSource
                    ? const []
                    : _sources.toList(),
              ),
            );
      }
      ref.read(jobTrackerProvider).start();
      if (mounted) {
        if (preview) {
          await context.push('${Routes.jobs}/$id');
        } else {
          context.pushReplacement('${Routes.jobs}/$id');
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (temporary != null && await temporary.exists()) {
        await temporary.delete();
      }
      if (bundleFile != null && await bundleFile.exists()) {
        await bundleFile.delete();
      }
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final caps = _caps(ref.watch(serverStatusProvider).value);
    final buildingProfile =
        _person != null &&
        (ref.watch(jobsProvider).value ?? const <JobRow>[]).any(
          (job) =>
              job.type == 'build_identity' &&
              job.personId == _person &&
              !const [
                'completed',
                'failed',
                'paused',
                'lost',
                'cancelled',
              ].contains(job.status),
        );
    final identitySets =
        (ref.watch(identitySetsProvider).value ?? const <IdentitySetRow>[])
            .where((set) => set.personId == _person)
            .toList();
    final savedIdentity = identitySets.any((s) => s.id == _identitySet)
        ? _identitySet
        : null;
    final allLoras = ref.watch(lorasProvider).value ?? const <LoraRow>[];
    final personLoras = _person == null
        ? const <LoraRow>[]
        : allLoras.where((l) => l.personId == _person).toList();
    if (personLoras.isNotEmpty &&
        !personLoras.any((l) => l.id == _selectedLoraId)) {
      _selectedLoraId = personLoras.first.id;
    } else if (personLoras.isEmpty) {
      _selectedLoraId = null;
    }

    final phoneDfms =
        ref.watch(dfmModelsProvider).value ?? const <DfmModelRecord>[];
    final hasPhoneDfm =
        (caps?.engines.dfmBlobUpload ?? false) && phoneDfms.isNotEmpty;
    final hasPcDfm = caps?.engines.dfmModels.isNotEmpty == true;
    final dfmSupported =
        (caps?.engines.reface == true || caps?.engines.refaceVideoV2 == true) &&
        (hasPcDfm || hasPhoneDfm);

    final available = <String>[
      if (caps?.engines.reface == true) 'photos',
      if (_video == null && (caps?.engines.refacePhotoLora ?? false))
        'photo_lora',
      if (dfmSupported) 'dfm',
    ];
    final ownedDfm = hasPhoneDfm && _person != null
        ? phoneDfms.where((model) => model.personId == _person).firstOrNull
        : null;
    if (!_manualIdentity &&
        caps != null &&
        !_useImportedSource &&
        !_directSource &&
        _identitySet == null &&
        _step < 2) {
      if (_video == null &&
          personLoras.isNotEmpty &&
          available.contains('photo_lora')) {
        _identityMode = 'photo_lora';
      } else if (_video != null &&
          ownedDfm != null &&
          available.contains('dfm')) {
        _identityMode = 'dfm';
        _selectedPhoneDfmId = ownedDfm.id;
        _qualityProfile = 'balanced';
      } else if (available.contains('photos')) {
        _identityMode = 'photos';
      }
    }
    if (caps != null && !available.contains(_identityMode)) {
      _identityMode = available.isEmpty ? 'photos' : available.first;
    }
    if (_restorer != 'auto' &&
        _restorer != 'none' &&
        !(caps?.restorers.contains(_restorer) ?? false)) {
      _restorer = 'auto';
    }
    if (caps != null &&
        ref.watch(dfmModelsProvider).hasValue &&
        _selectedPhoneDfmId != null &&
        (!hasPhoneDfm || !phoneDfms.any((m) => m.id == _selectedPhoneDfmId))) {
      _selectedPhoneDfmId = null;
    }
    if (caps != null &&
        caps.engines.dfmModels.isNotEmpty &&
        !caps.engines.dfmModels.contains(_dfm)) {
      _dfm = caps.engines.dfmModels.first;
    }
    if (_selectedPhoneDfmId == null && hasPhoneDfm) {
      final owned = _person == null
          ? null
          : phoneDfms.where((m) => m.personId == _person).firstOrNull;
      if (owned != null || !hasPcDfm) {
        _selectedPhoneDfmId = (owned ?? phoneDfms.first).id;
      }
    }
    final identityLabel = switch (_identityMode) {
      'photo_lora' => l10n.refacePhotoLoraMode,
      'dfm' => l10n.refaceTrainedIdentity,
      _ => l10n.refacePhotosIdentity,
    };
    return Scaffold(
      appBar: AppBar(title: Text(l10n.refaceTitle)),
      body: Column(
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: GuidedWorkflow(
              progressLabel: l10n.workflowProgress(_step + 1, 3),
              currentStep: _step,
              onStepCancel: _busy || _step == 0
                  ? null
                  : () => setState(() {
                      _step--;
                      _error = null;
                    }),
              onStepContinue: _busy || caps == null || available.isEmpty
                  ? null
                  : () async {
                      final bundle = _step == 1
                          ? await _savedIdentityBundle(caps)
                          : null;
                      if (!mounted ||
                          !_validate(l10n, hasBundle: bundle != null)) {
                        return;
                      }
                      if (_step < 2) {
                        setState(() => _step++);
                      } else {
                        _submit(caps);
                      }
                    },
              controlsBuilder: (context, details) => OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                overflowSpacing: 8,
                children: [
                  if (_step > 0) ...[
                    TextButton(
                      onPressed: details.onStepCancel,
                      child: Text(l10n.back),
                    ),
                  ],
                  if (_step == 2 && _identityMode != 'photo_lora')
                    OutlinedButton(
                      key: const Key('reface-preview'),
                      onPressed: _busy || caps == null
                          ? null
                          : () => _submit(caps, preview: true),
                      child: Text(
                        _video == null
                            ? l10n.refacePreview
                            : l10n.refacePreviewThreeSeconds,
                      ),
                    ),
                  FilledButton(
                    key: const Key('reface-next'),
                    onPressed: details.onStepContinue,
                    child: Text(_step != 2 ? l10n.next : l10n.refaceStartSwap),
                  ),
                ],
              ),
              steps: [
                Step(
                  title: Text(l10n.refaceTarget),
                  isActive: _step == 0,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (caps == null) Text(l10n.studioNeedsPc),
                      if (caps != null && available.isEmpty)
                        Text(l10n.refaceUnifiedUnavailable),
                      OutlinedButton.icon(
                        key: const Key('reface-target'),
                        onPressed: _busy || caps == null ? null : _pickTarget,
                        icon: const Icon(Icons.perm_media_outlined),
                        label: Text(l10n.chooseTargetMedia),
                      ),
                      SwitchListTile(
                        key: const Key('reface-all-faces'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(l10n.refaceAllFaces),
                        subtitle: Text(l10n.refaceAllFacesHint),
                        value: _replaceAllFaces,
                        onChanged: _busy ? null : _setReplaceAllFaces,
                      ),
                      if (_photo != null &&
                          _analysis == null &&
                          caps != null &&
                          !_replaceAllFaces)
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () =>
                                    _pickPhoto(_photo!, target: _contextTarget),
                          child: const Text('Detect target faces'),
                        ),
                      if (_photo != null && _analysis == null)
                        PreviewImage.memory(
                          _photo!,
                          height: 220,
                          fit: BoxFit.contain,
                        ),
                      if (_photo != null && _analysis != null) ...[
                        const SizedBox(height: 12),
                        ImageExpand(
                          source: ImagePreviewSource.bytes(_photo!),
                          child: AspectRatio(
                            aspectRatio: _analysis!.imageW / _analysis!.imageH,
                            child: LayoutBuilder(
                              builder: (context, constraints) => Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.memory(_photo!, fit: BoxFit.fill),
                                  if (!_replaceAllFaces)
                                    for (
                                      var i = 0;
                                      i < _analysis!.faces.length;
                                      i++
                                    )
                                      Positioned(
                                        left:
                                            _analysis!.faces[i].bbox.x /
                                            _analysis!.imageW *
                                            constraints.maxWidth,
                                        top:
                                            _analysis!.faces[i].bbox.y /
                                            _analysis!.imageH *
                                            constraints.maxHeight,
                                        width:
                                            _analysis!.faces[i].bbox.w /
                                            _analysis!.imageW *
                                            constraints.maxWidth,
                                        height:
                                            _analysis!.faces[i].bbox.h /
                                            _analysis!.imageH *
                                            constraints.maxHeight,
                                        child: Semantics(
                                          label: l10n.analyzeFaceTitle(i + 1),
                                          selected: _targets.contains(i),
                                          button: true,
                                          child: GestureDetector(
                                            key: Key('target-face-$i'),
                                            onTap: () => setState(() {
                                              if (!_targets.remove(i)) {
                                                _targets.add(i);
                                              }
                                            }),
                                            child: CustomPaint(
                                              painter: DetectionBoxPainter(
                                                isFace: true,
                                                outline:
                                                    _analysis!
                                                            .faces[i]
                                                            .outline ==
                                                        null
                                                    ? null
                                                    : [
                                                        for (final p
                                                            in _analysis!
                                                                .faces[i]
                                                                .outline!)
                                                          Offset(
                                                            (p.dx -
                                                                    _analysis!
                                                                        .faces[i]
                                                                        .bbox
                                                                        .x) /
                                                                _analysis!
                                                                    .faces[i]
                                                                    .bbox
                                                                    .w,
                                                            (p.dy -
                                                                    _analysis!
                                                                        .faces[i]
                                                                        .bbox
                                                                        .y) /
                                                                _analysis!
                                                                    .faces[i]
                                                                    .bbox
                                                                    .h,
                                                          ),
                                                      ],
                                                fillColor: _targets.contains(i)
                                                    ? Colors.greenAccent
                                                          .withValues(
                                                            alpha: 0.20,
                                                          )
                                                    : Colors.black.withValues(
                                                        alpha: 0.10,
                                                      ),
                                                borderColor:
                                                    _targets.contains(i)
                                                    ? Colors.greenAccent
                                                    : Colors.white,
                                                borderWidth: 3,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (!_replaceAllFaces) ...[
                          Text(l10n.selectedTargetFaces),
                          RefaceFaceChoices(
                            groups: [
                              for (final face in _analysis!.faces)
                                RefaceFaceGroup(face),
                            ],
                            selected: _targets,
                            keyPrefix: 'photo-target-face',
                            enabled: !_busy,
                            onToggle: (index) => setState(() {
                              if (!_targets.remove(index)) _targets.add(index);
                            }),
                          ),
                          if (_analysis!.faces.isEmpty)
                            Text(l10n.analyzeNoFaces),
                        ],
                      ],
                      if (_video != null) ...[
                        Text(_video!.uri.pathSegments.last),
                        const SizedBox(height: 12),
                        RefaceVideoTrimmer(
                          key: ValueKey('reface-trimmer-$_targetRevision'),
                          file: _video!,
                          active: _step == 0,
                          enabled: !_busy,
                          onChanged: _trimChanged,
                          onPositionChanged: (position) =>
                              _previewPosition = position,
                        ),
                        const SizedBox(height: 12),
                        if (!_replaceAllFaces) ...[
                          Text(l10n.refaceTargetPeopleHint),
                          if (_detectingTarget) ...[
                            LinearProgressIndicator(
                              value: _targetScanProgress == 0
                                  ? null
                                  : _targetScanProgress,
                            ),
                            Text(
                              _targetScanProgress == 0
                                  ? l10n.refaceReadingVideo
                                  : l10n.refaceFindingFaces,
                              key: const Key('reface-video-scan-status'),
                            ),
                          ] else ...[
                            if (_targetScanError != null)
                              Text(
                                _targetScanError!,
                                key: const Key('reface-video-scan-error'),
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              )
                            else if (_videoFaces.isEmpty && _videoTrim != null)
                              Text(l10n.analyzeNoFaces)
                            else if (_videoFaces.isNotEmpty)
                              Text(
                                l10n.refaceVideoPeopleFound(_videoFaces.length),
                              ),
                            RefaceFaceChoices(
                              groups: _videoFaces,
                              selected: _targets,
                              keyPrefix: 'video-target-face',
                              enabled: !_busy,
                              onToggle: (index) => setState(() {
                                if (!_targets.remove(index)) {
                                  _targets.add(index);
                                }
                              }),
                            ),
                            TextButton.icon(
                              key: const Key('reface-detect-video-faces'),
                              onPressed:
                                  _busy || caps == null || _videoTrim == null
                                  ? null
                                  : () {
                                      _targetScanTimer?.cancel();
                                      final generation =
                                          ++_targetScanGeneration;
                                      setState(() {
                                        _detectingTarget = true;
                                        _targetScanProgress = 0;
                                        _targetScanError = null;
                                        _error = null;
                                      });
                                      _detectVideoFaces(
                                        generation,
                                        _videoTrim!,
                                      );
                                    },
                              icon: const Icon(Icons.face_outlined),
                              label: Text(l10n.refaceDetectVideoFaces),
                            ),
                            TextButton.icon(
                              key: const Key('reface-detect-current-frame'),
                              onPressed:
                                  _busy || caps == null || _videoTrim == null
                                  ? null
                                  : _detectShownFrame,
                              icon: const Icon(Icons.center_focus_strong),
                              label: Text(l10n.refaceDetectShownFrame),
                            ),
                            if (caps == null) Text(l10n.studioNeedsPc),
                          ],
                        ],
                      ],
                    ],
                  ),
                ),
                Step(
                  title: Text(l10n.refaceSourceStep),
                  isActive: _step == 1,
                  content: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (available.length > 1) ...[
                        Material(
                          color: Theme.of(
                            context,
                          ).colorScheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(14),
                          child: ListTile(
                            title: Text(
                              _manualIdentity
                                  ? identityLabel
                                  : l10n.refaceSmartAuto(identityLabel),
                            ),
                            trailing: TextButton(
                              key: const Key('reface-identity-change'),
                              onPressed: () => setState(
                                () => _showIdentityChoices =
                                    !_showIdentityChoices,
                              ),
                              child: Text(l10n.refaceChangeIdentity),
                            ),
                          ),
                        ),
                        if (_showIdentityChoices)
                          DropdownButtonFormField<String>(
                            key: ValueKey('identity-source-$_identityMode'),
                            isExpanded: true,
                            initialValue: _identityMode,
                            decoration: InputDecoration(
                              labelText: l10n.refaceIdentityMethod,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'auto',
                                child: Text(l10n.refaceAutomaticIdentity),
                              ),
                              if (available.contains('photos'))
                                DropdownMenuItem(
                                  value: 'photos',
                                  child: Text(l10n.refacePhotosIdentity),
                                ),
                              if (available.contains('photo_lora'))
                                DropdownMenuItem(
                                  value: 'photo_lora',
                                  child: Text(l10n.refacePhotoLoraMode),
                                ),
                              if (available.contains('dfm'))
                                DropdownMenuItem(
                                  value: 'dfm',
                                  child: Text(l10n.refaceTrainedIdentity),
                                ),
                            ],
                            onChanged: (value) {
                              if (value == 'auto') {
                                setState(() {
                                  _manualIdentity = false;
                                  _showIdentityChoices = false;
                                });
                              } else if (value != null) {
                                _chooseIdentityMode(value);
                                setState(() => _showIdentityChoices = false);
                              }
                            },
                          ),
                      ],
                      if (_identityMode != 'dfm' || !_manualIdentity)
                        OutlinedButton(
                          key: const Key('reface-person'),
                          onPressed: _busy
                              ? null
                              : () async {
                                  final person = await pickPerson(
                                    context,
                                    allowNew: false,
                                    title: l10n.selectSourcePerson,
                                  );
                                  if (person?.personId != null && mounted) {
                                    await _loadPerson(person!.personId!);
                                  }
                                },
                          child: Text(_personName ?? l10n.selectSourcePerson),
                        ),
                      if (_video == null &&
                          _person != null &&
                          (caps?.engines.refacePhotoLora ?? false) &&
                          personLoras.isEmpty) ...[
                        const SizedBox(height: 8),
                        Card(
                          key: const Key('reface-train-face-lora-card'),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(l10n.refaceTrainFaceLoraHint),
                                const SizedBox(height: 8),
                                FilledButton.tonalIcon(
                                  key: const Key('reface-train-face-lora-cta'),
                                  onPressed: () => context.push(
                                    '${Routes.studioCuration}/$_person?mode=face_only&name=${Uri.encodeComponent(_personName ?? 'person')}',
                                  ),
                                  icon: const Icon(Icons.auto_awesome),
                                  label: Text(l10n.refaceTrainFaceLoraCta),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (_video == null &&
                          _identityMode == 'photo_lora' &&
                          personLoras.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        DropdownButtonFormField<String>(
                          key: const Key('reface-photo-lora-picker'),
                          isExpanded: true,
                          initialValue: _selectedLoraId,
                          decoration: InputDecoration(
                            labelText: l10n.refaceChooseLora,
                          ),
                          items: [
                            for (final lora in personLoras)
                              DropdownMenuItem(
                                value: lora.id,
                                child: Text(lora.triggerWord),
                              ),
                          ],
                          onChanged: _busy
                              ? null
                              : (val) => setState(() => _selectedLoraId = val),
                        ),
                      ],
                      if (_video != null &&
                          _person != null &&
                          !phoneDfms.any((m) => m.personId == _person)) ...[
                        const SizedBox(height: 8),
                        Card(
                          key: const Key('reface-train-dfm-card'),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(l10n.refaceTrainDfmHint),
                                const SizedBox(height: 8),
                                FilledButton.tonalIcon(
                                  key: const Key('reface-train-dfm-cta'),
                                  onPressed: () => context.push(
                                    '${Routes.studioRefaceTrainDfm}?personId=$_person',
                                  ),
                                  icon: const Icon(
                                    Icons.smart_display_outlined,
                                  ),
                                  label: Text(l10n.refaceTrainDfmCta),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (_identityMode == 'dfm' && caps != null) ...[
                        const SizedBox(height: 8),
                        _buildDfmDropdown(
                          l10n: l10n,
                          caps: caps,
                          phoneDfms: phoneDfms,
                          hasPhoneDfm: hasPhoneDfm,
                          fieldKey: const Key('reface-dfm-picker'),
                        ),
                        if (caps.engines.dfmTrain)
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              onPressed: () => context.push(
                                _person == null
                                    ? Routes.studioRefaceTrainDfm
                                    : '${Routes.studioRefaceTrainDfm}?personId=$_person',
                              ),
                              icon: const Icon(Icons.add_circle_outline),
                              label: Text(l10n.refaceTrainDfmCta),
                            ),
                          ),
                      ],
                      if (_identityMode == 'photos' &&
                          _person != null &&
                          !_directSource &&
                          !_useImportedSource &&
                          caps != null &&
                          caps.engines.identityBundle) ...[
                        FilledButton.tonalIcon(
                          key: const Key('reface-build-gallery-profile'),
                          onPressed:
                              _busy || buildingProfile || _sources.isEmpty
                              ? null
                              : () => _buildIdentity(caps, fromGallery: true),
                          icon: const Icon(Icons.collections_outlined),
                          label: Text(
                            buildingProfile
                                ? l10n.refaceProfileBuilding
                                : l10n.refaceBuildGalleryProfile,
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy || buildingProfile
                              ? null
                              : () => _buildIdentity(caps, fromGallery: false),
                          icon: const Icon(Icons.add_photo_alternate_outlined),
                          label: Text(l10n.refaceBuildImportedProfile),
                        ),
                        SwitchListTile(
                          title: Text(l10n.refaceUseSavedProfile),
                          value: _useIdentityBundle,
                          onChanged: _busy || buildingProfile
                              ? null
                              : (value) =>
                                    setState(() => _useIdentityBundle = value),
                        ),
                      ],
                      if (_identityMode == 'photos' &&
                          _faces.isNotEmpty &&
                          caps != null &&
                          _faces.any(
                            (face) => face.modelId != caps.embeddingModelId,
                          ))
                        const Text(
                          'These source faces use a different embedding model from the connected PC. Select compatible source faces or a matching model.',
                        ),
                      if (_identityMode == 'photos') ...[
                        OutlinedButton.icon(
                          key: const Key('reface-source-media'),
                          onPressed: _busy || caps == null
                              ? null
                              : _addSourceMedia,
                          icon: const Icon(Icons.add_photo_alternate_outlined),
                          label: Text(l10n.refaceAddSourceMedia),
                        ),
                        Text(l10n.refaceSourceMediaHint),
                        if (_busy)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 8),
                            child: LinearProgressIndicator(),
                          ),
                        if (_importedMediaCount > 0) ...[
                          Text(
                            l10n.refaceSourceMediaCount(_importedMediaCount),
                          ),
                          if (_importedSources.isEmpty)
                            Text(l10n.analyzeNoFaces),
                          RefaceFaceChoices(
                            groups: _importedSources,
                            selected: {
                              _useImportedSource && _importedSource != null
                                  ? _importedSource!
                                  : -1,
                            },
                            keyPrefix: 'imported-source-face',
                            enabled: !_busy,
                            onToggle: (index) => setState(() {
                              _useImportedSource = true;
                              _importedSource = index;
                              _person = null;
                              _personName = null;
                              _identitySet = null;
                              _sources.clear();
                              _faces = [];
                            }),
                          ),
                          TextButton(
                            key: const Key('reface-clear-source-media'),
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                    _importedSources.clear();
                                    _importedSource = null;
                                    _importedModelId = null;
                                    _importedMediaCount = 0;
                                    _useImportedSource = false;
                                  }),
                            child: Text(l10n.refaceClearSourceMedia),
                          ),
                        ],
                      ],
                      if (_identityMode == 'photos') Text(l10n.sourceFacesHint),
                      if (_person != null && _identityMode == 'photos') ...[
                        if (identitySets.isNotEmpty)
                          DropdownButtonFormField<int>(
                            isExpanded: true,
                            key: ValueKey('identity-set-$savedIdentity'),
                            initialValue: savedIdentity,
                            decoration: InputDecoration(
                              labelText: l10n.identitySaved,
                            ),
                            items: [
                              for (final set in identitySets)
                                DropdownMenuItem(
                                  value: set.id,
                                  child: Text(set.name),
                                ),
                            ],
                            onChanged: _busy
                                ? null
                                : (id) {
                                    if (id != null) _useIdentity(id);
                                  },
                          ),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton.icon(
                              key: const Key('identity-save'),
                              onPressed: _busy || _sources.isEmpty
                                  ? null
                                  : _saveIdentity,
                              icon: const Icon(Icons.bookmark_add_outlined),
                              label: Text(l10n.identitySave),
                            ),
                            if (savedIdentity != null)
                              TextButton.icon(
                                onPressed: _busy ? null : _deleteIdentity,
                                icon: const Icon(Icons.delete_outline),
                                label: Text(l10n.identityDelete),
                              ),
                          ],
                        ),
                      ],
                      if (_identityMode == 'photos')
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final face in _faces)
                              SizedBox(
                                width: 76,
                                child: Column(
                                  children: [
                                    SizedBox(
                                      width: 64,
                                      height: 64,
                                      child: CropImage(path: face.cropPath),
                                    ),
                                    Checkbox(
                                      key: Key('source-face-${face.id}'),
                                      value: _sources.contains(face.id),
                                      onChanged: _busy
                                          ? null
                                          : (_) => setState(() {
                                              _identitySet = null;
                                              _useIdentityBundle = false;
                                              if (!_sources.remove(face.id)) {
                                                _sources.add(face.id);
                                              }
                                            }),
                                    ),
                                    Text(
                                      '${(face.qualityScore * 100).round()}%',
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
                Step(
                  title: Text(l10n.refaceRenderStep),
                  isActive: _step == 2,
                  content: Column(
                    children: [
                      if (available.isEmpty)
                        Text(l10n.refaceUnifiedUnavailable),
                      if (available.isNotEmpty) ...[
                        Card(
                          key: const Key('reface-auto-summary'),
                          margin: const EdgeInsets.only(bottom: 12),
                          child: ListTile(
                            leading: Icon(
                              Icons.auto_awesome_rounded,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            title: Text(
                              _isAutoBestQuality
                                  ? 'Auto best quality is active'
                                  : 'Custom quality settings',
                            ),
                            subtitle: Text(_autoQualityReason()),
                            trailing: _isAutoBestQuality
                                ? const Icon(Icons.check_circle_outline)
                                : TextButton(
                                    key: const Key('reface-reset-auto-best'),
                                    onPressed: _applyAutoBestQuality,
                                    child: const Text('Use best'),
                                  ),
                          ),
                        ),
                      ],
                      if (_identityMode != 'photo_lora' &&
                          _identityMode != 'dfm')
                        _QualityPresets(
                          options: qualityOptions(l10n, takes: _takes(caps)),
                          selected: _qualityProfile,
                          onChanged: _chooseQualityProfile,
                        ),
                      ExpansionTile(
                        key: const PageStorageKey('reface-pro-settings'),
                        title: Text(l10n.refaceProSettings),
                        children: [
                          if (_identityMode == 'photo_lora') ...[
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                '${l10n.refaceLoraStrength}: ${_loraStrength.toStringAsFixed(2)}',
                              ),
                            ),
                            Slider(
                              key: const Key('reface-lora-strength'),
                              value: _loraStrength,
                              min: 0.35,
                              max: 0.90,
                              divisions: 11,
                              label: _loraStrength.toStringAsFixed(2),
                              onChanged: (value) =>
                                  setState(() => _loraStrength = value),
                            ),
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                '${l10n.refaceLoraWeight}: ${_loraWeight.toStringAsFixed(2)}',
                              ),
                            ),
                            Slider(
                              key: const Key('reface-lora-weight'),
                              value: _loraWeight,
                              min: 0.40,
                              max: 1.20,
                              divisions: 16,
                              label: _loraWeight.toStringAsFixed(2),
                              onChanged: (value) =>
                                  setState(() => _loraWeight = value),
                            ),
                            SwitchListTile(
                              key: const Key('reface-lora-hybrid-swap'),
                              contentPadding: EdgeInsets.zero,
                              title: Text(l10n.refaceLoraHybridSwap),
                              subtitle: Text(l10n.refaceLoraHybridSwapHint),
                              value: _loraHybridSwap,
                              onChanged: (value) =>
                                  setState(() => _loraHybridSwap = value),
                            ),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(l10n.protectOcclusions),
                              value: _occluder,
                              onChanged: (v) => setState(() => _occluder = v),
                            ),
                          ] else ...[
                            if (_video != null &&
                                (caps?.engines.refaceVideoV2 ?? false)) ...[
                              DropdownButtonFormField<String>(
                                key: const Key('reface-color-transfer'),
                                isExpanded: true,
                                initialValue: _colorTransfer,
                                decoration: InputDecoration(
                                  labelText: l10n.refaceColorMatching,
                                ),
                                items: [
                                  DropdownMenuItem(
                                    value: 'mkl',
                                    child: Text(l10n.refaceColorMkl),
                                  ),
                                  DropdownMenuItem(
                                    value: 'rct',
                                    child: Text(l10n.refaceColorRct),
                                  ),
                                  DropdownMenuItem(
                                    value: 'none',
                                    child: Text(l10n.refaceColorNone),
                                  ),
                                ],
                                onChanged: (value) {
                                  if (value != null) {
                                    setState(() => _colorTransfer = value);
                                  }
                                },
                              ),
                              const SizedBox(height: 12),
                            ],
                            if (_identityMode == 'dfm' && caps != null) ...[
                              _buildDfmDropdown(
                                l10n: l10n,
                                caps: caps,
                                phoneDfms: phoneDfms,
                                hasPhoneDfm: hasPhoneDfm,
                              ),
                              Text(l10n.refaceDfmHint),
                            ] else ...[
                              Text(l10n.refaceRestorationIntro),
                              const SizedBox(height: 12),
                              RefaceOptionPicker(
                                fieldKey: ValueKey('restorer-$_qualityProfile'),
                                descriptionKey: const Key(
                                  'reface-restorer-description',
                                ),
                                label: l10n.refaceRestorer,
                                value: _restorer,
                                options: restorationOptions(
                                  l10n,
                                  caps?.restorers ?? [],
                                  caps?.refaceProfiles[_qualityProfile],
                                ),
                                onChanged: (value) =>
                                    setState(() => _restorer = value),
                              ),
                              DropdownButtonFormField<String>(
                                isExpanded: true,
                                initialValue: _preset,
                                decoration: InputDecoration(
                                  labelText: l10n.refacePreset,
                                ),
                                items: [
                                  DropdownMenuItem(
                                    value: 'natural',
                                    child: Text(l10n.presetNatural),
                                  ),
                                  DropdownMenuItem(
                                    value: 'maximum_detail',
                                    child: Text(l10n.presetDetail),
                                  ),
                                  DropdownMenuItem(
                                    value: 'clean',
                                    child: Text(l10n.presetClean),
                                  ),
                                ],
                                onChanged: (value) =>
                                    setState(() => _preset = value!),
                              ),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(l10n.useFaceParser),
                                value: _parser,
                                onChanged: (value) =>
                                    setState(() => _parser = value),
                              ),
                              if (caps?.engines.refaceGeometry ?? false)
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text(
                                    'Experimental 3D visibility mask',
                                  ),
                                  value: _use3dGeometry,
                                  onChanged: (value) =>
                                      setState(() => _use3dGeometry = value),
                                ),
                              Text(l10n.refaceIdentityBoost),
                              Slider(
                                key: const Key('reface-identity-boost'),
                                value: _effectiveIdentityBoost(caps),
                                min: 0,
                                max: 1,
                                divisions: 20,
                                label: _effectiveIdentityBoost(
                                  caps,
                                ).toStringAsFixed(2),
                                onChanged: (value) => setState(() {
                                  _identityBoost = value;
                                  _identityBoostTouched = true;
                                }),
                              ),
                            ],
                            Text(l10n.refaceSpeedNote),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(l10n.protectOcclusions),
                              value: _occluder,
                              onChanged: (v) => setState(() => _occluder = v),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 24),
                      Text(
                        '${l10n.refaceTitle} · ${_video == null ? l10n.resultPhoto : l10n.resultVideo} · ${_identityMode == 'dfm'
                            ? l10n.refaceTrainedIdentity
                            : _identityMode == 'photo_lora'
                            ? l10n.refacePhotoLoraMode
                            : qualityOptions(l10n).firstWhere((option) => option.value == _qualityProfile).title}',
                      ),
                      Text(
                        _replaceAllFaces
                            ? l10n.refaceAllFaces
                            : l10n.selectedTargetFaces,
                      ),
                      if (_identityMode == 'photos')
                        Text(
                          '${_useImportedSource ? l10n.refaceSourceMedia : (_personName ?? l10n.refaceIdentity)} · ${_useImportedSource && _importedSource != null ? _importedSources[_importedSource!].samples.length : _sources.length}',
                        ),
                      const SizedBox(height: 12),
                      Text(l10n.refaceReviewHint),
                      if (_preflight() case final preflight?) ...[
                        const SizedBox(height: 12),
                        RefacePreflightCard(preflight: preflight),
                      ],
                      if (_videoTrim case final trim?)
                        Text(
                          '${l10n.refaceTrimStart}: ${trimTime(trim.start)} · ${l10n.refaceTrimEnd}: ${trimTime(trim.end)}',
                        ),
                      if (_identityMode != 'photo_lora') ...[
                        const SizedBox(height: 12),
                        Text(l10n.refacePreviewHint),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDfmDropdown({
    required AppLocalizations l10n,
    required Capabilities caps,
    required List<DfmModelRecord> phoneDfms,
    required bool hasPhoneDfm,
    Key? fieldKey,
  }) {
    final items = <DropdownMenuItem<String>>[
      if (hasPhoneDfm)
        for (final model in phoneDfms)
          DropdownMenuItem(
            value: 'phone:${model.id}',
            child: Text(
              '${l10n.refacePhoneDfmPrefix}: ${model.name} (${model.architecture.toUpperCase()} ${model.resolution}px)',
            ),
          ),
      for (final model in caps.engines.dfmModels)
        DropdownMenuItem(
          value: 'pc:$model',
          child: Text('${l10n.refacePcDfmPrefix}: $model'),
        ),
    ];
    final current = _selectedPhoneDfmId != null
        ? 'phone:$_selectedPhoneDfmId'
        : (_dfm != null ? 'pc:$_dfm' : null);
    final safeValue = items.any((item) => item.value == current)
        ? current
        : (items.isNotEmpty ? items.first.value : null);

    return DropdownButtonFormField<String>(
      key: fieldKey,
      isExpanded: true,
      initialValue: safeValue,
      decoration: InputDecoration(labelText: l10n.dfmModel),
      items: items,
      onChanged: (value) {
        if (value == null) return;
        setState(() {
          if (value.startsWith('phone:')) {
            _selectedPhoneDfmId = value.substring('phone:'.length);
          } else if (value.startsWith('pc:')) {
            _selectedPhoneDfmId = null;
            _dfm = value.substring('pc:'.length);
          }
        });
      },
    );
  }
}

class _QualityPresets extends StatelessWidget {
  const _QualityPresets({
    required this.options,
    required this.selected,
    required this.onChanged,
  });
  final List<RefaceOption> options;
  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const Key('reface-quality-profile'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final option in options)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              color: option.value == selected
                  ? scheme.primaryContainer
                  : scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(14),
              child: Semantics(
                selected: option.value == selected,
                child: ListTile(
                  key: Key('reface-quality-${option.value}'),
                  title: Text(option.title),
                  subtitle: Text(option.summary),
                  trailing: option.value == selected
                      ? const Icon(Icons.check_rounded)
                      : null,
                  onTap: () => onChanged(option.value),
                ),
              ),
            ),
          ),
        Text(
          options.firstWhere((option) => option.value == selected).description,
          key: const Key('reface-quality-description'),
        ),
      ],
    );
  }
}
