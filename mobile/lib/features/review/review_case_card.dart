import 'package:flutter/material.dart';

import '../shared/crop_image.dart';

class ReviewCaseCard extends StatelessWidget {
  const ReviewCaseCard({
    super.key,
    required this.heading,
    this.evidence,
    this.actions,
  });

  final Widget heading;
  final Widget? evidence;
  final Widget? actions;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          heading,
          if (evidence case final evidence?) ...[
            const SizedBox(height: 8),
            evidence,
          ],
          if (actions case final actions?) ...[
            const SizedBox(height: 8),
            actions,
          ],
        ],
      ),
    ),
  );
}

class ReviewCaseActions extends StatelessWidget {
  const ReviewCaseActions({
    super.key,
    required this.primary,
    required this.secondary,
  });

  final Widget primary, secondary;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (constraints.maxWidth < 280 ||
          MediaQuery.textScalerOf(context).scale(12) > 17) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [primary, const SizedBox(height: 4), secondary],
        );
      }
      return Row(
        children: [
          Expanded(child: secondary),
          const SizedBox(width: 8),
          Expanded(child: primary),
        ],
      );
    },
  );
}

class ReviewEvidenceStrip extends StatelessWidget {
  const ReviewEvidenceStrip({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.label,
    this.reference,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final String? label;
  final Widget? reference;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (reference case final tile?) ...[
        SizedBox(width: 82, child: tile),
        const SizedBox(width: 12),
      ],
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (label case final label?) ...[
              Text(label, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
            ],
            SizedBox(
              height: 128,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: itemCount,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: itemBuilder,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class ReviewEvidenceTile extends StatelessWidget {
  const ReviewEvidenceTile({
    super.key,
    required this.title,
    required this.cropPath,
    this.subtitle,
    this.onTap,
    this.aspectRatio = 1,
    this.fit = BoxFit.cover,
    this.placeholder = Icons.face_outlined,
  });

  final String title;
  final String? cropPath, subtitle;
  final VoidCallback? onTap;
  final double aspectRatio;
  final BoxFit fit;
  final IconData placeholder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: aspectRatio,
              child: ColoredBox(
                color: theme.colorScheme.surfaceContainerHigh,
                child: CropImage(
                  path: cropPath,
                  fit: fit,
                  expandable: false,
                  cacheWidth: 320,
                  placeholderIcon: placeholder,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium,
                  ),
                  if (subtitle case final text?)
                    Text(
                      text,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ReviewCaseHeading extends StatelessWidget {
  const ReviewCaseHeading({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? leading, trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        if (leading case final leading?) ...[leading, const SizedBox(width: 8)],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleMedium),
              if (subtitle case final text?)
                Text(
                  text,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }
}
