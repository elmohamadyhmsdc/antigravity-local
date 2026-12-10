import 'package:flutter/material.dart';

import '../../domain/pose/pose_rules.dart';
import '../../l10n/app_localizations.dart';
import 'pose_visuals.dart';

/// Multi-select faceted filter bar grouped by pose dimension.
/// Keeps `Key('pose-chip-$tag')` on every tag FilterChip.
class PoseFilterBar extends StatefulWidget {
  const PoseFilterBar({
    super.key,
    required this.selectedTags,
    required this.tagCounts,
    required this.onToggleTag,
    required this.onClear,
    this.searchQuery = '',
    this.onSearchChanged,
    this.postureTags,
    this.extraLeadingChips = const [],
    this.hidePostureRow = false,
  });

  final Set<String> selectedTags;
  final Map<String, int> tagCounts;
  final ValueChanged<String> onToggleTag;
  final VoidCallback onClear;
  final String searchQuery;
  final ValueChanged<String>? onSearchChanged;
  final List<String>? postureTags;
  final List<Widget> extraLeadingChips;
  final bool hidePostureRow;

  @override
  State<PoseFilterBar> createState() => _PoseFilterBarState();
}

class _PoseFilterBarState extends State<PoseFilterBar> {
  late final TextEditingController _searchController = TextEditingController(
    text: widget.searchQuery,
  );

  @override
  void didUpdateWidget(covariant PoseFilterBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchQuery != _searchController.text) {
      _searchController.value = TextEditingValue(
        text: widget.searchQuery,
        selection: TextSelection.collapsed(offset: widget.searchQuery.length),
      );
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final defaultPosture = <String>[
      ...PoseTag.posture,
      for (final t in const [
        ...PoseTag.standingSub,
        ...PoseTag.sittingSub,
        ...PoseTag.lyingSub,
        ...PoseTag.lowBendingSub,
      ])
        if (!PoseTag.posture.contains(t)) t,
    ];

    final aiTags = const [...PoseTag.aiSurfaces, ...PoseTag.aiPostures];
    final hasAi = aiTags.any(
      (t) =>
          (widget.tagCounts[t] ?? 0) > 0 || widget.selectedTags.contains(t),
    );

    final sections = <(String title, List<String> tags)>[
      if (!widget.hidePostureRow)
        (l.poseDimensionPosture, widget.postureTags ?? defaultPosture),
      (l.poseDimensionOrientation, PoseTag.orientationDetailed),
      (l.poseDimensionLegs, PoseTag.legsDetailed),
      (l.poseDimensionArms, PoseTag.armsDetailed),
      (l.poseDimensionFraming, PoseTag.framingDetailed),
      if (hasAi) (l.poseDimensionAiContext, aiTags),
    ];

    final hasActiveFilters =
        widget.selectedTags.isNotEmpty || widget.searchQuery.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.onSearchChanged != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              key: const Key('pose-search-field'),
              controller: _searchController,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: l.poseSearchHint,
                isDense: true,
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        key: const Key('pose-search-clear'),
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _searchController.clear();
                          widget.onSearchChanged?.call('');
                        },
                      ),
              ),
              onChanged: widget.onSearchChanged,
            ),
          ),
        if (hasActiveFilters)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                for (final tag in widget.selectedTags)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 6),
                    child: InputChip(
                      key: Key('pose-active-chip-$tag'),
                      label: Text(poseLabel(l, tag)),
                      onDeleted: () => widget.onToggleTag(tag),
                    ),
                  ),
                TextButton.icon(
                  key: const Key('pose-clear-filters'),
                  onPressed: () {
                    _searchController.clear();
                    widget.onClear();
                  },
                  icon: const Icon(Icons.close, size: 16),
                  label: Text(l.poseClearFilters),
                ),
              ],
            ),
          ),
        if (widget.extraLeadingChips.isNotEmpty)
          _chipRow(widget.extraLeadingChips),
        for (final (title, tags) in sections)
          _buildDimensionSection(context, theme, l, title, tags),
      ],
    );
  }

  Widget _buildDimensionSection(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l,
    String title,
    List<String> tags,
  ) {
    final visible = [
      for (final tag in tags)
        if ((widget.tagCounts[tag] ?? 0) > 0 ||
            widget.selectedTags.contains(tag))
          tag,
    ];
    if (visible.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
          child: Text(
            title,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        _chipRow([
          for (final tag in visible)
            FilterChip(
              key: Key('pose-chip-$tag'),
              label: Text(
                '${poseLabel(l, tag)} · ${widget.tagCounts[tag] ?? 0}',
              ),
              selected: widget.selectedTags.contains(tag),
              onSelected: (_) => widget.onToggleTag(tag),
            ),
        ]),
      ],
    );
  }

  Widget _chipRow(List<Widget> children) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Row(
      children: [
        for (final child in children)
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: child,
          ),
      ],
    ),
  );
}
