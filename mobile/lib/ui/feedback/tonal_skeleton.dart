import 'package:flutter/material.dart';

enum _SkeletonLayout { grid, avatars, list, hero }

/// A static tonal placeholder for the first local snapshot.
class TonalSkeleton extends StatelessWidget {
  const TonalSkeleton.grid({super.key, this.columns = 3, this.count = 12})
    : _layout = _SkeletonLayout.grid;

  const TonalSkeleton.avatarGrid({super.key, this.columns = 3, this.count = 9})
    : _layout = _SkeletonLayout.avatars;

  const TonalSkeleton.list({super.key, this.count = 5})
    : _layout = _SkeletonLayout.list,
      columns = 1;

  const TonalSkeleton.heroHeader({super.key})
    : _layout = _SkeletonLayout.hero,
      columns = 1,
      count = 1;

  final int columns;
  final int count;
  final _SkeletonLayout _layout;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    Widget tile({double? width, double? height, double radius = 12}) =>
        Container(
          width: width,
          height: height,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(radius),
          ),
        );

    return ExcludeSemantics(
      child: switch (_layout) {
        _SkeletonLayout.hero => Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              tile(width: 84, height: 84, radius: 20),
              const SizedBox(width: 16),
              Expanded(child: tile(height: 24)),
            ],
          ),
        ),
        _SkeletonLayout.list => ListView.separated(
          key: const PageStorageKey('tonal-list'),
          shrinkWrap: true,
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          itemCount: count,
          itemBuilder: (context, index) => tile(height: 46),
          separatorBuilder: (context, index) => const SizedBox(height: 8),
        ),
        _SkeletonLayout.grid || _SkeletonLayout.avatars => GridView.builder(
          key: const PageStorageKey('tonal-grid'),
          shrinkWrap: true,
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.all(_layout == _SkeletonLayout.avatars ? 16 : 0),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: _layout == _SkeletonLayout.avatars ? 8 : 2,
            mainAxisSpacing: _layout == _SkeletonLayout.avatars ? 8 : 2,
          ),
          itemCount: count,
          itemBuilder: (context, index) =>
              tile(radius: _layout == _SkeletonLayout.avatars ? 18 : 0),
        ),
      },
    );
  }
}
