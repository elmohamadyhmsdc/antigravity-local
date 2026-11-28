import 'package:flutter/material.dart';

typedef ReviewTabDestination = ({
  String id,
  String label,
  IconData icon,
  int? count,
});

/// All review destinations stay available at mobile widths and large text sizes.
class ReviewTabNavigation extends StatelessWidget {
  const ReviewTabNavigation({super.key, required this.tabs});

  final List<ReviewTabDestination> tabs;

  @override
  Widget build(BuildContext context) {
    final controller = DefaultTabController.of(context);
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns =
                constraints.maxWidth >= 344 &&
                    MediaQuery.textScalerOf(context).scale(12) <= 15
                ? tabs.length
                : 3;
            return ListenableBuilder(
              listenable: controller,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (
                    var start = 0;
                    start < tabs.length;
                    start += columns
                  ) ...[
                    if (start > 0) const SizedBox(height: 4),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (
                            var i = start;
                            i < tabs.length && i < start + columns;
                            i++
                          ) ...[
                            if (i > start) const SizedBox(width: 4),
                            Expanded(
                              child: _Destination(
                                key: Key('review-tab-${tabs[i].id}'),
                                destination: tabs[i],
                                selected: controller.index == i,
                                onTap: () {
                                  FocusScope.of(context).unfocus();
                                  controller.animateTo(
                                    i,
                                    duration:
                                        MediaQuery.disableAnimationsOf(context)
                                        ? Duration.zero
                                        : null,
                                  );
                                },
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Destination extends StatelessWidget {
  const _Destination({
    super.key,
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final ReviewTabDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = selected
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    final count = destination.count;
    return Semantics(
      selected: selected,
      label: count == null
          ? destination.label
          : '${destination.label} ($count)',
      child: Material(
        color: selected ? scheme.primaryContainer : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: ExcludeSemantics(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(destination.icon, size: 16, color: foreground),
                        if (count != null) ...[
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '$count',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: foreground,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      destination.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: foreground,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
