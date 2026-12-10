import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../bodies/bodies_screen.dart';
import '../bodies/pose_family_screen.dart';
import '../marks/person_marks_screen.dart';
import '../shared/person_picker.dart';
import '../video_actions/video_actions_screen.dart';

/// E2 / P7 — ExploreCollectionScreen & ExploreCollectionView:
/// Unified collection view for any visual kind:
/// `all, poses, outfits, groupPoses, equipment, areas, marks, actions`.
class ExploreCollectionScreen extends StatelessWidget {
  const ExploreCollectionScreen({
    super.key,
    required this.kind,
    this.id,
    this.personId,
    this.similar,
    this.colours,
    this.tab,
    this.pose,
    this.poses = const {},
    this.family,
    this.color,
    this.group,
  });

  final String kind;
  final String? id;
  final int? personId;
  final int? similar;
  final int? colours;
  final int? tab;
  final String? pose;
  final Set<String> poses;
  final String? family;
  final String? color;
  final String? group;

  @override
  Widget build(BuildContext context) {
    return ExploreCollectionView(
      kind: kind,
      clusterId: id,
      personId: personId,
      similar: similar,
      colours: colours,
      initialTab: tab,
      pose: pose,
      poses: poses,
      family: family,
      color: color,
      group: group,
    );
  }
}

class ExploreCollectionView extends ConsumerStatefulWidget {
  const ExploreCollectionView({
    super.key,
    required this.kind,
    this.clusterId,
    this.personId,
    this.similar,
    this.colours,
    this.initialTab,
    this.pose,
    this.poses = const {},
    this.family,
    this.color,
    this.group,
  });

  final String kind;
  final String? clusterId;
  final int? personId;
  final int? similar;
  final int? colours;
  final int? initialTab;
  final String? pose;
  final Set<String> poses;
  final String? family;
  final String? color;
  final String? group;

  @override
  ConsumerState<ExploreCollectionView> createState() =>
      _ExploreCollectionViewState();
}

class _ExploreCollectionViewState extends ConsumerState<ExploreCollectionView> {
  int _kindToTab(String kind) {
    return switch (kind) {
      'poses' => 1,
      'outfits' => 2,
      'groupPoses' => 3,
      'equipment' => 4,
      'areas' => 5,
      _ => 0,
    };
  }

  @override
  Widget build(BuildContext context) {
    // Kinds that have specialized screens:
    if (widget.kind == 'actions') {
      return const VideoActionsScreen();
    }
    if (widget.kind == 'marks') {
      if (widget.personId != null) {
        return PersonMarksScreen(personId: widget.personId!);
      }
      return Scaffold(
        appBar: AppBar(title: const Text('Marks & Tattoos')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.draw_outlined, size: 48),
              const SizedBox(height: 12),
              const Text('Select a person to view marks'),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: () async {
                  final person = await pickPerson(
                    context,
                    allowNew: false,
                    kind: 'all',
                  );
                  if (person?.personId != null && context.mounted) {
                    context.push(
                      '${Routes.marks}?personId=${person!.personId}',
                    );
                  }
                },
                child: const Text('Pick Person'),
              ),
            ],
          ),
        ),
      );
    }

    if (widget.kind == 'poses' &&
        widget.family != null &&
        widget.pose == null &&
        widget.poses.isEmpty) {
      return PoseFamilyScreen(
        bucket: widget.family == 'unnamed' ? null : widget.family,
        unnamedOnly: widget.family == 'unnamed',
        personId: widget.personId,
      );
    }

    final tabIndex =
        widget.initialTab ??
        (widget.pose != null ||
                widget.poses.isNotEmpty ||
                widget.family != null ||
                widget.color != null ||
                widget.group != null
            ? 0
            : _kindToTab(widget.kind));

    return BodiesScreen(
      personId: widget.personId,
      initialTab: tabIndex,
      initialPose: widget.pose,
      initialPoses: widget.poses,
      initialFamily: widget.family,
      initialColor: widget.color,
      initialGroup: widget.group,
      initialSimilar: widget.similar,
      initialSimilarColours: widget.colours,
    );
  }
}
