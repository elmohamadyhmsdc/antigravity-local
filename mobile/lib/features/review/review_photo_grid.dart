import 'package:flutter/material.dart';

import '../../data/repositories/review_visual_repository.dart';
import '../../l10n/app_localizations.dart';
import '../shared/crop_image.dart';

typedef ReviewSelectionChanged =
    void Function(Iterable<(String, int)> keys, bool include);

/// A thumbnail index for the viewer. Selection belongs to detections, so photos
/// showing another occurrence of the same detection share a checkbox state.
class ReviewPhotoGrid extends StatefulWidget {
  const ReviewPhotoGrid({
    super.key,
    required this.items,
    required this.current,
    required this.selected,
    required this.onSelectionChanged,
  });

  final List<ReviewVisual> items;
  final int current;
  final Set<(String, int)> selected;
  final ReviewSelectionChanged? onSelectionChanged;

  @override
  State<ReviewPhotoGrid> createState() => _ReviewPhotoGridState();
}

class _ReviewPhotoGridState extends State<ReviewPhotoGrid> {
  late final _keys = {
    for (final item in widget.items) (item.target.kind, item.target.id),
  };
  late int _selectedHere = _keys.where(widget.selected.contains).length;

  void _selectAll(bool include) {
    widget.onSelectionChanged!(_keys, include);
    setState(() => _selectedHere = include ? _keys.length : 0);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final canSelect = widget.onSelectionChanged != null;
    return FractionallySizedBox(
      heightFactor: .88,
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l.reviewBrowsePhotos,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                  Text(
                    '${widget.items.length}',
                    style: theme.textTheme.labelLarge,
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            if (canSelect)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(l.selectedCount(_selectedHere)),
                    ),
                    TextButton(
                      key: const Key('review-grid-select-all'),
                      onPressed: _selectedHere == _keys.length
                          ? null
                          : () => _selectAll(true),
                      child: Text(l.reviewSelectVisible),
                    ),
                    TextButton(
                      key: const Key('review-grid-deselect-all'),
                      onPressed: _selectedHere == 0
                          ? null
                          : () => _selectAll(false),
                      child: Text(l.reviewDeselectVisible),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: GridView.builder(
                key: const Key('review-photo-grid'),
                padding: const EdgeInsets.all(12),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 140,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: widget.items.length,
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  final key = (item.target.kind, item.target.id);
                  return Material(
                    color: theme.colorScheme.surfaceContainerHigh,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: index == widget.current
                          ? BorderSide(
                              color: theme.colorScheme.primary,
                              width: 2,
                            )
                          : BorderSide.none,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        InkWell(
                          key: Key('review-grid-photo-$index'),
                          onTap: () => Navigator.pop(context, index),
                          child: CropImage(
                            path: item.cropPath,
                            cacheWidth: 240,
                            expandable: false,
                          ),
                        ),
                        if (canSelect)
                          PositionedDirectional(
                            top: 0,
                            end: 0,
                            child: Material(
                              color: theme.colorScheme.surfaceContainerLow,
                              borderRadius: BorderRadius.circular(8),
                              child: Checkbox(
                                key: Key('review-grid-select-$index'),
                                value: widget.selected.contains(key),
                                semanticLabel: item.target.kind == 'f'
                                    ? l.reviewIncludeFace
                                    : l.reviewIncludeBody,
                                onChanged: (include) {
                                  final checked = include!;
                                  widget.onSelectionChanged!([key], checked);
                                  setState(
                                    () => _selectedHere += checked ? 1 : -1,
                                  );
                                },
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
