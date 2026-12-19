import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/media_queries.dart';
import '../../domain/curation/auto_dataset_curator.dart';
import '../../library_providers.dart';
import '../../ui/pickers/media_picker.dart';
import '../shared/image_preview.dart';
import '../shared/screen_layout.dart';

/// Maximum number of images accepted by the PC `build_dfm_faceset` endpoint.
const int kDfmMaxFacesetImages = 128;

/// User-reviewable selection of photos/faces for building a `.dfm` faceset.
class DfmFacesetSelection {
  const DfmFacesetSelection({
    this.candidates = const [],
    this.extraFiles = const [],
    this.customized = false,
  });

  final List<CurationCandidate> candidates;
  final List<File> extraFiles;
  final bool customized;

  int get totalCount => candidates.length + extraFiles.length;
  bool get isEmpty => candidates.isEmpty && extraFiles.isEmpty;
}

/// Full-screen reviewer for the auto-curated DFM training faces:
/// inspect selected thumbnails, remove unwanted ones (with Undo),
/// add more photos from the person's gallery or the whole library,
/// or reset back to the automatic selection.
class DfmFacesetReviewScreen extends ConsumerStatefulWidget {
  const DfmFacesetReviewScreen({
    super.key,
    required this.personId,
    required this.personName,
    required this.initialSelection,
    required this.autoPicked,
  });

  final int personId;
  final String personName;
  final DfmFacesetSelection initialSelection;
  final List<CurationCandidate> autoPicked;

  @override
  ConsumerState<DfmFacesetReviewScreen> createState() =>
      _DfmFacesetReviewScreenState();
}

class _DfmFacesetReviewScreenState
    extends ConsumerState<DfmFacesetReviewScreen> {
  late List<CurationCandidate> _candidates;
  late List<File> _extraFiles;
  late bool _customized;

  @override
  void initState() {
    super.initState();
    _candidates = List<CurationCandidate>.from(
      widget.initialSelection.candidates,
    );
    _extraFiles = List<File>.from(widget.initialSelection.extraFiles);
    _customized = widget.initialSelection.customized;
  }

  int get _totalCount => _candidates.length + _extraFiles.length;
  int get _remainingSlots => kDfmMaxFacesetImages - _totalCount;

  void _removeCandidate(int index) {
    final removed = _candidates[index];
    setState(() {
      _candidates.removeAt(index);
      _customized = true;
    });
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Photo removed from training set'),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          key: const Key('dfm-review-undo'),
          label: 'Undo',
          onPressed: () {
            if (!mounted) return;
            setState(() {
              final insertAt = index.clamp(0, _candidates.length);
              _candidates.insert(insertAt, removed);
            });
          },
        ),
      ),
    );
  }

  void _removeExtraFile(int index) {
    final removed = _extraFiles[index];
    setState(() {
      _extraFiles.removeAt(index);
      _customized = true;
    });
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Photo removed from training set'),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          key: const Key('dfm-review-undo'),
          label: 'Undo',
          onPressed: () {
            if (!mounted) return;
            setState(() {
              final insertAt = index.clamp(0, _extraFiles.length);
              _extraFiles.insert(insertAt, removed);
            });
          },
        ),
      ),
    );
  }

  Future<void> _addFromPerson() async {
    if (_remainingSlots <= 0) {
      _showLimitReached();
      return;
    }
    final existingAssetIds = _candidates.map((c) => c.assetId).toSet();
    final picked = await showModalBottomSheet<List<CurationCandidate>>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => FractionallySizedBox(
        heightFactor: 0.85,
        child: _DfmPersonPhotoPickerSheet(
          personId: widget.personId,
          personName: widget.personName,
          existingAssetIds: existingAssetIds,
          maxAdditional: _remainingSlots,
        ),
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    _appendCandidates(picked);
  }

  Future<void> _addFromAllGallery() async {
    if (_remainingSlots <= 0) {
      _showLimitReached();
      return;
    }
    final picked = await MediaPicker.pick(
      context,
      multiple: true,
      kind: 'photo',
      title: 'Add training photos',
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final now = DateTime.now().microsecondsSinceEpoch;
    final newCandidates = <CurationCandidate>[];
    for (var i = 0; i < picked.length; i++) {
      final asset = picked[i];
      if (asset.kind == 'video') continue;
      newCandidates.add(
        CurationCandidate(
          detectionId: now + i + (int.tryParse(asset.id) ?? 0),
          mediaId: int.tryParse(asset.id) ?? 0,
          assetId: asset.id,
          isVideo: false,
          category: CurationCategory.face,
          quality: 0.85,
        ),
      );
    }
    if (newCandidates.isEmpty) return;
    _appendCandidates(newCandidates);
  }

  void _appendCandidates(List<CurationCandidate> incoming) {
    final existingAssetIds = _candidates.map((c) => c.assetId).toSet();
    final added = <CurationCandidate>[];
    for (final c in incoming) {
      if (_candidates.length + _extraFiles.length + added.length >=
          kDfmMaxFacesetImages) {
        break;
      }
      if (existingAssetIds.add(c.assetId)) {
        added.add(c);
      }
    }
    if (added.isEmpty) return;
    setState(() {
      _candidates.addAll(added);
      _customized = true;
    });
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added.length == 1
              ? 'Added 1 photo'
              : 'Added ${added.length} photos',
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  void _showLimitReached() {
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Maximum of $kDfmMaxFacesetImages training photos reached.',
        ),
      ),
    );
  }

  void _resetToAutoPick() {
    setState(() {
      _candidates = List<CurationCandidate>.from(widget.autoPicked);
      _extraFiles = <File>[];
      _customized = false;
    });
  }

  void _saveAndClose() {
    Navigator.of(context).pop(
      DfmFacesetSelection(
        candidates: List<CurationCandidate>.unmodifiable(_candidates),
        extraFiles: List<File>.unmodifiable(_extraFiles),
        customized: _customized,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = _totalCount;

    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.personName} · Training data'),
        actions: [
          if (_customized)
            TextButton(
              key: const Key('dfm-review-reset'),
              onPressed: _resetToAutoPick,
              child: const Text('Reset'),
            ),
        ],
      ),
      bottomNavigationBar: StickyActionBar(
        child: FilledButton(
          key: const Key('dfm-review-done'),
          onPressed: total == 0 ? null : _saveAndClose,
          child: Text('Use $total ${total == 1 ? 'photo' : 'photos'}'),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$total / $kDfmMaxFacesetImages photos${_customized ? ' · Edited' : ' · Auto-picked'}',
                        key: const Key('dfm-review-count'),
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Remove any blurry or wrong photos, or add more clear angles of ${widget.personName}.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      key: const Key('dfm-review-add-person'),
                      onPressed: _addFromPerson,
                      icon: const Icon(Icons.person_add_alt_1_outlined),
                      label: const Text('Add from person'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('dfm-review-add-gallery'),
                      onPressed: _addFromAllGallery,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('All gallery'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: total == 0
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.photo_library_outlined,
                            size: 48,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'No training photos selected',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                            onPressed: _addFromPerson,
                            icon: const Icon(Icons.add_photo_alternate_outlined),
                            label: const Text('Add photos'),
                          ),
                        ],
                      ),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemCount: total,
                    itemBuilder: (context, index) {
                      if (index < _candidates.length) {
                        final candidate = _candidates[index];
                        return _DfmCandidateTile(
                          candidate: candidate,
                          onRemove: () => _removeCandidate(index),
                        );
                      }
                      final fileIndex = index - _candidates.length;
                      final file = _extraFiles[fileIndex];
                      return _DfmFileTile(
                        index: fileIndex,
                        file: file,
                        onRemove: () => _removeExtraFile(fileIndex),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _DfmCandidateTile extends StatelessWidget {
  const _DfmCandidateTile({
    required this.candidate,
    required this.onRemove,
  });

  final CurationCandidate candidate;
  final VoidCallback onRemove;

  String _formatTime(int? ms) {
    if (ms == null) return '';
    final seconds = (ms / 1000).floor();
    final mins = seconds ~/ 60;
    final rem = seconds % 60;
    return '$mins:${rem.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Stack(
        fit: StackFit.expand,
        children: [
          DfmAssetThumbnail(assetId: candidate.assetId),
          PositionedDirectional(
            top: 4,
            end: 4,
            child: Material(
              color: Colors.black.withValues(alpha: 0.65),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('dfm-review-remove-${candidate.detectionId}'),
                onTap: onRemove,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.close, size: 16, color: Colors.white),
                ),
              ),
            ),
          ),
          if (candidate.isVideo)
            PositionedDirectional(
              bottom: 4,
              start: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.75),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Video ${_formatTime(candidate.timestampMs)}'.trim(),
                  style: const TextStyle(color: Colors.white, fontSize: 10),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DfmFileTile extends StatelessWidget {
  const _DfmFileTile({
    required this.index,
    required this.file,
    required this.onRemove,
  });

  final int index;
  final File file;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PreviewImage.file(
            file,
            fit: BoxFit.cover,
            cacheWidth: 256,
            errorBuilder: (_, _, _) => const Center(
              child: Icon(Icons.broken_image_outlined),
            ),
          ),
          PositionedDirectional(
            top: 4,
            end: 4,
            child: Material(
              color: Colors.black.withValues(alpha: 0.65),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('dfm-review-remove-file-$index'),
                onTap: onRemove,
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.close, size: 16, color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Thumbnail widget backed by [thumbnailServiceProvider] for DFM training previews.
class DfmAssetThumbnail extends ConsumerWidget {
  const DfmAssetThumbnail({super.key, required this.assetId, this.size = 256});

  final String assetId;
  final int size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final thumbs = ref.watch(thumbnailServiceProvider);
    final cached = thumbs.getSync(assetId, size: size);
    if (cached != null) {
      return Image.memory(
        cached,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        cacheWidth: size,
        cacheHeight: size,
      );
    }

    return FutureBuilder<Uint8List?>(
      initialData: cached,
      future: thumbs.get(assetId, width: size, height: size),
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data != null) {
          return Image.memory(
            data,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            cacheWidth: size,
            cacheHeight: size,
          );
        }
        final theme = Theme.of(context);
        return Container(
          color: theme.colorScheme.surfaceContainerHighest,
          alignment: Alignment.center,
          child: Icon(
            Icons.face_rounded,
            size: 28,
            color: theme.colorScheme.primary.withValues(alpha: 0.5),
          ),
        );
      },
    );
  }
}

class _DfmPersonPhotoPickerSheet extends ConsumerStatefulWidget {
  const _DfmPersonPhotoPickerSheet({
    required this.personId,
    required this.personName,
    required this.existingAssetIds,
    required this.maxAdditional,
  });

  final int personId;
  final String personName;
  final Set<String> existingAssetIds;
  final int maxAdditional;

  @override
  ConsumerState<_DfmPersonPhotoPickerSheet> createState() =>
      _DfmPersonPhotoPickerSheetState();
}

class _DfmPersonPhotoPickerSheetState
    extends ConsumerState<_DfmPersonPhotoPickerSheet> {
  List<MediaListItem> _items = const [];
  final Set<int> _selectedMediaIds = <int>{};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadPersonPhotos();
  }

  Future<void> _loadPersonPhotos() async {
    try {
      final list = await ref
          .read(mediaQueriesProvider)
          .page(
            MediaFilter(personId: widget.personId, kind: 'photo'),
            offset: 0,
            limit: 200,
          );
      if (mounted) {
        setState(() {
          _items = list;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickFromAllGallery() async {
    final picked = await MediaPicker.pick(
      context,
      multiple: true,
      kind: 'photo',
      title: 'Add training photos',
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    final now = DateTime.now().microsecondsSinceEpoch;
    final candidates = <CurationCandidate>[];
    for (var i = 0; i < picked.length; i++) {
      final asset = picked[i];
      if (asset.kind == 'video') continue;
      candidates.add(
        CurationCandidate(
          detectionId: now + i + (int.tryParse(asset.id) ?? 0),
          mediaId: int.tryParse(asset.id) ?? 0,
          assetId: asset.id,
          isVideo: false,
          category: CurationCategory.face,
          quality: 0.85,
        ),
      );
    }
    Navigator.of(context).pop(candidates);
  }

  void _confirmSelection() {
    final now = DateTime.now().microsecondsSinceEpoch;
    final candidates = <CurationCandidate>[];
    for (final item in _items) {
      if (_selectedMediaIds.contains(item.id)) {
        candidates.add(
          CurationCandidate(
            detectionId: now + item.id,
            mediaId: item.id,
            assetId: item.assetId,
            isVideo: false,
            category: CurationCategory.face,
            quality: 0.85,
          ),
        );
      }
    }
    Navigator.of(context).pop(candidates);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      key: const Key('dfm-person-picker-sheet'),
      appBar: AppBar(
        title: Text('Add photos · ${widget.personName}'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          TextButton(
            key: const Key('dfm-picker-all-gallery'),
            onPressed: _pickFromAllGallery,
            child: const Text('All gallery'),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: FilledButton(
            key: const Key('dfm-picker-confirm'),
            onPressed: _selectedMediaIds.isEmpty ? null : _confirmSelection,
            child: Text(
              _selectedMediaIds.isEmpty
                  ? 'Select photos to add'
                  : 'Add ${_selectedMediaIds.length} ${_selectedMediaIds.length == 1 ? 'photo' : 'photos'}',
            ),
          ),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('No additional photos found for this person'),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Browse all gallery'),
                    onPressed: _pickFromAllGallery,
                  ),
                ],
              ),
            )
          : GridView.builder(
              padding: const EdgeInsets.all(12),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 6,
                mainAxisSpacing: 6,
              ),
              itemCount: _items.length,
              itemBuilder: (ctx, idx) {
                final item = _items[idx];
                final alreadyIncluded = widget.existingAssetIds.contains(
                  item.assetId,
                );
                final isSelected = _selectedMediaIds.contains(item.id);

                return GestureDetector(
                  key: Key('dfm-picker-item-${item.id}'),
                  onTap: alreadyIncluded
                      ? null
                      : () {
                          setState(() {
                            if (isSelected) {
                              _selectedMediaIds.remove(item.id);
                            } else if (_selectedMediaIds.length <
                                widget.maxAdditional) {
                              _selectedMediaIds.add(item.id);
                            }
                          });
                        },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: DfmAssetThumbnail(assetId: item.assetId),
                      ),
                      if (alreadyIncluded)
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: const Text(
                            'Included',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        )
                      else if (isSelected)
                        Container(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.35,
                            ),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: theme.colorScheme.primary,
                              width: 2.5,
                            ),
                          ),
                          alignment: Alignment.topRight,
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.check_circle,
                            color: theme.colorScheme.primary,
                            size: 20,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
