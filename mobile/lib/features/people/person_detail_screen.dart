import 'dart:async';

import '../../ui/selection/selection_collection.dart';
import '../../ui/feedback/tonal_skeleton.dart';
import '../../ui/selection/collection_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../data/repositories/media_queries.dart';
import '../../data/db/app_database.dart';
import '../../data/repositories/people_repository.dart';
import '../../data/repositories/review_questions.dart';
import '../../data/repositories/review_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../library/media_grid.dart';
import '../jobs/jobs_screen.dart' show jobStatusLabel, jobTypeLabel;
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../review/album_review_screen.dart';
import '../review/review_banner.dart';
import '../review/review_action_scope.dart';
import '../review/review_words.dart';
import '../shared/person_picker.dart';
import '../../domain/jobs/quick_reface_train.dart';
import '../settings/background_screen.dart';
import '../studio/studio_helpers.dart';
import 'face_grid.dart';
import 'action_sheet.dart';
import 'people_actions.dart';
import 'person_media_action_sheet.dart';
import 'training_export_dialog.dart';
import 'identity_groups_screen.dart';
import '../video_actions/video_actions_screen.dart';

void _retainFor(Ref ref, [Duration duration = const Duration(seconds: 30)]) {
  final cache = ref.keepAlive();
  Timer? expiry;
  ref.onCancel(() {
    expiry = Timer(duration, cache.close);
  });
  ref.onResume(() => expiry?.cancel());
  ref.onDispose(() => expiry?.cancel());
}

final personProvider = StreamProvider.autoDispose.family<PersonSummary?, int>((
  ref,
  id,
) {
  _retainFor(ref);
  return ref.watch(peopleRepositoryProvider).watchPerson(id);
});

final _profileMediaCountsProvider = StreamProvider.autoDispose
    .family<(int, int), int>((ref, id) {
      _retainFor(ref);
      final queries = ref.watch(mediaQueriesProvider);
      final changes = Stream<void>.multi((events) {
        final subscription = queries.changes().listen(
          events.add,
          onError: events.addError,
          onDone: events.close,
        );
        events.onCancel = subscription.cancel;
        events.add(null);
      });
      return changes.asyncMap((_) async {
        final counts = await Future.wait([
          queries.count(MediaFilter(personId: id, kind: 'photo')),
          queries.count(MediaFilter(personId: id, kind: 'video')),
        ]);
        return (counts[0], counts[1]);
      });
    });

final personBodiesProvider = StreamProvider.autoDispose
    .family<List<BodyItem>, int>((ref, id) {
      _retainFor(ref);
      return ref.watch(peopleRepositoryProvider).watchBodies(id);
    });

final personMatchesProvider = StreamProvider.autoDispose
    .family<List<ReviewMatchFace>, (int, String)>((ref, profile) {
      _retainFor(ref);
      final (id, kind) = profile;
      return ref
          .watch(reviewRepositoryByKindProvider(kind))
          .watchMatchesFor(id);
    });

final personBodyLinksProvider = StreamProvider.autoDispose
    .family<List<ReviewBodyLinkItem>, (int, String)>((ref, profile) {
      _retainFor(ref);
      final (id, kind) = profile;
      return ref
          .watch(reviewRepositoryByKindProvider(kind))
          .watchBodyLinksFor(id);
    });

final personDuplicatesProvider = StreamProvider.autoDispose
    .family<List<ReviewDuplicateItem>, (int, String)>((ref, profile) {
      _retainFor(ref);
      final (id, kind) = profile;
      return ref
          .watch(reviewRepositoryByKindProvider(kind))
          .watchDuplicatesFor(id);
    });

final _personMatchCountProvider = StreamProvider.autoDispose
    .family<int, (int, String)>((ref, profile) {
      _retainFor(ref);
      final (id, kind) = profile;
      return ref
          .watch(reviewRepositoryByKindProvider(kind))
          .watchMatchCountFor(id);
    });

final _albumReviewCountProvider = StreamProvider.autoDispose
    .family<int, (int, String)>((ref, album) async* {
      final (id, kind) = album;
      final repo = ref.watch(reviewRepositoryByKindProvider(kind));
      await WidgetsBinding.instance.endOfFrame;
      if (ref.mounted) yield* repo.watchAlbumCount(id);
    });

final reviewDuplicatesProvider = StreamProvider.autoDispose
    .family<List<ReviewDuplicateItem>, String>(
      (ref, kind) =>
          ref.watch(reviewRepositoryByKindProvider(kind)).watchDuplicates(),
    );

final reviewBodyLinksProvider = StreamProvider.autoDispose
    .family<List<ReviewBodyLinkItem>, String>(
      (ref, kind) =>
          ref.watch(reviewRepositoryByKindProvider(kind)).watchBodyLinks(),
    );

/// S08 - one person: faces, photos, bodies and what the PC suggests about them.
class PersonDetailScreen extends ConsumerWidget {
  const PersonDetailScreen({
    super.key,
    required this.personId,
    this.initialTab = 0,
    this.initialPerson,
  });

  final int personId;
  final int initialTab;
  final PersonSummary? initialPerson;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final person = ref.watch(personProvider(personId));
    final seed = initialPerson;
    final summary = person.isLoading && !person.hasValue && seed?.id == personId
        ? AsyncData<PersonSummary?>(seed)
        : person;
    return summary.when(
      loading: () =>
          Scaffold(appBar: AppBar(), body: const TonalSkeleton.heroHeader()),
      error: (e, _) => Scaffold(
        appBar: AppBar(),
        body: RetryState(
          onRetry: () => ref.invalidate(personProvider(personId)),
        ),
      ),
      data: (p) {
        if (p == null) {
          return Scaffold(
            appBar: AppBar(),
            body: EmptyState(
              icon: Icons.person_off_outlined,
              title: l10n.personGone,
            ),
          );
        }
        final theme = Theme.of(context);
        final name = personName(l10n, p);
        final mediaCounts = ref
            .watch(_profileMediaCountsProvider(personId))
            .value;
        final subtitle = switch (mediaCounts) {
          (final photos, final videos) => l10n.profileMediaCount(
            photos,
            videos,
          ),
          null => l10n.facesCount(p.faceCount),
        };
        return DefaultTabController(
          length: 2,
          initialIndex: initialTab == 3 ? 1 : 0,
          child: Scaffold(
            body: NestedScrollView(
              headerSliverBuilder: (context, innerScrolled) => [
                SliverAppBar(
                  leading: BackButton(
                    onPressed: () {
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go(Routes.people);
                      }
                    },
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            PersonAvatar(
                              cropPath: p.avatarCropPath,
                              radius: 42,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  InkWell(
                                    key: const Key('person-title'),
                                    onTap: () => _rename(context, ref, p),
                                    onLongPress: () => _menu(context, ref, p),
                                    child: Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            name,
                                            style:
                                                theme.textTheme.headlineMedium,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        const Icon(
                                          Icons.edit_outlined,
                                          size: 16,
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    subtitle,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                  ActionChip(
                                    key: const Key('person-identity-group'),
                                    avatar: const Icon(
                                      Icons.folder_outlined,
                                      size: 16,
                                    ),
                                    label: Text(
                                      p.groupName ?? l10n.identityGroupAssign,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    onPressed: () => assignIdentityGroup(
                                      context,
                                      ref,
                                      [p.id],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: _ProfileAction(
                                key: const Key('person-smart-collect'),
                                icon: Icons.person_search_outlined,
                                label: l10n.profileCollectMore,
                                onTap: () => context.push(
                                  '${Routes.people}/${p.id}/collect',
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _ProfileAction(
                                key: const Key('person-use-studio'),
                                icon: Icons.auto_awesome_outlined,
                                label: l10n.profileCreateAi,
                                onTap: () => _create(context, ref, p, l10n),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: _ProfileAction(
                                key: const Key('person-menu'),
                                icon: Icons.more_horiz,
                                label: l10n.profileMore,
                                onTap: () => _menu(context, ref, p),
                              ),
                            ),
                          ],
                        ),
                        _AlbumReviewBanner(person: p),
                      ],
                    ),
                  ),
                ),
                SliverAppBar(
                  pinned: true,
                  toolbarHeight: 0,
                  automaticallyImplyLeading: false,
                  bottom: TabBar(
                    tabs: [
                      Tab(
                        key: const Key('tab-photos'),
                        text: l10n.profileMedia,
                      ),
                      Tab(text: l10n.profileIdentityModels),
                    ],
                  ),
                ),
              ],
              body: TabBarView(
                children: [
                  _ProfileMedia(person: p, initialTab: initialTab),
                  ListView(
                    key: const Key('profile-identity'),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    children: [
                      _ProfileSection(
                        key: const Key('tab-suggestions'),
                        title: l10n.tabSuggestions,
                        children: [_SuggestionsTab(person: p)],
                      ),
                      _ProfileSection(
                        title: l10n.profileIdentityTools,
                        children: [
                          ListTile(
                            key: const Key('person-identity-purity'),
                            leading: const Icon(
                              Icons.cleaning_services_outlined,
                            ),
                            title: Text(l10n.puritySplitTitle),
                            onTap: () => context.push(
                              '${Routes.people}/$personId/purity',
                            ),
                          ),
                          Builder(
                            builder: (context) {
                              final fp = ref
                                  .watch(personFingerprintProvider(personId))
                                  .value;
                              return ListTile(
                                key: const Key('person-identity-fingerprint'),
                                leading: Icon(
                                  fp != null
                                      ? Icons.verified_outlined
                                      : Icons.fingerprint,
                                ),
                                title: Text(l10n.fingerprintTitle),
                                subtitle: Text(
                                  fp != null
                                      ? l10n.fingerprintActiveSubtitle(
                                          fp.confirmedFaceCount,
                                          fp.bodyCount,
                                          fp.poseCount,
                                        )
                                      : l10n.fingerprintEntrySubtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: () => context.push(
                                  '${Routes.people}/$personId/fingerprint',
                                ),
                              );
                            },
                          ),
                          ListTile(
                            leading: const Icon(Icons.draw_outlined),
                            title: Text(l10n.marksTitle),
                            onTap: () => context.push(
                              '${Routes.marks}?personId=$personId',
                            ),
                          ),
                          ListTile(
                            leading: const Icon(
                              Icons.motion_photos_on_outlined,
                            ),
                            title: Text(l10n.profileActivities),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    VideoActionsScreen(personId: personId),
                              ),
                            ),
                          ),
                          ExpansionTile(
                            key: const PageStorageKey(
                              'profile-saved-identities',
                            ),
                            title: Text(l10n.profileSavedIdentities),
                            children: [
                              _SavedIdentities(
                                personId: personId,
                                allowStudio: p.kind == 'person',
                              ),
                            ],
                          ),
                        ],
                      ),
                      if (p.kind == 'person') ...[
                        _ProfileSection(
                          title: l10n.profileAiModels,
                          children: [
                            _PersonModels(
                              personId: personId,
                              avatarPath: p.avatarCropPath,
                            ),
                            for (final model
                                in ref.watch(dfmModelsProvider).value ??
                                    const [])
                              if (model.personId == personId)
                                ListTile(
                                  leading: const Icon(Icons.movie_outlined),
                                  title: Text(model.name),
                                  subtitle: Text(l10n.profileVideoModel),
                                  onTap: () => context.push(
                                    '${Routes.studioReface}?person=$personId&dfm=${Uri.encodeQueryComponent(model.id)}',
                                  ),
                                ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                              child: FilledButton.icon(
                                key: const Key('person-quick-train-reface'),
                                onPressed: () =>
                                    _quickTrainReface(context, ref, p, l10n),
                                icon: const Icon(Icons.bolt_rounded),
                                label: const Text('Train Reface model (1 tap)'),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                              child: FilledButton.tonalIcon(
                                onPressed: () => _create(context, ref, p, l10n),
                                icon: const Icon(Icons.auto_awesome_outlined),
                                label: Text(l10n.profileCreateAi),
                              ),
                            ),
                          ],
                        ),
                        _ProfileSection(
                          title: l10n.profileSmartFolder,
                          children: [
                            ListTile(
                              key: const Key('person-smart-folder-move'),
                              leading: const Icon(
                                Icons.drive_file_move_outlined,
                              ),
                              title: Text(l10n.smartCollectMoveToFolder),
                              subtitle: Text(
                                [
                                  (ref.watch(organizeRootProvider).value ??
                                          'Your Gallery')
                                      .replaceFirst(RegExp(r'/+$'), ''),
                                  ?p.groupName,
                                  name,
                                ].join('/'),
                              ),
                              onTap: () =>
                                  openMoveToFolderForPerson(context, ref, p),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _quickTrainReface(
    BuildContext context,
    WidgetRef ref,
    PersonSummary person,
    AppLocalizations l10n,
  ) async {
    final caps = studioCapabilities(ref.read(serverStatusProvider).value);
    if (caps == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Connect to your PC first to train a Reface model.'),
        ),
      );
      return;
    }
    final canDfm = caps.engines.dfmTrain;
    final canLora =
        caps.engines.loraTrain &&
        QuickRefaceTrainService.pickFaceLoraBaseCheckpoint(caps) != null;
    if (!canDfm && !canLora) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Neither DFM nor Face LoRA training is available on this PC.',
          ),
        ),
      );
      return;
    }

    String? mode;
    if (canDfm && canLora) {
      mode = await showPeopleActionSheet(
        context,
        title: 'Train Reface model',
        subtitle: personName(l10n, person),
        cropPath: person.avatarCropPath,
        actions: const [
          PeopleMenuAction(
            'both',
            Icons.bolt_rounded,
            label: 'Train Photo + Video models (1 tap)',
          ),
          PeopleMenuAction(
            'dfm',
            Icons.movie_outlined,
            label: 'Video model (.dfm) only',
          ),
          PeopleMenuAction(
            'lora',
            Icons.face_outlined,
            label: 'Photo model (Face LoRA) only',
          ),
        ],
      );
      if (mode == null || !context.mounted) return;
    } else {
      mode = canDfm ? 'dfm' : 'lora';
    }

    await prepareBackgroundForWork(context, ref);
    if (!context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Preparing photos & queuing automatic training…'),
        duration: Duration(seconds: 2),
      ),
    );

    final service = QuickRefaceTrainService(ref);
    final displayName = personName(l10n, person);
    String? dfmJobId;
    String? loraJobId;
    final errors = <String>[];

    if (mode == 'both' || mode == 'dfm') {
      try {
        final res = await service.buildAndTrainDfm(
          caps: caps,
          personId: person.id,
          personName: displayName,
        );
        dfmJobId = res.jobId;
      } catch (e) {
        errors.add('Video model: $e');
      }
    }
    if (mode == 'both' || mode == 'lora') {
      try {
        loraJobId = await service.buildAndTrainFaceLora(
          caps: caps,
          personId: person.id,
          personName: displayName,
        );
      } catch (e) {
        errors.add('Photo model: $e');
      }
    }

    if (!context.mounted) return;
    final primaryJobId = dfmJobId ?? loraJobId;
    if (primaryJobId == null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            errors.isEmpty
                ? 'Could not start training.'
                : errors.join('\n'),
          ),
        ),
      );
      return;
    }

    final startedLabel = dfmJobId != null && loraJobId != null
        ? 'Photo & Video Reface model training queued automatically.'
        : dfmJobId != null
        ? 'Video model (.dfm) build & training queued automatically.'
        : 'Photo model (Face LoRA) build & training queued automatically.';
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          errors.isEmpty ? startedLabel : '$startedLabel (${errors.join("; ")})',
        ),
        action: SnackBarAction(
          label: 'Activity',
          onPressed: () => context.push('${Routes.jobs}/$primaryJobId'),
        ),
      ),
    );
  }

  Future<void> _create(
    BuildContext context,
    WidgetRef ref,
    PersonSummary person,
    AppLocalizations l10n,
  ) async {
    final id = person.id;
    final selected = await showPeopleActionSheet(
      context,
      title: l10n.profileCreateAi,
      subtitle: personName(l10n, person),
      cropPath: person.avatarCropPath,
      actions: [
        if (person.kind == 'person')
          const PeopleMenuAction(
            'quickTrain',
            Icons.bolt_rounded,
            label: 'Train Reface model (1 tap)',
          ),
        PeopleMenuAction(
          'swap',
          Icons.face_retouching_natural,
          label: l10n.profileSwap,
        ),
        if (person.kind == 'person') ...[
          PeopleMenuAction(
            'face',
            Icons.face_outlined,
            label: l10n.profileTrainFace,
          ),
          PeopleMenuAction(
            'full',
            Icons.accessibility_new,
            label: l10n.profileTrainBody,
          ),
          PeopleMenuAction(
            'video',
            Icons.movie_outlined,
            label: l10n.profileVideoModel,
          ),
          PeopleMenuAction(
            'generate',
            Icons.auto_awesome,
            label: l10n.loraGenerate,
          ),
        ],
      ],
    );
    if (!context.mounted || selected == null) return;
    if (selected == 'quickTrain') {
      await _quickTrainReface(context, ref, person, l10n);
      return;
    }
    final base =
        '${Routes.studioDatasetsNew}?person=$id&name=${Uri.encodeQueryComponent(personName(l10n, person))}';
    final location = switch (selected) {
      'swap' => '${Routes.reface}?person=$id',
      'face' => '$base&mode=face_only',
      'full' => base,
      'video' => '${Routes.studioRefaceTrainDfm}?personId=$id',
      _ => Routes.studioGenerate,
    };
    context.push(location);
  }

  Future<void> _menu(
    BuildContext context,
    WidgetRef ref,
    PersonSummary p,
  ) async {
    final l = AppLocalizations.of(context);
    final actions = personMenuActions([p]);
    final action = await showPeopleActionSheet(
      context,
      primaryActionIds: const ['fingerprint', 'rescan', 'moveFolder', 'purity'],
      title: personName(l, p),
      cropPath: p.avatarCropPath,
      subtitle: l.facesCount(p.faceCount),
      actions: [
        for (final id in ['rename', 'add', 'cover', 'merge', 'suggestions'])
          actions.firstWhere((a) => a.id == id),
        for (final a in actions)
          if (!{
            'select',
            'open',
            'rename',
            'add',
            'cover',
            'merge',
            'suggestions',
            'deletePerson',
            'rescan',
          }.contains(a.id))
            a,
        const PeopleMenuAction(
          'activities',
          Icons.motion_photos_on_outlined,
          label: 'Activities in media',
        ),
        PeopleMenuAction(
          'fingerprint',
          Icons.fingerprint,
          key: const Key('person-fingerprint'),
          label: l.fingerprintTitle,
        ),
        PeopleMenuAction(
          'rescan',
          Icons.refresh,
          key: const Key('person-rescan'),
          label: l.identityRescanTitle,
        ),
        if (p.kind == 'person')
          PeopleMenuAction(
            'moveFolder',
            Icons.drive_file_move_outlined,
            key: const Key('person-move-to-folder'),
            label: l.smartCollectMoveToFolder,
          ),
        PeopleMenuAction(
          'collect',
          Icons.auto_awesome_outlined,
          label: l.smartCollectTitle,
        ),
        PeopleMenuAction(
          'purity',
          Icons.cleaning_services_outlined,
          key: const Key('person-purity-split'),
          label: l.puritySplitTitle,
        ),
        PeopleMenuAction('marks', Icons.draw_outlined, label: l.marksTitle),
        PeopleMenuAction(
          'bodies',
          Icons.accessibility_new,
          label: l.bodiesTitle,
        ),
        if (p.kind == 'person')
          PeopleMenuAction(
            'curateLora',
            Icons.auto_awesome,
            label: 'Prepare model training',
          ),
        if (p.kind == 'person')
          PeopleMenuAction(
            'trainDfm',
            Icons.smart_display_outlined,
            label: l.dfmTrainVideoModelAction,
          ),
        // the export reads the person's own faces and bodies: it works the same for a drawn character
        PeopleMenuAction(
          'exportTraining',
          Icons.model_training,
          label: l.exportTrainingTitle,
        ),
        PeopleMenuAction(
          'delete',
          Icons.delete_outline,
          label: l.deletePerson,
          destructive: true,
        ),
      ],
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case 'activities':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => VideoActionsScreen(personId: personId),
          ),
        );
      case 'fingerprint':
        context.push('${Routes.people}/$personId/fingerprint');
      case 'rescan':
        await rescanIdentity(context, ref, p);
      case 'moveFolder':
        await openMoveToFolderForPerson(context, ref, p);
      case 'collect':
        context.push('${Routes.people}/$personId/collect');
      case 'purity':
        context.push('${Routes.people}/$personId/purity');
      case 'curateLora':
        context.push(
          '${Routes.studioCuration}/$personId?name=${Uri.encodeComponent(personName(l, p))}',
        );
      case 'trainDfm':
        context.push('${Routes.studioRefaceTrainDfm}?personId=$personId');
      case 'rename':
        await _rename(context, ref, p);
      case 'merge':
        await _merge(context, ref, p);
      case 'delete':
        await _delete(context, ref, p);
      case 'marks':
        context.push('${Routes.marks}?personId=$personId');
      case 'bodies':
        context.push('${Routes.bodies}?personId=$personId');
      case 'exportTraining':
        await showTrainingExportDialog(
          context,
          person: p,
          personName: personName(l, p),
        );
      default:
        await runPersonAction(context, ref, [p], action);
    }
  }

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    PersonSummary p,
  ) async {
    final l10n = AppLocalizations.of(context);
    var draft = p.isNamed ? (p.name ?? '') : '';
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.rename),
        content: TextFormField(
          key: const Key('rename-field'),
          initialValue: draft,
          onChanged: (value) => draft = value,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(labelText: l10n.personNameLabel),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const Key('rename-save'),
            onPressed: () => Navigator.pop(context, draft),
            child: Text(l10n.save),
          ),
        ],
      ),
    );
    if (name != null) {
      await ref.read(peopleRepositoryProvider).renamePerson(p.id, name);
    }
  }

  Future<void> _merge(
    BuildContext context,
    WidgetRef ref,
    PersonSummary p,
  ) async {
    final l10n = AppLocalizations.of(context);
    final choice = await pickPerson(
      context,
      excludePersonId: p.id,
      allowNew: false,
      title: l10n.mergeWith,
      kind: p.kind,
    );
    if (choice?.personId != null && context.mounted) {
      context.push('${Routes.merge}/${p.id}/${choice!.personId}');
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    PersonSummary p,
  ) async {
    final l10n = AppLocalizations.of(context);
    final ok = await confirm(
      context,
      title: l10n.deletePersonTitle(personName(l10n, p)),
      body: l10n.deletePersonBody(p.faceCount),
      confirmLabel: l10n.delete,
      cancelLabel: l10n.cancel,
      destructive: true,
    );
    if (!ok) return;
    await ref.read(peopleRepositoryProvider).deletePerson(p.id);
    if (context.mounted) {
      leave(context, p.kind == 'character' ? Routes.characters : Routes.people);
    }
  }
}

class _BodiesTab extends ConsumerWidget {
  const _BodiesTab({required this.personId, required this.kind});

  final int personId;
  final String kind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final bodies = ref.watch(personBodiesProvider(personId));
    return bodies.when(
      loading: () => const TonalSkeleton.list(count: 2),
      error: (_, _) => RetryState(
        onRetry: () => ref.invalidate(personBodiesProvider(personId)),
      ),
      data: (items) {
        if (items.isEmpty) {
          return EmptyState(
            icon: Icons.accessibility_new,
            title: l10n.noBodiesTitle,
            body: l10n.noBodiesBody,
          );
        }
        return SelectionCollection<BodyItem>(
          name: 'person-bodies',
          items: items,
          idOf: (b) => b.id,
          actions: (_) => mapCollectionActions<BodyItem, int>(
            bodyCollectionActions(ref, personId: personId),
            (b) => b.id,
          ),
          builder: (context, selection) => GridView.builder(
            key: const Key('body-grid'),
            padding: const EdgeInsets.all(4),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 130,
              childAspectRatio: 0.62,
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
            ),
            itemCount: items.length,
            itemBuilder: (context, i) {
              final b = items[i];
              return selection.tile(
                b,
                child: GestureDetector(
                  key: Key('body-${b.id}'),
                  onTap: () {
                    if (b.mediaId != null) {
                      context.push(
                        '${Routes.media}/${b.mediaId}?personId=$personId',
                      );
                    }
                  },
                  onLongPress: () =>
                      _bodyMenu(context, ref, b, () => selection.start(b)),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CropImage(
                          path: b.cropPath,
                          cacheWidth: 300,
                          placeholderIcon: Icons.accessibility_new,
                        ),
                        if (b.linkMethod != null)
                          Positioned(
                            left: 4,
                            bottom: 4,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                child: Text(
                                  b.linkMethod == 'manual'
                                      ? l10n.linkManual
                                      : l10n.linkOutfit,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _bodyMenu(
    BuildContext context,
    WidgetRef ref,
    BodyItem b,
    VoidCallback onSelectMultiple,
  ) async {
    final l10n = AppLocalizations.of(context);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('body-select-multiple'),
              leading: const Icon(Icons.checklist),
              title: Text(l10n.peopleAction('selection')),
              onTap: () => Navigator.pop(context, 'select'),
            ),
            ListTile(
              key: const Key('body-not-this-person'),
              leading: const Icon(Icons.person_off_outlined),
              title: Text(l10n.notThisPerson),
              onTap: () => Navigator.pop(context, 'reject'),
            ),
            ListTile(
              key: const Key('body-kind'),
              leading: const Icon(Icons.swap_horiz),
              title: Text(
                kind == 'person' ? l10n.boxIsCharacter : l10n.boxIsPerson,
              ),
              onTap: () => Navigator.pop(context, 'kind'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    if (action == 'select') {
      onSelectMultiple();
      return;
    }
    if (action == 'reject') {
      await ref
          .read(peopleRepositoryProvider)
          .rejectBody(b.id, personId: personId);
    } else if (action == 'kind') {
      await moveToOtherKind(context, ref, fromKind: kind, bodyIds: [b.id]);
    }
  }
}

class _SuggestionsTab extends ConsumerWidget {
  const _SuggestionsTab({required this.person});

  final PersonSummary person;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final p = person;
    final profile = (p.id, p.kind);
    final matchState = ref.watch(_personMatchCountProvider(profile));
    final duplicateState = ref.watch(personDuplicatesProvider(profile));
    final bodyState = ref.watch(personBodyLinksProvider(profile));
    final states = [matchState, duplicateState, bodyState];
    final loading = states.any((state) => state.isLoading && !state.hasValue);
    final failed = states.any((state) => state.hasError && !state.isLoading);
    final matchCount = matchState.value ?? 0;
    final duplicates = duplicateState.value ?? const <ReviewDuplicateItem>[];
    final links = bodyState.value ?? const <ReviewBodyLinkItem>[];
    if (!loading &&
        !failed &&
        matchCount == 0 &&
        duplicates.isEmpty &&
        links.isEmpty) {
      return EmptyState(
        icon: Icons.task_alt,
        title: l10n.noSuggestionsTitle,
        body: l10n.noSuggestionsBody,
      );
    }
    return ReviewActionScope(
      child: Builder(
        builder: (context) => ListView(
          key: const Key('suggestions-list'),
          shrinkWrap: true,
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.all(12),
          children: [
            if (matchCount > 0)
              ListTile(
                key: const Key('suggestions-open-album'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.face_retouching_natural_outlined),
                title: Text(
                  l10n.suggestedFacesTitle(personName(l10n, p), matchCount),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => openAlbumReview(context, p),
              ),
            if (duplicates.isNotEmpty) ...[
              Text(
                l10n.possibleSamePerson,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final d in duplicates)
                ListTile(
                  key: Key('duplicate-${d.a.id}-${d.b.id}'),
                  contentPadding: EdgeInsets.zero,
                  leading: PersonAvatar(
                    cropPath: (d.a.id == p.id ? d.b : d.a).avatarCropPath,
                    radius: 22,
                  ),
                  title: Text(personName(l10n, d.a.id == p.id ? d.b : d.a)),
                  subtitle: Text(
                    scoreLabel(
                      l10n,
                      advanced: ref.watch(reviewAdvancedProvider),
                      kind: ReviewQuestionKind.duplicate,
                      score: d.score,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(
                    '${Routes.merge}/${p.id}/${d.a.id == p.id ? d.b.id : d.a.id}',
                  ),
                ),
              const SizedBox(height: 12),
            ],
            if (links.isNotEmpty) ...[
              Text(
                l10n.outfitMatchesTitle,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final l in links) _BodyLinkTile(link: l),
            ],
            if (loading)
              ReviewLoadingIndicator(
                label: l10n.profileLoadingSavedSuggestions,
              ),
            if (failed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.profileSuggestionsLoadFailed),
                trailing: TextButton(
                  onPressed: () {
                    if (matchState.hasError) {
                      ref.invalidate(_personMatchCountProvider(profile));
                    }
                    if (duplicateState.hasError) {
                      ref.invalidate(personDuplicatesProvider(profile));
                    }
                    if (bodyState.hasError) {
                      ref.invalidate(personBodyLinksProvider(profile));
                    }
                  },
                  child: Text(l10n.retry),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BodyLinkTile extends ConsumerWidget {
  const _BodyLinkTile({required this.link});

  final ReviewBodyLinkItem link;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final repo = reviewRepositoryFor(ref, link.person.kind);
    return ListTile(
      key: Key('body-link-${link.bodyId}'),
      contentPadding: EdgeInsets.zero,
      leading: SizedBox(
        width: 44,
        height: 64,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: CropImage(
            path: link.cropPath,
            placeholderIcon: Icons.accessibility_new,
          ),
        ),
      ),
      title: Text(l10n.bodyLinkTitle(personName(l10n, link.person))),
      subtitle: Text(
        scoreLabel(
          l10n,
          advanced: ref.watch(reviewAdvancedProvider),
          kind: ReviewQuestionKind.outfit,
          score: link.confidence,
          method: link.method,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.accept,
            icon: const Icon(Icons.check),
            onPressed: () => ReviewActionScope.run(
              context,
              () => repo.acceptBodyLink(link.bodyId, link.person.id),
            ),
          ),
          IconButton(
            tooltip: l10n.reject,
            icon: const Icon(Icons.close),
            onPressed: () => ReviewActionScope.run(
              context,
              () => repo.rejectBodyLink(link.bodyId, link.person.id),
            ),
          ),
        ],
      ),
    );
  }
}

class _AlbumReviewBanner extends ConsumerWidget {
  const _AlbumReviewBanner({required this.person});

  final PersonSummary person;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count =
        ref.watch(_albumReviewCountProvider((person.id, person.kind))).value ??
        0;
    if (count == 0) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    return ReviewBanner(
      key: const Key('album-review-banner'),
      icon: Icons.photo_library_outlined,
      title: l.albumReviewBanner(count),
      body: l.albumReviewBannerBody(personName(l, person)),
      onTap: () => openAlbumReview(context, person),
    );
  }
}

class _ProfileAction extends StatelessWidget {
  const _ProfileAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FilledButton.tonal(
    onPressed: onTap,
    style: FilledButton.styleFrom(padding: const EdgeInsets.all(6)),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18),
        Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ],
    ),
  );
}

class _ProfileSection extends StatelessWidget {
  const _ProfileSection({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Text(title, style: theme.textTheme.titleMedium),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

enum _ProfileMediaKind { all, photos, videos, faces, bodies }

class _ProfileMedia extends StatefulWidget {
  const _ProfileMedia({required this.person, required this.initialTab});

  final PersonSummary person;
  final int initialTab;

  @override
  State<_ProfileMedia> createState() => _ProfileMediaState();
}

class _ProfileMediaState extends State<_ProfileMedia> {
  late var _selection = widget.initialTab == 2
      ? _ProfileMediaKind.bodies
      : _ProfileMediaKind.all;

  @override
  Widget build(BuildContext context) {
    final p = widget.person;
    final l10n = AppLocalizations.of(context);
    final mediaKind = switch (_selection) {
      _ProfileMediaKind.photos => 'photo',
      _ProfileMediaKind.videos => 'video',
      _ => null,
    };
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              for (final (kind, key, label) in [
                (_ProfileMediaKind.all, 'all', l10n.filterAll),
                (_ProfileMediaKind.photos, 'photo-filter', l10n.statPhotos),
                (_ProfileMediaKind.videos, 'video-filter', l10n.statVideos),
                (
                  _ProfileMediaKind.faces,
                  'tab-faces',
                  l10n.tabFaces(p.faceCount),
                ),
                (_ProfileMediaKind.bodies, 'tab-bodies', l10n.tabBodies),
              ])
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: ChoiceChip(
                    key: Key(key),
                    label: Text(label),
                    showCheckmark: false,
                    selected: _selection == kind,
                    onSelected: (_) => setState(() => _selection = kind),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: switch (_selection) {
            _ProfileMediaKind.faces => FaceGrid(personId: p.id, kind: p.kind),
            _ProfileMediaKind.bodies => _BodiesTab(
              personId: p.id,
              kind: p.kind,
            ),
            _ => MediaGrid(
              columns: 4,
              filter: MediaFilter(personId: p.id, kind: mediaKind),
              onContextMenu: (item, select) => showPersonMediaActionSheet(
                context,
                person: p,
                item: item,
                mediaKind: mediaKind,
                onSelectMultiple: select,
              ),
              empty: EmptyState(
                icon: Icons.photo_outlined,
                title: l10n.noPhotosOfPerson,
              ),
            ),
          },
        ),
      ],
    );
  }
}

class _PersonModels extends ConsumerWidget {
  const _PersonModels({required this.personId, required this.avatarPath});
  final int personId;
  final String? avatarPath;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final models = ref.watch(lorasProvider);
    final datasets = ref.watch(datasetsProvider);
    final jobs = ref.watch(jobsProvider);
    final ownedModels = (models.value ?? const [])
        .where((m) => m.personId == personId)
        .toList();
    final ownedJobs = (jobs.value ?? const [])
        .where(
          (j) =>
              j.personId == personId &&
              j.type == 'train_lora' &&
              j.status != 'completed',
        )
        .toList();
    final ownedDatasets = (datasets.value ?? const [])
        .where((d) => d.personId == personId)
        .toList();
    final ownedResults = (ref.watch(resultsProvider).value ?? const [])
        .where((r) => r.personId == personId)
        .toList();
    return ListView(
      shrinkWrap: true,
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      children: [
        Text('Trained models', style: Theme.of(context).textTheme.titleMedium),
        if (models.isLoading) const TonalSkeleton.list(count: 2),
        if (models.hasError)
          RetryState(onRetry: () => ref.invalidate(lorasProvider)),
        if (models.hasValue && ownedModels.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'No trained models yet. Prepare training to create one.',
            ),
          ),
        SelectionCollection<LoraRow>(
          name: 'person-models',
          embedded: true,
          items: ownedModels,
          idOf: (m) => m.id,
          actions: (_) => modelCollectionActions(ref),
          builder: (context, modelSelection) => Column(
            children: [
              for (final model in ownedModels)
                modelSelection.tile(
                  model,
                  child: FutureBuilder<bool>(
                    future: ref
                        .read(fileStoreProvider)
                        .resolve(model.path)
                        .exists(),
                    builder: (context, snapshot) {
                      final ready = snapshot.data == true;
                      return ListTile(
                        leading: PersonAvatar(
                          cropPath: avatarPath,
                          radius: 20,
                          expandable: false,
                        ),
                        title: Text(model.triggerWord),
                        subtitle: Text(
                          snapshot.connectionState == ConnectionState.done
                              ? (ready
                                    ? 'Ready on this phone'
                                    : 'File unavailable')
                              : 'Checking file',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () =>
                            context.push('${Routes.lora}/model/${model.id}'),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        if (jobs.isLoading || jobs.hasError || ownedJobs.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(
            'Training tasks',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (jobs.isLoading) const TonalSkeleton.list(count: 2),
          if (jobs.hasError)
            RetryState(onRetry: () => ref.invalidate(jobsProvider)),
          SelectionCollection<JobRow>(
            name: 'person-jobs',
            embedded: true,
            items: ownedJobs,
            idOf: (item) => item.id,
            actions: (selected) => jobCollectionActions(ref, selected),
            builder: (context, sectionSelection) => Column(
              children: [
                for (final job in ownedJobs)
                  sectionSelection.tile(
                    job,
                    child: ListTile(
                      title: Text(
                        jobStatusLabel(
                          AppLocalizations.of(context),
                          job.status,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push('${Routes.jobs}/${job.id}'),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (datasets.isLoading ||
            datasets.hasError ||
            ownedDatasets.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Datasets', style: Theme.of(context).textTheme.titleMedium),
          if (datasets.isLoading) const TonalSkeleton.list(count: 2),
          if (datasets.hasError)
            RetryState(onRetry: () => ref.invalidate(datasetsProvider)),
          SelectionCollection<DatasetRow>(
            name: 'person-datasets',
            embedded: true,
            items: ownedDatasets,
            idOf: (item) => item.id,
            actions: (selected) => datasetCollectionActions(ref),
            builder: (context, sectionSelection) => Column(
              children: [
                for (final dataset in ownedDatasets)
                  sectionSelection.tile(
                    dataset,
                    child: ListTile(
                      title: Text(dataset.triggerWord),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () =>
                          context.push('${Routes.datasets}/${dataset.id}'),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (ownedResults.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(
            'Related results',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          SelectionCollection<ResultRow>(
            name: 'person-results',
            embedded: true,
            items: ownedResults,
            idOf: (item) => item.id,
            actions: (selected) => resultCollectionActions(ref, selected),
            builder: (context, sectionSelection) => Column(
              children: [
                for (final result in ownedResults)
                  sectionSelection.tile(
                    result,
                    child: ListTile(
                      leading: const Icon(Icons.photo_outlined),
                      title: Text(
                        jobTypeLabel(AppLocalizations.of(context), result.type),
                      ),
                      onTap: () =>
                          context.push('${Routes.results}/${result.id}'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SavedIdentities extends ConsumerWidget {
  const _SavedIdentities({required this.personId, required this.allowStudio});
  final int personId;
  final bool allowStudio;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sets = ref.watch(identitySetsProvider);
    return sets.when(
      loading: () => const TonalSkeleton.list(count: 2),
      error: (_, _) =>
          RetryState(onRetry: () => ref.invalidate(identitySetsProvider)),
      data: (items) {
        final owned = items.where((item) => item.personId == personId).toList();
        if (owned.isEmpty) {
          return const Center(child: Text('No saved identities'));
        }
        return SelectionCollection<IdentitySetRow>(
          name: 'saved-identities',
          embedded: true,
          items: owned,
          idOf: (i) => i.id,
          actions: (_) => [
            CollectionAction<IdentitySetRow>(
              id: 'delete',
              label: 'Remove saved identities',
              icon: Icons.delete_outline,
              destructive: true,
              confirmation:
                  'Remove these saved source sets. People, face assignments, models and original photos are kept.',
              run: (context, selected) async {
                await ref.read(databaseProvider).transaction(() async {
                  for (final item in selected) {
                    await ref.read(identityRepositoryProvider).delete(item.id);
                  }
                });
                return true;
              },
            ),
          ],
          builder: (context, selection) => Column(
            children: [
              for (final item in owned)
                selection.tile(
                  item,
                  child: ListTile(
                    leading: const Icon(Icons.bookmark_outline),
                    title: Text(item.name),
                    subtitle: const Text('Saved source identity'),
                    trailing: IconButton(
                      tooltip: 'Edit identity',
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _IdentitySetEditor(item: item),
                        ),
                      ),
                    ),
                    onTap: !allowStudio
                        ? null
                        : () => context.push(
                            '${Routes.reface}?person=$personId&identity=${item.id}',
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

class _IdentitySetEditor extends ConsumerStatefulWidget {
  const _IdentitySetEditor({required this.item});
  final IdentitySetRow item;
  @override
  ConsumerState<_IdentitySetEditor> createState() => _IdentitySetEditorState();
}

class _IdentitySetEditorState extends ConsumerState<_IdentitySetEditor> {
  late final TextEditingController _name;
  final _selected = <int>{};
  List<FaceRow> _faces = const [];
  bool _loading = true, _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.item.name);
    _load();
  }

  Future<void> _load() async {
    try {
      final current = await ref
          .read(identityRepositoryProvider)
          .faces(widget.item.id);
      final candidates = await ref
          .read(studioRepositoryProvider)
          .sourceFaces(widget.item.personId);
      if (!mounted) return;
      setState(() {
        _selected.addAll(current.map((f) => f.id));
        _faces = {
          for (final f in [...candidates, ...current])
            if (f.modelId == widget.item.modelId) f.id: f,
        }.values.toList();
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
          _loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(identityRepositoryProvider)
          .update(setId: widget.item.id, name: _name.text, faceIds: _selected);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Saved identity'),
      actions: [
        IconButton(
          tooltip: 'Delete identity',
          onPressed: _busy
              ? null
              : () async {
                  final yes = await confirm(
                    context,
                    title: 'Delete saved identity?',
                    body: 'The selected faces remain in the person.',
                    confirmLabel: 'Delete',
                    cancelLabel: 'Cancel',
                    destructive: true,
                  );
                  if (!yes || !context.mounted) return;
                  await ref
                      .read(identityRepositoryProvider)
                      .delete(widget.item.id);
                  if (context.mounted) Navigator.pop(context);
                },
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    ),
    bottomNavigationBar: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FilledButton(
          onPressed: _busy || _loading ? null : _save,
          child: const Text('Save identity'),
        ),
      ),
    ),
    body: _loading
        ? const TonalSkeleton.list(count: 2)
        : ListView(
            padding: const EdgeInsets.all(20),
            children: [
              TextField(
                controller: _name,
                maxLength: 80,
                decoration: const InputDecoration(labelText: 'Identity name'),
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              Text('Selected faces: ${_selected.length}'),
              for (final face in _faces)
                CheckboxListTile(
                  value: _selected.contains(face.id),
                  onChanged: _busy
                      ? null
                      : (on) => setState(() {
                          if (on == true) {
                            _selected.add(face.id);
                          } else {
                            _selected.remove(face.id);
                          }
                        }),
                  secondary: SizedBox(
                    width: 48,
                    height: 48,
                    child: CropImage(path: face.cropPath),
                  ),
                  title: Text('Face ${face.id}'),
                  subtitle: Text(
                    'Quality ${(face.qualityScore * 100).round()}%',
                  ),
                ),
            ],
          ),
  );
}
