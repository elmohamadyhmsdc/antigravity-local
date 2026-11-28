import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../shared/crop_image.dart';

/// Opening a photo and including it in a decision are separate controls.
class ReviewPhotoTile extends StatelessWidget {
  const ReviewPhotoTile({
    super.key,
    required this.photoKey,
    required this.selectionKey,
    required this.cropPath,
    required this.selected,
    required this.onOpen,
    required this.onSelect,
    this.caption,
  });
  final Key photoKey, selectionKey;
  final String? cropPath;
  final bool selected;
  final VoidCallback onOpen, onSelect;
  final String? caption;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 88,
    child: Column(
      children: [
        Expanded(
          child: InkWell(
            key: photoKey,
            onTap: onOpen,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: CropImage(
                    path: cropPath,
                    cacheWidth: 300,
                    expandable: false,
                  ),
                ),
                const Positioned(
                  right: 4,
                  bottom: 4,
                  child: Icon(
                    Icons.zoom_in,
                    color: Colors.white,
                    shadows: [Shadow(blurRadius: 4)],
                  ),
                ),
                if (caption case final label?)
                  PositionedDirectional(
                    top: 4,
                    start: 4,
                    end: 4,
                    child: Tooltip(
                      message: label,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .75),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: Text(
                            label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        SizedBox(
          height: 40,
          child: Checkbox(
            key: selectionKey,
            value: selected,
            semanticLabel: AppLocalizations.of(context).reviewIncludeFace,
            onChanged: (_) => onSelect(),
          ),
        ),
      ],
    ),
  );
}
