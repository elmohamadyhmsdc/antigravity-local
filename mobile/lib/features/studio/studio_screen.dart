import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../studio_providers.dart';
import '../../ui/atoms/thumb.dart';
import '../../ui/chrome/control_center_sheet.dart';
import '../../ui/feedback/tonal_skeleton.dart';
import '../../ui/scaffolds/sheet_scaffold.dart';
import '../../ui/scaffolds/tab_root_scaffold.dart';
import '../jobs/jobs_screen.dart' show jobTypeLabel;
import '../shared/empty_state.dart';
import '../shared/person_picker.dart';

enum _Creation { results, models, datasets }

class StudioScreen extends ConsumerStatefulWidget {
  const StudioScreen({super.key});

  @override
  ConsumerState<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends ConsumerState<StudioScreen> {
  _Creation _category = _Creation.results;
  final _creations = GlobalKey();

  Future<void> _chooseTraining(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final mode = await SheetScaffold.show<String>(
      context: context,
      builder: (context) => SheetScaffold(
        title: l10n.studioTrainModel,
        child: Column(
          children: [
            for (final (value, title, subtitle, icon) in [
              (
                'face',
                l10n.profileTrainFace,
                l10n.studioTrainFaceHint,
                Icons.face_outlined,
              ),
              (
                'body',
                l10n.profileTrainBody,
                l10n.studioTrainBodyHint,
                Icons.accessibility_new,
              ),
              (
                'video',
                l10n.profileVideoModel,
                l10n.studioTrainVideoHint,
                Icons.movie_outlined,
              ),
              (
                'datasets',
                l10n.studioBrowseDatasets,
                l10n.studioDatasetHint,
                Icons.folder_outlined,
              ),
            ])
              ListTile(
                key: Key('train-model-$value'),
                leading: Icon(icon),
                title: Text(title),
                subtitle: Text(subtitle),
                onTap: () => Navigator.pop(context, value),
              ),
          ],
        ),
      ),
    );
    if (!context.mounted || mode == null) return;
    if (mode == 'video') {
      context.push(Routes.studioRefaceTrainDfm);
      return;
    }
    if (mode == 'datasets') {
      _showCreations(_Creation.datasets);
      return;
    }
    final person = await pickPerson(
      context,
      allowNew: false,
      title: l10n.studioTrainModel,
    );
    if (!context.mounted || person?.personId == null) return;
    context.push(
      Uri(
        path: Routes.studioDatasetsNew,
        queryParameters: {
          'person': '${person!.personId}',
          if (mode == 'face') 'mode': 'face_only',
        },
      ).toString(),
    );
  }

  void _showCreations(_Creation category) {
    setState(() => _category = category);
    final anchor = _creations.currentContext;
    if (anchor != null) {
      Scrollable.ensureVisible(
        anchor,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final status = ref.watch(serverStatusProvider).value;
    final paired = ref.watch(sessionProvider) != null;
    final tools = [
      _StudioTile(
        key: const Key('studio-reface'),
        title: l10n.profileSwap,
        subtitle: l10n.studioSwapHint,
        icon: Icons.face_retouching_natural,
        onTap: () => context.push(Routes.studioReface),
      ),
      _StudioTile(
        key: const Key('studio-photo-edit'),
        title: l10n.studioPhotoEdit,
        subtitle: l10n.studioPhotoEditHint,
        icon: Icons.brush_outlined,
        onTap: () => context.push(Routes.photoEdit),
      ),
      _StudioTile(
        key: const Key('studio-generate'),
        title: l10n.studioGenerateImages,
        subtitle: l10n.studioGenerateHint,
        icon: Icons.auto_awesome_outlined,
        onTap: () => context.push(Routes.studioGenerate),
      ),
      _StudioTile(
        key: const Key('studio-lora'),
        title: l10n.studioTrainModel,
        subtitle: l10n.studioTrainHint,
        icon: Icons.model_training_outlined,
        onTap: () => _chooseTraining(context, l10n),
      ),
    ];
    return TabRootScaffold(
      title: Text(l10n.studioTitle),
      body: ListView(
        key: const PageStorageKey('studio-home'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (!paired ||
              status is ServerOffline ||
              status is ServerBusy ||
              status is ServerRevoked)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(14),
                child: ListTile(
                  onTap: () => ControlCenterSheet.show(context),
                  leading: Icon(
                    status is ServerBusy
                        ? Icons.schedule
                        : Icons.computer_outlined,
                  ),
                  title: Text(
                    status is ServerBusy
                        ? l10n.studioBusyHint
                        : l10n.studioNeedsPc,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                ),
              ),
            ),
          for (var left = 0; left < tools.length; left += 2)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: tools[left]),
                    const SizedBox(width: 8),
                    Expanded(child: tools[left + 1]),
                  ],
                ),
              ),
            ),
          Wrap(
            spacing: 6,
            children: [
              TextButton.icon(
                key: const Key('studio-restyle'),
                onPressed: () => context.push(Routes.restyle),
                icon: const Icon(Icons.checkroom_outlined),
                label: Text(l10n.studioRestyle),
              ),
              TextButton.icon(
                key: const Key('studio-results'),
                onPressed: () => _showCreations(_Creation.results),
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(l10n.privateResults),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            l10n.studioYourCreations,
            key: _creations,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            children: [
              for (final (category, label) in [
                (_Creation.results, l10n.studioCreationsResults),
                (_Creation.models, l10n.studioCreationsModels),
                (_Creation.datasets, l10n.studioCreationsDatasets),
              ])
                ChoiceChip(
                  key: Key('studio-library-${category.name}'),
                  label: Text(label),
                  selected: _category == category,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _category = category),
                ),
            ],
          ),
          const SizedBox(height: 8),
          switch (_category) {
            _Creation.results => _results(l10n),
            _Creation.models => _models(l10n),
            _Creation.datasets => _datasets(l10n),
          },
        ],
      ),
    );
  }

  Widget _results(AppLocalizations l10n) => ref
      .watch(resultsProvider)
      .when(
        loading: () => const TonalSkeleton.grid(columns: 3, count: 6),
        error: (_, _) =>
            RetryState(onRetry: () => ref.invalidate(resultsProvider)),
        data: (items) {
          final recent = items.take(6).toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (recent.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(l10n.resultEmpty),
                )
              else
                GridView.builder(
                  shrinkWrap: true,
                  primary: false,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                  ),
                  itemCount: recent.length,
                  itemBuilder: (context, index) {
                    final result = recent[index];
                    final isVideo = result.mime.startsWith('video/');
                    return Material(
                      key: Key('studio-result-${result.id}'),
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () =>
                            context.push('${Routes.results}/${result.id}'),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (isVideo)
                              ColoredBox(
                                color: Theme.of(
                                  context,
                                ).colorScheme.surfaceContainerHighest,
                                child: Center(
                                  child: Icon(
                                    Icons.play_circle_outline_rounded,
                                    size: 32,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              )
                            else
                              ThumbView(
                                filePath: ref
                                    .read(fileStoreProvider)
                                    .resolve(result.path)
                                    .path,
                              ),
                            const DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    Color(0xCC090A0E),
                                  ],
                                  stops: [0.45, 1.0],
                                ),
                              ),
                            ),
                            PositionedDirectional(
                              start: 6,
                              end: 6,
                              bottom: 6,
                              child: Text(
                                jobTypeLabel(l10n, result.type),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              if (items.isNotEmpty)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: () => context.push(Routes.results),
                    child: Text(l10n.privateResults),
                  ),
                ),
            ],
          );
        },
      );

  Widget _models(AppLocalizations l10n) {
    final photos = ref.watch(lorasProvider);
    final videos = ref.watch(dfmModelsProvider);
    final loras = photos.value ?? const [];
    final dfms = videos.value ?? const [];
    if (loras.isEmpty &&
        dfms.isEmpty &&
        (photos.isLoading || videos.isLoading)) {
      return const TonalSkeleton.list(count: 2);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (photos.hasError || videos.hasError)
          RetryState(
            onRetry: () {
              ref.invalidate(lorasProvider);
              ref.invalidate(dfmModelsProvider);
            },
          ),
        if (loras.isEmpty &&
            dfms.isEmpty &&
            !photos.hasError &&
            !videos.hasError)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(l10n.studioNoModels),
          ),
        for (final model in loras)
          ListTile(
            key: Key('studio-model-${model.id}'),
            leading: const Icon(Icons.model_training_outlined),
            title: Text(model.triggerWord),
            subtitle: Text(l10n.studioPhotoModel),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('${Routes.studioModels}/${model.id}'),
          ),
        for (final model in dfms)
          ListTile(
            key: Key('studio-dfm-${model.id}'),
            leading: const Icon(Icons.movie_outlined),
            title: Text(model.name),
            subtitle: Text(l10n.profileVideoModel),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push(
              Uri(
                path: Routes.studioReface,
                queryParameters: {
                  'dfm': model.id,
                  if (model.personId != null) 'person': '${model.personId}',
                },
              ).toString(),
            ),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () => _chooseTraining(context, l10n),
            child: Text(l10n.studioTrainModel),
          ),
        ),
      ],
    );
  }

  Widget _datasets(AppLocalizations l10n) => ref
      .watch(datasetsProvider)
      .when(
        loading: () => const TonalSkeleton.list(count: 2),
        error: (_, _) =>
            RetryState(onRetry: () => ref.invalidate(datasetsProvider)),
        data: (datasets) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (datasets.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(l10n.loraNoDatasets),
              ),
            for (final dataset in datasets)
              ListTile(
                key: Key('studio-dataset-${dataset.id}'),
                leading: const Icon(Icons.folder_outlined),
                title: Text(dataset.triggerWord),
                trailing: const Icon(Icons.chevron_right),
                onTap: () =>
                    context.push('${Routes.studioDatasets}/${dataset.id}'),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const Key('studio-new-dataset'),
                onPressed: () => context.push(Routes.studioDatasetsNew),
                child: Text(l10n.loraDatasetBuild),
              ),
            ),
          ],
        ),
      );
}

class _StudioTile extends StatelessWidget {
  const _StudioTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: MediaQuery.textScalerOf(context).scale(126),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: theme.colorScheme.primary),
                const SizedBox(height: 8),
                Text(title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
