import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/feedback/tonal_skeleton.dart';

import '../../data/repositories/artifact_context.dart';
import '../../data/repositories/media_queries.dart';
import '../../data/db/app_database.dart' show ResultRow;
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../library/media_grid.dart';
import '../results/result_export.dart';
import '../shared/person_picker.dart';
import '../studio/studio_helpers.dart';
import 'mask_builder.dart';
import 'reference_crop.dart';
import 'selection_model.dart';
import 'smart_selector.dart';

class PhotoEditScreen extends ConsumerStatefulWidget {
  const PhotoEditScreen({super.key, this.mediaId, this.initialPhotoBytes});

  final int? mediaId;
  final Uint8List? initialPhotoBytes;

  @override
  ConsumerState<PhotoEditScreen> createState() => _PhotoEditScreenState();
}

class _PhotoEditScreenState extends ConsumerState<PhotoEditScreen> {
  static const _maxReferences = 3;
  final _promptController = TextEditingController();
  final _selectionModel = SelectionModel();

  Uint8List? _photoBytes;
  ui.Image? _decodedPhoto;
  SmartImageThumb? _smartThumb;
  int? _contextMediaId;
  String? _contextAssetId;

  var _activeTool = SelectionTool.brush;
  var _operation = PhotoEditOperation.remove;
  var _removeQuality = RemoveQuality.clean;
  var _upscaleFactor = UpscaleFactor.x2;
  var _upscalePreset = UpscalePreset.photo;
  var _faceEnhance = FaceEnhanceLevel.natural;
  var _selectedModel = PhotoEditModel.realisticVision;
  var _guided = false;
  var _autoBody = false;
  var _clothingArea = 'infer';
  var _keepBodyShape = false;
  bool get _usesAutoBody =>
      _operation == PhotoEditOperation.replace && _autoBody;
  bool get _isMasklessMode =>
      _operation == PhotoEditOperation.upscale || _usesAutoBody;
  final _references = <Uint8List>[];
  var _brushRadius = 0.035;
  var _smartTolerance = 0.22;
  var _strength = 0.85;
  var _busy = false;
  String? _pendingJob;
  var _pausing = false;
  var _progressText = '';
  double _progress = 0.0;
  String? _error;

  double _scale = 1.0;
  Offset _offset = Offset.zero;
  double _baseScale = 1.0;
  Offset _baseOffset = Offset.zero;
  Offset _focalStart = Offset.zero;

  Uint8List? _resultBytes;
  File? _resultFile;
  ResultRow? _resultRow;
  var _showOriginal = false;
  var _splitPosition = 0.5;
  var _savedToGallery = false;

  List<Offset> _activeStrokePoints = [];
  Offset? _activeBoxStart;
  Offset? _activeBoxEnd;

  Rect? get _activeBoxRect {
    final start = _activeBoxStart;
    final end = _activeBoxEnd;
    if (start == null || end == null) return null;
    return Rect.fromPoints(start, end);
  }

  @override
  void initState() {
    super.initState();
    _selectionModel.addListener(_onSelectionChanged);
    if (widget.initialPhotoBytes != null) {
      _setPhoto(widget.initialPhotoBytes!);
    } else if (widget.mediaId != null) {
      Future<void>.microtask(_loadMediaPhoto);
    }
  }

  @override
  void dispose() {
    _selectionModel.removeListener(_onSelectionChanged);
    _selectionModel.dispose();
    _promptController.dispose();
    super.dispose();
  }

  void _onSelectionChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadMediaPhoto() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final source = await ref
          .read(mediaActionSourceProvider)
          .resolve(widget.mediaId!);
      if (source.isVideo) {
        throw const FormatException('AI Photo Edit requires a still photo.');
      }
      final bytes = source.photoBytes;
      if (bytes == null) {
        throw const FormatException('Could not read photo bytes.');
      }
      _contextMediaId = source.media.id;
      _contextAssetId = source.media.assetId;
      await _setPhoto(bytes);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPhoto(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final thumb = await SmartSelector.createThumbnail(frame.image);
      if (!mounted) return;
      setState(() {
        _photoBytes = bytes;
        _decodedPhoto = frame.image;
        _smartThumb = thumb;
        _resultBytes = null;
        _resultFile = null;
        _resultRow = null;
        _showOriginal = false;
        _splitPosition = 0.5;
        _savedToGallery = false;
        _selectionModel.clear();
        _activeStrokePoints = [];
        _activeBoxStart = null;
        _activeBoxEnd = null;
        _scale = 1.0;
        _offset = Offset.zero;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Failed to decode image: $e');
    }
  }

  Future<void> _submit() async {
    final photo = _photoBytes;
    final decoded = _decodedPhoto;
    final caps = studioCapabilities(ref.read(serverStatusProvider).value);

    if (photo == null || decoded == null) return;
    if (caps == null) {
      setState(() => _error = 'PC GPU server is offline or not paired.');
      return;
    }
    final operation = _operation;
    final isUpscale = operation == PhotoEditOperation.upscale;
    final automatic = _usesAutoBody;
    final keepShape =
        operation == PhotoEditOperation.replace &&
        (_keepBodyShape || automatic);
    if (isUpscale && !caps.engines.photoEditUpscale) {
      setState(
        () => _error = 'AI upscaling models are not installed on this PC.',
      );
      return;
    }
    if (automatic && !caps.engines.photoEditAutoBody ||
        keepShape && !caps.engines.photoEditBodyShape) {
      setState(
        () => _error = 'This PC does not have the body editing models ready.',
      );
      return;
    }
    if (!isUpscale && !automatic && !_selectionModel.hasSelection) {
      setState(
        () => _error = 'Select the body area, clothing, or object to edit.',
      );
      return;
    }
    if (operation == PhotoEditOperation.replace &&
        (!_guided || automatic) &&
        _promptController.text.trim().isEmpty) {
      setState(
        () => _error = 'Please enter a description for the replacement.',
      );
      return;
    }
    final guided = operation == PhotoEditOperation.replace && _guided;
    final model = guided ? PhotoEditModel.realisticVision : _selectedModel;
    final references = guided
        ? List<Uint8List>.of(_references)
        : const <Uint8List>[];
    if (guided && (!caps.engines.photoEditReference || references.isEmpty)) {
      setState(
        () => _error = caps.engines.photoEditReference
            ? 'Add at least one reference photo or choose Text only.'
            : 'Photo guidance is unavailable on this PC.',
      );
      return;
    }
    if (!guided &&
        operation == PhotoEditOperation.replace &&
        !_availableModels(caps.photoEditModels).contains(model)) {
      setState(
        () => _error = 'That model is unavailable. Choose another model.',
      );
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _progressText = isUpscale
          ? 'Preparing photo for upscale...'
          : 'Preparing mask...';
      _progress = 0.05;
    });

    final filesToClean = <File>[];
    try {
      // 1. Generate normalized PNG mask (capped to max 1024 for mobile memory safety)
      int targetW = decoded.width;
      int targetH = decoded.height;
      final maxDim = max(targetW, targetH);
      if (maxDim > 1024) {
        final scale = 1024.0 / maxDim;
        targetW = (targetW * scale).round();
        targetH = (targetH * scale).round();
      }

      final photoFile = await privatePickedPhoto(ref, photo);
      filesToClean.add(photoFile);
      File? maskFile;
      if (!isUpscale && !automatic) {
        final maskBytes = await MaskBuilder.buildMaskPng(
          _selectionModel,
          width: targetW,
          height: targetH,
        );
        final fileStore = ref.read(fileStoreProvider);
        final maskPath =
            'work/photo_edit/mask_${DateTime.now().microsecondsSinceEpoch}.png';
        await fileStore.write(maskPath, maskBytes);
        maskFile = fileStore.resolve(maskPath);
        filesToClean.add(maskFile);
      }
      final referenceFiles = <File>[];
      for (final bytes in references) {
        final file = await privatePickedPhoto(ref, bytes);
        referenceFiles.add(file);
        filesToClean.add(file);
      }
      if (!mounted) return;

      setState(() {
        _progressText = 'Uploading to PC server...';
        _progress = 0.15;
      });

      final operationStr = switch (operation) {
        PhotoEditOperation.remove => 'remove',
        PhotoEditOperation.watermark => 'watermark',
        PhotoEditOperation.upscale => 'upscale',
        PhotoEditOperation.replace => 'replace',
      };
      final promptStr = _promptController.text.trim();
      final params = isUpscale
          ? <String, dynamic>{
              'operation': 'upscale',
              'upscale_factor': _upscaleFactor.value,
              'upscale_preset': _upscalePreset.id,
              'face_enhance': _faceEnhance.id,
            }
          : <String, dynamic>{
              'operation': operationStr,
              'instruction': promptStr,
              'steps': 26,
              if (!automatic) 'mask_normalized': true,
              if (automatic) 'auto_body': true,
              if (automatic &&
                  caps.engines.photoEditClothingArea &&
                  _clothingArea != 'infer')
                'clothing_area': _clothingArea,
              if (keepShape) 'preserve_body_shape': true,
              'strength': _strength,
              if (operation == PhotoEditOperation.remove)
                'remove_quality': _removeQuality.id,
              if (operation == PhotoEditOperation.replace) 'model': model.id,
            };

      final jobId = await ref
          .read(studioRepositoryProvider)
          .enqueueInputs(
            serverId: caps.serverId,
            type: 'edit_image',
            context: ArtifactContext(
              mediaId: _contextMediaId,
              assetId: _contextAssetId,
            ),
            params: params,
            inputs: {
              'image': [photoFile],
              if (maskFile != null) 'mask': [maskFile],
              if (referenceFiles.isNotEmpty) 'refs': referenceFiles,
            },
          );

      if (!mounted) return;
      setState(() => _pendingJob = jobId);
      ref.read(jobTrackerProvider).start();

      // Monitor job until completed or failed
      await _waitForJobCompletion(jobId);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      for (final f in filesToClean) {
        if (await f.exists()) await f.delete();
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _pendingJob = null;
        });
      }
    }
  }

  Future<void> _addReference({required bool fromPerson}) async {
    if (_references.length >= _maxReferences) return;
    try {
      Uint8List? bytes;
      if (fromPerson) {
        final choice = await pickPerson(
          context,
          allowNew: false,
          title: 'Choose the person',
        );
        final personId = choice?.personId;
        if (!mounted || personId == null) return;
        final photo = await showModalBottomSheet<MediaListItem>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (context) => FractionallySizedBox(
            heightFactor: .85,
            child: Column(
              children: [
                const ListTile(title: Text('Choose a photo of this person')),
                Expanded(
                  child: MediaGrid(
                    filter: MediaFilter(personId: personId, kind: 'photo'),
                    empty: const Center(
                      child: Text('No photos are assigned to this person.'),
                    ),
                    onSelect: (photo) => Navigator.of(context).pop(photo),
                  ),
                ),
              ],
            ),
          ),
        );
        if (!mounted || photo == null) return;
        final source = await ref
            .read(mediaActionSourceProvider)
            .resolve(photo.id, maxSide: 1280);
        bytes = source.photoBytes;
        if (bytes == null) {
          throw const FormatException(
            'This reference photo could not be opened.',
          );
        }
      } else {
        bytes = await ref.read(photoPickerProvider).pickPhoto();
      }
      if (!mounted || bytes == null) return;
      final crop = await choosePhotoEditReference(context, bytes);
      if (!mounted || crop == null) return;
      setState(() => _references.add(crop));
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _pauseEdit() async {
    final id = _pendingJob;
    if (id == null || _pausing) return;
    setState(() => _pausing = true);
    try {
      final job = await ref.read(studioRepositoryProvider).job(id);
      if (job != null && mounted) {
        await ref.read(jobTrackerProvider).pause(job);
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _pausing = false);
    }
  }

  Future<void> _waitForJobCompletion(String jobId) async {
    final repo = ref.read(studioRepositoryProvider);
    final files = ref.read(fileStoreProvider);

    while (mounted) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!mounted) return;
      final job = await repo.job(jobId);
      if (job == null) {
        throw const FormatException('This edit is no longer available.');
      }

      if (mounted) {
        setState(() {
          _progress = job.progress.clamp(0.15, 0.95);
          _progressText = job.status == 'running'
              ? 'Processing AI edit (${(job.progress * 100).round()}%)...'
              : '${job.status}...';
        });
      }

      if (job.status == 'completed') {
        final resultRow = await (repo.db.select(
          repo.db.results,
        )..where((r) => r.id.equals(jobId))).getSingleOrNull();
        final path = resultRow?.path;
        if (path != null) {
          final resFile = files.resolve(path);
          if (await resFile.exists()) {
            final resBytes = await resFile.readAsBytes();
            if (mounted) {
              setState(() {
                _resultBytes = resBytes;
                _resultFile = resFile;
                _resultRow = resultRow;
                _showOriginal = false;
                _savedToGallery = false;
                _progress = 1.0;
                _progressText = 'Done';
              });
            }
            return;
          }
        }
      } else if (job.status == 'paused') {
        if (_pausing) continue;
        if (job.error?.isNotEmpty == true) throw Exception(job.error);
        return;
      } else if (job.status == 'failed' || job.status == 'lost') {
        throw Exception(
          job.error != null && job.error!.isNotEmpty
              ? job.error!
              : 'AI edit failed on server.',
        );
      }
    }
  }

  Future<void> _editResult() async {
    final res = _resultBytes;
    if (res == null || _busy) return;
    await _setPhoto(res);
  }

  Future<void> _saveCopy() async {
    final result = _resultRow;
    if (_resultFile == null || result == null || _savedToGallery) return;

    try {
      final saved = await saveResultToGallery(ref, result);
      if (mounted) {
        setState(() => _savedToGallery = saved);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              saved ? 'Saved a copy to gallery' : 'Could not save copy',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    }
  }

  Future<void> _pickPhoto() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final photo = await ref.read(photoPickerProvider).pickPhoto();
      if (!mounted || photo == null) return;
      _contextMediaId = null;
      _contextAssetId = null;
      await _setPhoto(photo);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openRestyle() {
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    final mediaId = _contextMediaId;
    router.push(
      mediaId == null ? Routes.restyle : '${Routes.restyle}?media=$mediaId',
      extra: mediaId == null ? _photoBytes : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n =
        Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        lookupAppLocalizations(const Locale('en'));
    final photo = _photoBytes;
    final decoded = _decodedPhoto;
    final result = _resultBytes;
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.studioPhotoEdit),
        actions: [
          if (result == null && photo != null)
            TextButton.icon(
              key: const Key('op-restyle'),
              onPressed: _busy ? null : _openRestyle,
              icon: const Icon(Icons.checkroom_outlined, size: 18),
              label: Text(l10n.studioRestyle),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_error != null)
              Container(
                color: Theme.of(context).colorScheme.errorContainer,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() => _error = null),
                    ),
                  ],
                ),
              ),

            // Canvas Area
            if (!keyboardVisible)
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (photo == null || decoded == null)
                      Center(
                        child: _busy
                            ? const TonalSkeleton.heroHeader()
                            : FilledButton.tonalIcon(
                                key: const Key('photo-edit-pick'),
                                onPressed: _pickPhoto,
                                icon: const Icon(Icons.photo_library_outlined),
                                label: Text(l10n.photoEditChoosePhoto),
                              ),
                      )
                    else if (result != null && _showOriginal)
                      Image.memory(photo, fit: BoxFit.contain, gaplessPlayback: true)
                    else if (result != null)
                      _BeforeAfterSplitView(
                        beforeBytes: photo,
                        afterBytes: result,
                        splitPosition: _splitPosition,
                        onChanged: (v) => setState(() => _splitPosition = v),
                      )
                    else
                      LayoutBuilder(
                        builder: (context, constraints) {
                          return _buildInteractiveCanvas(
                            constraints.maxWidth,
                            constraints.maxHeight,
                            decoded,
                          );
                        },
                      ),
                  ],
                ),
              ),

            if (_busy && _progressText.isNotEmpty)
              ListTile(
                title: Text(_progressText),
                subtitle: LinearProgressIndicator(value: _progress.clamp(0, 1)),
                trailing: _pendingJob == null
                    ? null
                    : TextButton(
                        onPressed: _pausing ? null : _pauseEdit,
                        child: Text(l10n.pause),
                      ),
              ),
            // Bottom Controls
            if (result != null)
              _buildResultControls()
            else
              Flexible(
                key: const ValueKey('photo-edit-controls'),
                flex: keyboardVisible ? 1 : 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * .70,
                  ),
                  child: SingleChildScrollView(
                    reverse: keyboardVisible,
                    child: _buildEditorControls(),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _requestRemoteMask({
    required String mode,
    required String progressLabel,
    required String emptyMessage,
    Offset? point,
    Rect? roi,
  }) async {
    final photo = _photoBytes;
    if (photo == null || _busy) return;
    final api = ref.read(mobileApiProvider);
    if (api == null) {
      setState(() => _error = 'PC GPU server is offline or not paired.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _progressText = progressLabel;
      _progress = 0.35;
    });

    try {
      final res = await api.photoEditMask(
        photo,
        mode: mode,
        point: point,
        roi: roi,
      );
      if (!mounted) return;
      if (!res.matched || res.coverage <= 0) {
        setState(() => _error = emptyMessage);
        return;
      }
      final codec = await ui.instantiateImageCodec(res.maskPngBytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      _selectionModel.addStroke(
        SelectionStroke(
          points: const [],
          radius: 0,
          maskPng: res.maskPngBytes,
          maskImage: frame.image,
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressText = '';
          _progress = 0.0;
        });
      }
    }
  }

  Future<void> _performPersonTap(Offset norm) => _requestRemoteMask(
    mode: 'person_tap',
    point: norm,
    progressLabel: 'Detecting person silhouette...',
    emptyMessage: 'No person found at that spot. Try Brush or Smart Tap.',
  );

  Future<void> _performWatermarkRoi(Rect roi) => _requestRemoteMask(
    mode: 'watermark_roi',
    roi: roi,
    progressLabel: 'Extracting watermark strokes...',
    emptyMessage:
        'No watermark strokes detected in that box. Try Brush or draw a tighter box.',
  );

  Future<void> _performWatermarkAuto() => _requestRemoteMask(
    mode: 'watermark_auto',
    progressLabel: 'Scanning corners & edges for watermarks...',
    emptyMessage:
        'No watermark detected automatically. Use Smart Box or Brush.',
  );

  void _performSmartSelect(Offset norm) {
    final thumb = _smartThumb;
    List<Rect> rects = [];
    if (thumb != null) {
      rects = SmartSelector.floodSelect(
        rgbaBytes: thumb.rgbaBytes,
        width: thumb.width,
        height: thumb.height,
        seedNorm: norm,
        tolerance: _smartTolerance,
      );
    }

    if (rects.isNotEmpty) {
      _selectionModel.addStroke(
        SelectionStroke(
          points: [norm],
          radius: _brushRadius,
          filledRects: rects,
          isEraser: false,
        ),
      );
    } else {
      _selectionModel.addStroke(
        SelectionStroke(
          points: [norm],
          radius: _brushRadius * 1.5,
          isEraser: false,
        ),
      );
    }
  }

  Widget _buildInteractiveCanvas(
    double viewWidth,
    double viewHeight,
    ui.Image image,
  ) {
    final imageAspect = image.width / image.height;
    final viewAspect = viewWidth / viewHeight;

    double drawW, drawH, offsetX, offsetY;
    if (viewAspect > imageAspect) {
      drawH = viewHeight;
      drawW = viewHeight * imageAspect;
      offsetX = (viewWidth - drawW) / 2;
      offsetY = 0;
    } else {
      drawW = viewWidth;
      drawH = viewWidth / imageAspect;
      offsetX = 0;
      offsetY = (viewHeight - drawH) / 2;
    }

    final fittedRect = Rect.fromLTWH(offsetX, offsetY, drawW, drawH);

    Offset? toNormalized(Offset screenPos) {
      final canvasX = (screenPos.dx - _offset.dx) / _scale;
      final canvasY = (screenPos.dy - _offset.dy) / _scale;
      if (!fittedRect.contains(Offset(canvasX, canvasY))) return null;
      final nx = ((canvasX - fittedRect.left) / fittedRect.width).clamp(
        0.0,
        1.0,
      );
      final ny = ((canvasY - fittedRect.top) / fittedRect.height).clamp(
        0.0,
        1.0,
      );
      return Offset(nx, ny);
    }

    return Stack(
      children: [
        GestureDetector(
          key: const Key('photo-edit-canvas'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            if (_isMasklessMode) return;
            final norm = toNormalized(details.localPosition);
            if (norm == null) return;
            if (_activeTool == SelectionTool.smartTap) {
              _performSmartSelect(norm);
            } else if (_activeTool == SelectionTool.personTap) {
              unawaited(_performPersonTap(norm));
            }
          },
          onScaleStart: (details) {
            _baseScale = _scale;
            _baseOffset = _offset;
            _focalStart = details.localFocalPoint;

            if (!_isMasklessMode && details.pointerCount == 1) {
              final norm = toNormalized(details.localFocalPoint);
              if (norm != null) {
                if (_activeTool == SelectionTool.brush ||
                    _activeTool == SelectionTool.eraser) {
                  setState(() => _activeStrokePoints = [norm]);
                } else if (_activeTool == SelectionTool.watermarkBox) {
                  setState(() {
                    _activeBoxStart = norm;
                    _activeBoxEnd = norm;
                  });
                }
              }
            }
          },
          onScaleUpdate: (details) {
            if (details.pointerCount >= 2 ||
                _activeTool == SelectionTool.move ||
                _isMasklessMode) {
              if (_activeStrokePoints.isNotEmpty || _activeBoxStart != null) {
                setState(() {
                  _activeStrokePoints = [];
                  _activeBoxStart = null;
                  _activeBoxEnd = null;
                });
              }
              final newScale = (_baseScale * details.scale).clamp(1.0, 8.0);
              final focal = details.localFocalPoint;
              Offset newOffset =
                  focal - (focal - _baseOffset) * (newScale / _baseScale);
              newOffset += (details.localFocalPoint - _focalStart);

              if (newScale <= 1.0) {
                newOffset = Offset.zero;
              }

              setState(() {
                _scale = newScale;
                _offset = newOffset;
              });
            } else if (details.pointerCount == 1) {
              final norm = toNormalized(details.localFocalPoint);
              if (norm != null) {
                if (_activeTool == SelectionTool.brush ||
                    _activeTool == SelectionTool.eraser) {
                  setState(
                    () => _activeStrokePoints = [..._activeStrokePoints, norm],
                  );
                } else if (_activeTool == SelectionTool.watermarkBox &&
                    _activeBoxStart != null) {
                  setState(() => _activeBoxEnd = norm);
                }
              }
            }
          },
          onScaleEnd: (details) {
            if (_activeStrokePoints.isNotEmpty) {
              _selectionModel.addStroke(
                SelectionStroke(
                  points: List.of(_activeStrokePoints),
                  radius: _brushRadius,
                  isEraser: _activeTool == SelectionTool.eraser,
                ),
              );
              setState(() => _activeStrokePoints = []);
            }
            if (_activeBoxStart != null && _activeBoxEnd != null) {
              final box = Rect.fromPoints(_activeBoxStart!, _activeBoxEnd!);
              setState(() {
                _activeBoxStart = null;
                _activeBoxEnd = null;
              });
              if (box.width >= 0.01 && box.height >= 0.01) {
                unawaited(_performWatermarkRoi(box));
              }
            }
            if (_scale <= 1.02) {
              setState(() {
                _scale = 1.0;
                _offset = Offset.zero;
              });
            }
          },
          child: CustomPaint(
            size: Size(viewWidth, viewHeight),
            painter: _CanvasPainter(
              image: image,
              fittedRect: fittedRect,
              scale: _scale,
              offset: _offset,
              model: _selectionModel,
              showSelection: !_isMasklessMode,
              activePoints: _activeStrokePoints,
              activeRadius: _brushRadius,
              isEraser: _activeTool == SelectionTool.eraser,
              activeBoxRect: _activeBoxRect,
            ),
          ),
        ),

        // Floating Reset Zoom Button when zoomed in
        if (_scale > 1.05 || _offset != Offset.zero)
          Positioned(
            top: 16,
            right: 16,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const Key('reset-zoom-button'),
                onTap: () {
                  setState(() {
                    _scale = 1.0;
                    _offset = Offset.zero;
                  });
                },
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.white24, width: 0.8),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.3),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.zoom_out_map,
                        size: 14,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${(_scale * 100).round()}% (1.0x)',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<PhotoEditModel> _availableModels(List<String>? advertised) => [
    for (final model in PhotoEditModel.values)
      if (advertised?.contains(model.id) ?? (model != PhotoEditModel.sdxlGguf))
        model,
  ];

  void _selectOperation(PhotoEditOperation next) {
    if (_operation == next) return;
    setState(() {
      _operation = next;
      _error = null;
      _activeStrokePoints = [];
      _activeBoxStart = null;
      _activeBoxEnd = null;
      if (next == PhotoEditOperation.watermark) {
        if (_activeTool != SelectionTool.eraser &&
            _activeTool != SelectionTool.move) {
          _activeTool = SelectionTool.watermarkBox;
        }
      } else if (next == PhotoEditOperation.remove) {
        if (_activeTool == SelectionTool.watermarkBox) {
          _activeTool = SelectionTool.brush;
        }
      } else if (next == PhotoEditOperation.replace) {
        if (_activeTool == SelectionTool.personTap ||
            _activeTool == SelectionTool.watermarkBox) {
          _activeTool = SelectionTool.brush;
        }
      }
    });
  }

  Widget _modeChip({
    required Key key,
    required String label,
    required PhotoEditOperation op,
  }) {
    return ChoiceChip(
      key: key,
      label: Text(label, style: const TextStyle(fontSize: 12)),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      visualDensity: VisualDensity.compact,
      selected: _operation == op,
      showCheckmark: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
      side: BorderSide.none,
      onSelected: (v) {
        if (v) _selectOperation(op);
      },
    );
  }

  Widget _buildEditorControls() {
    final theme = Theme.of(context);
    final l10n =
        Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        lookupAppLocalizations(const Locale('en'));
    final scheme = theme.colorScheme;
    final caps = studioCapabilities(ref.watch(serverStatusProvider).value);
    final models = _availableModels(caps?.photoEditModels);
    final canGuide =
        caps?.engines.photoEdit == true &&
        caps?.engines.photoEditReference == true;
    final isUpscale = _operation == PhotoEditOperation.upscale;
    final proRemoveReady = caps?.engines.photoEditProRemove == true;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.94),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.7),
                width: 0.8,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 20,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Operations Row (4 Modes: Remove | Watermark | Upscale | Replace)
              Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: scheme.outlineVariant, width: 0.8),
                ),
                padding: const EdgeInsets.all(3),
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    _modeChip(
                      key: const Key('op-remove'),
                      label: l10n.photoEditRemove,
                      op: PhotoEditOperation.remove,
                    ),
                    _modeChip(
                      key: const Key('op-watermark'),
                      label: 'Watermark',
                      op: PhotoEditOperation.watermark,
                    ),
                    _modeChip(
                      key: const Key('op-upscale'),
                      label: 'Upscale',
                      op: PhotoEditOperation.upscale,
                    ),
                    _modeChip(
                      key: const Key('op-replace'),
                      label: l10n.photoEditReplace,
                      op: PhotoEditOperation.replace,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              if (!isUpscale) ...[
                // Tools Row
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      if (_operation == PhotoEditOperation.remove) ...[
                        FilterChip(
                          key: const Key('tool-person-tap'),
                          avatar: const Icon(Icons.accessibility_new, size: 17),
                          label: const Text('Tap Person'),
                          selected: _activeTool == SelectionTool.personTap,
                          onSelected: _busy
                              ? null
                              : (_) => setState(
                                  () => _activeTool = SelectionTool.personTap,
                                ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (_operation == PhotoEditOperation.watermark) ...[
                        FilterChip(
                          key: const Key('tool-watermark-box'),
                          avatar: const Icon(Icons.crop_free, size: 17),
                          label: const Text('Smart Box'),
                          selected: _activeTool == SelectionTool.watermarkBox,
                          onSelected: _busy
                              ? null
                              : (_) => setState(
                                  () =>
                                      _activeTool = SelectionTool.watermarkBox,
                                ),
                        ),
                        const SizedBox(width: 6),
                        ActionChip(
                          key: const Key('watermark-auto-detect'),
                          avatar: const Icon(Icons.auto_awesome, size: 17),
                          label: const Text('Auto-Detect'),
                          onPressed: _busy ? null : _performWatermarkAuto,
                        ),
                        const SizedBox(width: 6),
                      ],
                      FilterChip(
                        key: const Key('tool-brush'),
                        avatar: const Icon(Icons.brush, size: 17),
                        label: const Text('Brush'),
                        selected: _activeTool == SelectionTool.brush,
                        onSelected: (_) =>
                            setState(() => _activeTool = SelectionTool.brush),
                      ),
                      const SizedBox(width: 6),
                      FilterChip(
                        key: const Key('tool-eraser'),
                        avatar: const Icon(Icons.auto_fix_normal, size: 17),
                        label: const Text('Eraser'),
                        selected: _activeTool == SelectionTool.eraser,
                        onSelected: (_) =>
                            setState(() => _activeTool = SelectionTool.eraser),
                      ),
                      if (_operation != PhotoEditOperation.watermark) ...[
                        const SizedBox(width: 6),
                        FilterChip(
                          key: const Key('tool-smart-tap'),
                          avatar: const Icon(Icons.touch_app, size: 17),
                          label: const Text('Smart Tap'),
                          selected: _activeTool == SelectionTool.smartTap,
                          onSelected: (_) => setState(
                            () => _activeTool = SelectionTool.smartTap,
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      FilterChip(
                        key: const Key('tool-move'),
                        avatar: const Icon(Icons.pan_tool_outlined, size: 17),
                        label: const Text('Move & Zoom'),
                        selected: _activeTool == SelectionTool.move,
                        onSelected: (_) =>
                            setState(() => _activeTool = SelectionTool.move),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Brush Size / Tolerance Slider + History Controls
                Row(
                  children: [
                    if (_activeTool == SelectionTool.smartTap) ...[
                      Icon(Icons.tune, size: 18, color: scheme.primary),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Tolerance / الحساسية: ${(_smartTolerance * 100).round()}%',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: scheme.primary,
                              ),
                            ),
                            SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6,
                                ),
                              ),
                              child: Slider(
                                key: const Key('smart-tolerance-slider'),
                                value: _smartTolerance,
                                min: 0.08,
                                max: 0.45,
                                divisions: 15,
                                onChanged: (v) =>
                                    setState(() => _smartTolerance = v),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else if (_activeTool == SelectionTool.personTap) ...[
                      Expanded(
                        child: Text(
                          'Tap any person on the photo to mask them.',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ] else if (_activeTool == SelectionTool.watermarkBox) ...[
                      Expanded(
                        child: Text(
                          'Drag a box around text or a logo to select its strokes.',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ] else if (_activeTool != SelectionTool.move) ...[
                      Icon(
                        Icons.line_weight,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 7,
                            ),
                          ),
                          child: Slider(
                            value: _brushRadius,
                            min: 0.008,
                            max: 0.12,
                            onChanged: (v) => setState(() => _brushRadius = v),
                          ),
                        ),
                      ),
                    ] else
                      Expanded(
                        child: Text(
                          'Pinch to zoom, drag to pan the image.',
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    IconButton.filledTonal(
                      key: const Key('edit-undo'),
                      icon: const Icon(Icons.undo, size: 18),
                      tooltip: 'Undo',
                      onPressed: _selectionModel.canUndo
                          ? _selectionModel.undo
                          : null,
                    ),
                    const SizedBox(width: 4),
                    IconButton.filledTonal(
                      key: const Key('edit-redo'),
                      icon: const Icon(Icons.redo, size: 18),
                      tooltip: 'Redo',
                      onPressed: _selectionModel.canRedo
                          ? _selectionModel.redo
                          : null,
                    ),
                    const SizedBox(width: 4),
                    IconButton.filledTonal(
                      key: const Key('edit-clear'),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      tooltip: 'Clear',
                      onPressed: _selectionModel.canUndo
                          ? _selectionModel.clear
                          : null,
                    ),
                  ],
                ),
              ],

              // Remove Quality Toggle
              if (_operation == PhotoEditOperation.remove) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: ChoiceChip(
                        key: const Key('remove-quality-clean'),
                        label: Center(
                          child: Text(
                            RemoveQuality.clean.displayName,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        selected: _removeQuality == RemoveQuality.clean,
                        showCheckmark: false,
                        onSelected: _busy
                            ? null
                            : (v) {
                                if (v) {
                                  setState(
                                    () => _removeQuality = RemoveQuality.clean,
                                  );
                                }
                              },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ChoiceChip(
                        key: const Key('remove-quality-pro'),
                        label: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                RemoveQuality.pro.displayName,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                            if (proRemoveReady) ...[
                              const SizedBox(width: 4),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: scheme.primary,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  'PRO',
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color: scheme.onPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        selected: _removeQuality == RemoveQuality.pro,
                        showCheckmark: false,
                        onSelected: _busy
                            ? null
                            : (v) {
                                if (v) {
                                  setState(
                                    () => _removeQuality = RemoveQuality.pro,
                                  );
                                }
                              },
                      ),
                    ),
                  ],
                ),
              ],

              // Upscale Controls (Clean Mask-Free UI)
              if (_operation == PhotoEditOperation.upscale) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Scale',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 8),
                        for (final factor in UpscaleFactor.values) ...[
                          ChoiceChip(
                            key: Key('upscale-factor-${factor.value}'),
                            label: Text(factor.displayName),
                            selected: _upscaleFactor == factor,
                            showCheckmark: false,
                            onSelected: _busy
                                ? null
                                : (v) {
                                    if (v) {
                                      setState(() => _upscaleFactor = factor);
                                    }
                                  },
                          ),
                          if (factor != UpscaleFactor.values.last)
                            const SizedBox(width: 6),
                        ],
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Style',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 8),
                        for (final preset in UpscalePreset.values) ...[
                          ChoiceChip(
                            key: Key('upscale-preset-${preset.id}'),
                            label: Text(preset.displayName),
                            selected: _upscalePreset == preset,
                            showCheckmark: false,
                            onSelected: _busy
                                ? null
                                : (v) {
                                    if (v) {
                                      setState(() => _upscalePreset = preset);
                                    }
                                  },
                          ),
                          if (preset != UpscalePreset.values.last)
                            const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      'Faces',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final level in FaceEnhanceLevel.values) ...[
                              ChoiceChip(
                                key: Key('face-enhance-${level.id}'),
                                label: Text(level.displayName),
                                selected: _faceEnhance == level,
                                showCheckmark: false,
                                onSelected: _busy
                                    ? null
                                    : (v) {
                                        if (v) {
                                          setState(() => _faceEnhance = level);
                                        }
                                      },
                              ),
                              if (level != FaceEnhanceLevel.values.last)
                                const SizedBox(width: 6),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (caps != null && !caps.engines.photoEditUpscale)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Install Real-ESRGAN models on the PC to run AI upscaling.',
                      style: TextStyle(fontSize: 11, color: scheme.error),
                    ),
                  ),
              ],

              // Prompt TextField if Replace
              if (_operation == PhotoEditOperation.replace) ...[
                const SizedBox(height: 8),
                if (caps?.engines.photoEditAutoBody == true ||
                    caps?.engines.photoEditBodyShape == true ||
                    _autoBody ||
                    _keepBodyShape)
                  Wrap(
                    spacing: 6,
                    children: [
                      if (caps?.engines.photoEditAutoBody == true || _autoBody)
                        FilterChip(
                          key: const Key('auto-clothing-selection'),
                          label: const Text('Auto-select clothing'),
                          selected: _autoBody,
                          onSelected: _busy
                              ? null
                              : (value) => setState(() => _autoBody = value),
                        ),
                      if (caps?.engines.photoEditBodyShape == true ||
                          _keepBodyShape)
                        FilterChip(
                          key: const Key('keep-body-outline'),
                          label: const Text('Keep body outline'),
                          selected: _keepBodyShape || _autoBody,
                          onSelected: _busy || _autoBody
                              ? null
                              : (value) =>
                                    setState(() => _keepBodyShape = value),
                        ),
                    ],
                  ),
                if (_autoBody && caps?.engines.photoEditClothingArea == true)
                  DropdownButton<String>(
                    key: const Key('source-clothing-area'),
                    isExpanded: true,
                    value: _clothingArea,
                    items: const [
                      DropdownMenuItem(
                        value: 'infer',
                        child: Text('منطقة اللبس من الوصف'),
                      ),
                      DropdownMenuItem(
                        value: 'upper',
                        child: Text('اللبس من فوق'),
                      ),
                      DropdownMenuItem(
                        value: 'lower',
                        child: Text('اللبس من تحت'),
                      ),
                      DropdownMenuItem(
                        value: 'outfit',
                        child: Text('الطقم كله'),
                      ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value != null) {
                              setState(() => _clothingArea = value);
                            }
                          },
                  ),
                if (canGuide || _guided)
                  Row(
                    spacing: 6,
                    children: [
                      ChoiceChip(
                        key: const Key('text-only-edit'),
                        label: const Text('Text only'),
                        selected: !_guided,
                        onSelected: _busy
                            ? null
                            : (_) => setState(() => _guided = false),
                      ),
                      ChoiceChip(
                        key: const Key('photo-guided-edit'),
                        label: const Text('Photo guide'),
                        selected: _guided,
                        onSelected: _busy || !canGuide
                            ? null
                            : (_) => setState(() => _guided = true),
                      ),
                    ],
                  ),
                if (_guided)
                  Wrap(
                    spacing: 6,
                    children: [
                      for (var index = 0; index < _references.length; index++)
                        InputChip(
                          label: Text('Photo ${index + 1}'),
                          avatar: CircleAvatar(
                            backgroundImage: MemoryImage(_references[index]),
                          ),
                          onDeleted: _busy
                              ? null
                              : () =>
                                    setState(() => _references.removeAt(index)),
                        ),
                      if (_references.length < _maxReferences) ...[
                        ActionChip(
                          key: const Key('reference-from-person'),
                          avatar: const Icon(Icons.person_search, size: 16),
                          label: const Text('From person'),
                          onPressed: _busy || !canGuide
                              ? null
                              : () => _addReference(fromPerson: true),
                        ),
                        ActionChip(
                          key: const Key('reference-from-gallery'),
                          avatar: const Icon(
                            Icons.photo_library_outlined,
                            size: 16,
                          ),
                          label: const Text('From gallery'),
                          onPressed: _busy || !canGuide
                              ? null
                              : () => _addReference(fromPerson: false),
                        ),
                      ],
                    ],
                  )
                else if (models.isNotEmpty)
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final width = max(
                        116.0,
                        (constraints.maxWidth - 4 * (models.length - 1)) /
                            models.length,
                      );
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          spacing: 4,
                          children: [
                            for (final model in models)
                              SizedBox(
                                width: width,
                                child: ChoiceChip(
                                  key: Key(
                                    'model-${model.id.replaceAll('_', '-')}',
                                  ),
                                  label: Text(
                                    model.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  selected: _selectedModel == model,
                                  showCheckmark: false,
                                  onSelected: _busy
                                      ? null
                                      : (selected) {
                                          if (selected) {
                                            setState(
                                              () => _selectedModel = model,
                                            );
                                          }
                                        },
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                if (!_guided && models.contains(_selectedModel))
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 2),
                    child: Text(
                      _selectedModel.description,
                      style: TextStyle(
                        fontSize: 10,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                TextField(
                  key: const Key('instruction-input'),
                  controller: _promptController,
                  decoration: InputDecoration(
                    labelText: _guided && !_autoBody
                        ? 'Optional description / وصف اختياري'
                        : 'Prompt / الوصف (عربي أو إنجليزي)',
                    hintText:
                        _autoBody &&
                            (_clothingArea == 'infer' ||
                                caps?.engines.photoEditClothingArea != true)
                        ? 'مثلاً حوّل اللبس اللي من تحت لشورت كحلي'
                        : 'اكتب الشكل المطلوب، مثلاً شورت كحلي للركبة',
                    prefixIcon: Icon(
                      Icons.auto_awesome,
                      size: 18,
                      color: scheme.primary,
                    ),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ActionChip(
                        avatar: const Text(
                          '👔',
                          style: TextStyle(fontSize: 13),
                        ),
                        label: const Text('بدلة كلاسيك كحلي'),
                        onPressed: () => setState(
                          () => _promptController.text = 'بدلة كلاسيك كحلي',
                        ),
                      ),
                      const SizedBox(width: 5),
                      ActionChip(
                        avatar: const Text(
                          '👗',
                          style: TextStyle(fontSize: 13),
                        ),
                        label: const Text('فستان سواريه أحمر'),
                        onPressed: () => setState(
                          () => _promptController.text = 'فستان سواريه أحمر',
                        ),
                      ),
                      const SizedBox(width: 5),
                      ActionChip(
                        avatar: const Text(
                          '🧥',
                          style: TextStyle(fontSize: 13),
                        ),
                        label: const Text('جاكيت جلد أسود'),
                        onPressed: () => setState(
                          () => _promptController.text = 'جاكيت جلد أسود',
                        ),
                      ),
                      const SizedBox(width: 5),
                      ActionChip(
                        avatar: const Text(
                          '👕',
                          style: TextStyle(fontSize: 13),
                        ),
                        label: const Text('قميص كاجوال أبيض'),
                        onPressed: () => setState(
                          () => _promptController.text = 'قميص كاجوال أبيض',
                        ),
                      ),
                      const SizedBox(width: 5),
                      ActionChip(
                        avatar: const Text('⌚', style: TextStyle(fontSize: 13)),
                        label: const Text('ساعة يد فخمة'),
                        onPressed: () => setState(
                          () => _promptController.text = 'ساعة يد فخمة',
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(
                      Icons.accessibility_new,
                      size: 16,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Change Strength / قوة التغيير: ${(_strength * 100).round()}%',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _strength >= 0.80 ? 'واضح وقوي' : 'طبيعي معتدل',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 6,
                    ),
                  ),
                  child: Slider(
                    key: const Key('strength-slider'),
                    value: _strength,
                    min: 0.60,
                    max: 1.0,
                    divisions: 8,
                    onChanged: (v) => setState(() => _strength = v),
                  ),
                ),
              ],

              const SizedBox(height: 10),

              // Generate Action Button
              FilledButton.icon(
                key: const Key('generate-button'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed:
                    (!_busy &&
                        (isUpscale ||
                            _usesAutoBody ||
                            _selectionModel.hasSelection))
                    ? _submit
                    : null,
                icon: const Icon(Icons.auto_fix_high, size: 20),
                label: Text(switch (_operation) {
                  PhotoEditOperation.remove => 'Remove Selection / مسح المحدد',
                  PhotoEditOperation.watermark =>
                    'Remove Watermark / إزالة العلامة المائية',
                  PhotoEditOperation.upscale =>
                    'Upscale ${_upscaleFactor.displayName} / تكبير الجودة',
                  PhotoEditOperation.replace =>
                    'Replace with Prompt / استبدال بالوصف',
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResultControls() {
    final scheme = Theme.of(context).colorScheme;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow.withValues(alpha: 0.94),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.7),
                width: 0.8,
              ),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('save-copy-button'),
                      onPressed: _busy ? null : _saveCopy,
                      icon: Icon(
                        _savedToGallery ? Icons.check : Icons.save_alt,
                        size: 18,
                      ),
                      label: Text(_savedToGallery ? 'Saved' : 'Save Copy'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('edit-result-button'),
                      onPressed: _busy ? null : _editResult,
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: const Text('Edit result'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('toggle-before-after'),
                      onPressed: () =>
                          setState(() => _showOriginal = !_showOriginal),
                      icon: Icon(
                        _showOriginal ? Icons.compare : Icons.visibility,
                        size: 18,
                      ),
                      label: Text(_showOriginal ? 'Split View' : 'Show Before'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      key: const Key('edit-again-button'),
                      onPressed: () {
                        setState(() {
                          _resultBytes = null;
                          _resultFile = null;
                          _resultRow = null;
                          _showOriginal = false;
                        });
                      },
                      icon: const Icon(Icons.edit, size: 18),
                      label: const Text('Edit original'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SplitClipper extends CustomClipper<Rect> {
  const _SplitClipper(this.fraction);

  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(_SplitClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

class _BeforeAfterSplitView extends StatelessWidget {
  const _BeforeAfterSplitView({
    required this.beforeBytes,
    required this.afterBytes,
    required this.splitPosition,
    required this.onChanged,
  });

  final Uint8List beforeBytes;
  final Uint8List afterBytes;
  final double splitPosition;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final pos = splitPosition.clamp(0.0, 1.0);
        final dividerX = width * pos;

        void updateFromLocalX(double dx) {
          if (width <= 0) return;
          onChanged((dx / width).clamp(0.0, 1.0));
        }

        return GestureDetector(
          key: const Key('before-after-slider'),
          behavior: HitTestBehavior.translucent,
          onTapDown: (details) => updateFromLocalX(details.localPosition.dx),
          onHorizontalDragUpdate: (details) =>
              updateFromLocalX(details.localPosition.dx),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(afterBytes, fit: BoxFit.contain, gaplessPlayback: true),
              ClipRect(
                clipper: _SplitClipper(pos),
                child: Image.memory(
                  beforeBytes,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                ),
              ),
              if (pos > 0.14)
                const Positioned(
                  top: 14,
                  left: 14,
                  child: _SplitLabel(text: 'Before'),
                ),
              if (pos < 0.86)
                const Positioned(
                  top: 14,
                  right: 14,
                  child: _SplitLabel(text: 'After'),
                ),
              Positioned(
                left: (dividerX - 1.5).clamp(0.0, max(0.0, width - 3.0)),
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    width: 3,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      boxShadow: [
                        BoxShadow(color: Colors.black54, blurRadius: 4),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: (dividerX - 18).clamp(0.0, max(0.0, width - 36.0)),
                top: (constraints.maxHeight / 2) - 18,
                child: Container(
                  key: const Key('before-after-handle'),
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: const [
                      BoxShadow(color: Colors.black45, blurRadius: 6),
                    ],
                  ),
                  child: const Icon(
                    Icons.compare_arrows,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SplitLabel extends StatelessWidget {
  const _SplitLabel({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white24, width: 0.8),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _CanvasPainter extends CustomPainter {
  _CanvasPainter({
    required this.image,
    required this.fittedRect,
    required this.scale,
    required this.offset,
    required this.model,
    required this.showSelection,
    required this.activePoints,
    required this.activeRadius,
    required this.isEraser,
    this.activeBoxRect,
  }) : super(repaint: model);

  final ui.Image image;
  final Rect fittedRect;
  final double scale;
  final Offset offset;
  final SelectionModel model;
  final bool showSelection;
  final List<Offset> activePoints;
  final double activeRadius;
  final bool isEraser;
  final Rect? activeBoxRect;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Rect.fromLTWH(0, 0, size.width, size.height));

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(scale, scale);

    // 1. Draw the photo inside fittedRect
    final src = Rect.fromLTWH(
      0,
      0,
      image.width.toDouble(),
      image.height.toDouble(),
    );
    canvas.drawImageRect(
      image,
      src,
      fittedRect,
      Paint()..filterQuality = FilterQuality.medium,
    );
    if (!showSelection) {
      canvas.restore();
      return;
    }

    // 2. Draw mask overlay (opaque inside saveLayer tinted at 0x77 alpha so overlaps stay uniform)
    canvas.saveLayer(null, Paint()..color = const Color(0x77FFFFFF));

    final maskPaint = Paint()
      ..color = const Color(0xFFA855F7)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final maskFill = Paint()
      ..color = const Color(0xFFA855F7)
      ..style = PaintingStyle.fill;

    final eraserPaint = Paint()
      ..blendMode = BlendMode.clear
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final eraserFill = Paint()
      ..blendMode = BlendMode.clear
      ..style = PaintingStyle.fill;

    final maskImageAddPaint = Paint()
      ..filterQuality = FilterQuality.none
      ..colorFilter = const ColorFilter.matrix(<double>[
        0, 0, 0, 0, 168,
        0, 0, 0, 0, 85,
        0, 0, 0, 0, 247,
        1, 0, 0, 0, 0,
      ]);

    final maskImageErasePaint = Paint()
      ..blendMode = BlendMode.dstOut
      ..filterQuality = FilterQuality.none
      ..colorFilter = const ColorFilter.matrix(<double>[
        0, 0, 0, 0, 0,
        0, 0, 0, 0, 0,
        0, 0, 0, 0, 0,
        1, 0, 0, 0, 0,
      ]);

    void drawStroke(List<Offset> points, double radius, bool eraser) {
      if (points.isEmpty) return;
      final pxRadius = radius * fittedRect.width;
      final p = eraser
          ? (eraserPaint..strokeWidth = pxRadius * 2)
          : (maskPaint..strokeWidth = pxRadius * 2);

      if (points.length == 1) {
        final pt = Offset(
          fittedRect.left + points[0].dx * fittedRect.width,
          fittedRect.top + points[0].dy * fittedRect.height,
        );
        canvas.drawCircle(pt, pxRadius, eraser ? eraserFill : maskFill);
      } else {
        final path = Path();
        final first = Offset(
          fittedRect.left + points[0].dx * fittedRect.width,
          fittedRect.top + points[0].dy * fittedRect.height,
        );
        path.moveTo(first.dx, first.dy);
        for (var i = 1; i < points.length; i++) {
          final pt = Offset(
            fittedRect.left + points[i].dx * fittedRect.width,
            fittedRect.top + points[i].dy * fittedRect.height,
          );
          path.lineTo(pt.dx, pt.dy);
        }
        canvas.drawPath(path, p);
      }
    }

    for (final stroke in model.strokes) {
      final maskImg = stroke.maskImage;
      if (maskImg != null) {
        final maskSrc = Rect.fromLTWH(
          0,
          0,
          maskImg.width.toDouble(),
          maskImg.height.toDouble(),
        );
        canvas.drawImageRect(
          maskImg,
          maskSrc,
          fittedRect,
          stroke.isEraser ? maskImageErasePaint : maskImageAddPaint,
        );
      }

      if (stroke.filledRects != null && stroke.filledRects!.isNotEmpty) {
        final p = stroke.isEraser ? eraserFill : maskFill;
        for (final r in stroke.filledRects!) {
          canvas.drawRect(
            Rect.fromLTRB(
              fittedRect.left + r.left * fittedRect.width,
              fittedRect.top + r.top * fittedRect.height,
              fittedRect.left + r.right * fittedRect.width,
              fittedRect.top + r.bottom * fittedRect.height,
            ),
            p,
          );
        }
      }

      if (stroke.points.isNotEmpty) {
        drawStroke(stroke.points, stroke.radius, stroke.isEraser);
      }
    }

    if (activePoints.isNotEmpty) {
      drawStroke(activePoints, activeRadius, isEraser);
      // Precision brush touch indicator circle
      final lastPt = Offset(
        fittedRect.left + activePoints.last.dx * fittedRect.width,
        fittedRect.top + activePoints.last.dy * fittedRect.height,
      );
      final ringPaint = Paint()
        ..color = isEraser
            ? Colors.redAccent.withValues(alpha: 0.85)
            : Colors.white.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0 / scale;
      canvas.drawCircle(lastPt, activeRadius * fittedRect.width, ringPaint);
    }

    canvas.restore(); // restore layer

    if (activeBoxRect != null) {
      final boxPx = Rect.fromLTRB(
        fittedRect.left + activeBoxRect!.left * fittedRect.width,
        fittedRect.top + activeBoxRect!.top * fittedRect.height,
        fittedRect.left + activeBoxRect!.right * fittedRect.width,
        fittedRect.top + activeBoxRect!.bottom * fittedRect.height,
      );
      canvas.drawRect(
        boxPx,
        Paint()
          ..color = const Color(0x2838BDF8)
          ..style = PaintingStyle.fill,
      );
      canvas.drawRect(
        boxPx,
        Paint()
          ..color = const Color(0xFF38BDF8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0 / scale,
      );
    }

    canvas.restore(); // restore translate and scale
  }

  @override
  bool shouldRepaint(covariant _CanvasPainter oldDelegate) {
    return oldDelegate.image != image ||
        oldDelegate.fittedRect != fittedRect ||
        oldDelegate.showSelection != showSelection ||
        oldDelegate.scale != scale ||
        oldDelegate.offset != offset ||
        oldDelegate.activePoints != activePoints ||
        oldDelegate.activeRadius != activeRadius ||
        oldDelegate.isEraser != isEraser ||
        oldDelegate.activeBoxRect != activeBoxRect;
  }
}
