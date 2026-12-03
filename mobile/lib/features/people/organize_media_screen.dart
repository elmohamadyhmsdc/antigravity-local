import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/platform/media_organizer.dart';
import '../../data/repositories/app_settings.dart';
import '../../domain/organization/person_media_organizer.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../shared/empty_state.dart';
import '../shared/image_preview.dart';

enum _OrganizeStatusFilter { all, ready, choose, already }

class OrganizePersonMediaScreen extends ConsumerStatefulWidget {
  const OrganizePersonMediaScreen({super.key, this.personIds});

  final Set<int>? personIds;

  @override
  ConsumerState<OrganizePersonMediaScreen> createState() =>
      _OrganizePersonMediaState();
}

class _OrganizePersonMediaState
    extends ConsumerState<OrganizePersonMediaScreen> {
  List<PersonOrganizeItem> items = [];
  List<PersonOrganizeItem> filteredItems = [];
  OrganizePlanSummary summary = summarizePlanEntries(const []);
  final choices = <int, int?>{};
  final selected = <int>{};
  List<OriginalMoveResult> results = [];
  bool loading = true, busy = false;
  bool hasPending = false;
  bool breakdownExpanded = false;
  _OrganizeStatusFilter statusFilter = _OrganizeStatusFilter.all;
  String? folderFilter;
  SharedFolderPolicy? activePolicy;
  String? error;
  int done = 0, total = 0, generation = 0;

  @override
  void initState() {
    super.initState();
    load();
  }

  void _recomputeView() {
    summary = summarizeOrganizePlan(items);
    if (folderFilter != null &&
        !summary.folders.any((f) => f.folderPath == folderFilter)) {
      folderFilter = null;
    }
    filteredItems = [
      for (final item in items)
        if (_matchesFilters(item)) item,
    ];
  }

  bool _matchesFilters(PersonOrganizeItem item) {
    final matchesStatus = switch (statusFilter) {
      _OrganizeStatusFilter.all => true,
      _OrganizeStatusFilter.ready => item.status == 'ready',
      _OrganizeStatusFilter.choose => item.status == 'choose_owner',
      _OrganizeStatusFilter.already => item.status == 'already',
    };
    if (!matchesStatus) return false;
    if (folderFilter != null && item.request?.targetPath != folderFilter) {
      return false;
    }
    return true;
  }

  Future<void> load({bool resume = false, int? changedMedia}) async {
    final version = ++generation;
    final preserveSelection = items.isNotEmpty && !resume;
    final previousSelection = {...selected};
    setState(() => loading = true);
    try {
      final service = ref.read(personMediaOrganizerProvider);
      final policy =
          activePolicy ?? (await service.readRoutingConfig()).policy;
      final pending = await service.pending();
      final plan = resume
          ? pending
          : await service.plan(
              widget.personIds ?? await service.namedPersonIds(),
              choices: choices,
              policyOverride: policy,
            );
      if (!mounted || version != generation) return;
      setState(() {
        activePolicy = policy;
        items = plan;
        selected
          ..clear()
          ..addAll(
            plan
                .where(
                  (i) =>
                      i.canApply &&
                      i.status != 'already' &&
                      (!preserveSelection ||
                          previousSelection.contains(i.media.id) ||
                          i.media.id == changedMedia),
                )
                .map((i) => i.media.id),
          );
        if (resume) {
          selected.addAll(plan.where((i) => i.canApply).map((i) => i.media.id));
        }
        hasPending = pending.isNotEmpty;
        loading = false;
        error = null;
        results = [];
        _recomputeView();
      });
    } catch (_) {
      if (mounted && version == generation) {
        setState(() {
          loading = false;
          error = AppLocalizations.of(context).organizeLoadFailed;
        });
      }
    }
  }

  Future<void> _setPolicy(SharedFolderPolicy policy) async {
    if (busy || loading || policy == activePolicy) return;
    setState(() => activePolicy = policy);
    try {
      await ref.read(appSettingsProvider).setSharedFolderPolicy(policy);
    } catch (_) {
      // Tests overriding personMediaOrganizerProvider directly may not wire settings storage.
    }
    if (mounted) await load();
  }

  Future<void> apply() async {
    final picked = items
        .where((i) => selected.contains(i.media.id) && i.canApply)
        .toList();
    if (picked.isEmpty) return;
    setState(() {
      busy = true;
      done = 0;
      total = picked.length;
      error = null;
      results = [];
    });
    try {
      final result = await ref
          .read(personMediaOrganizerProvider)
          .apply(
            picked,
            policyOverride: activePolicy,
            onProgress: (count, all) {
              if (mounted) {
                setState(() {
                  done = count;
                  total = all;
                });
              }
            },
          );
      if (mounted) {
        setState(() {
          results = result;
          selected.clear();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error = AppLocalizations.of(context).organizeInterrupted,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  OriginalMediaInfo? movedInfo(PersonOrganizeItem item) => results
      .where((r) => r.assetId == item.media.assetId && r.moved)
      .firstOrNull
      ?.actual;

  String _policyShortLabel(AppLocalizations l, SharedFolderPolicy policy) =>
      switch (policy) {
        SharedFolderPolicy.smartShared => l.organizePolicyShortSmart,
        SharedFolderPolicy.singleShared => l.organizePolicyShortSingle,
        SharedFolderPolicy.primaryOwner => l.organizePolicyShortPrimary,
        SharedFolderPolicy.askManually => l.organizePolicyShortAsk,
      };

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final picked = items
        .where((i) => selected.contains(i.media.id) && i.canApply)
        .toList();
    final images = picked.where((i) => i.media.kind == 'photo').length;
    final videos = picked.where((i) => i.media.kind == 'video').length;
    final currentPolicy = activePolicy ?? SharedFolderPolicy.smartShared;

    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l.organizeTitle),
          actions: [
            IconButton(
              key: const Key('organize-refresh'),
              tooltip: l.retry,
              onPressed: busy ? null : () => load(),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        bottomNavigationBar: loading && items.isEmpty
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (busy || loading)
                        LinearProgressIndicator(
                          value: loading || done == 0 || total == 0
                              ? null
                              : done / total,
                        ),
                      Text(
                        l.organizeSelection(images, videos),
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 6),
                      FilledButton.icon(
                        key: const Key('organize-apply'),
                        onPressed: busy || loading || picked.isEmpty
                            ? null
                            : apply,
                        icon: const Icon(Icons.drive_file_move_outlined),
                        label: Text(
                          busy ? l.organizeWorking : l.organizeApply,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        body: loading && items.isEmpty
            ? const LoadingBox()
            : CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                    sliver: SliverToBoxAdapter(
                      child: _SummaryDashboard(
                        l: l,
                        rootPath:
                            ref.watch(organizeRootProvider).value ??
                            PersonMediaOrganizer.dcimRoot,
                        summary: summary,
                        hasPending: hasPending,
                        busy: busy,
                        loading: loading,
                        error: error,
                        results: results,
                        currentPolicy: currentPolicy,
                        statusFilter: statusFilter,
                        folderFilter: folderFilter,
                        breakdownExpanded: breakdownExpanded,
                        hasChooseOwner: items.any(
                          (i) => i.status == 'choose_owner',
                        ),
                        policyLabel: (p) => _policyShortLabel(l, p),
                        onResume: () => load(resume: true),
                        onCancelPending: () async {
                          await ref
                              .read(personMediaOrganizerProvider)
                              .cancelPending();
                          await load();
                        },
                        onSelectPolicy: _setPolicy,
                        onToggleBreakdown: () => setState(
                          () => breakdownExpanded = !breakdownExpanded,
                        ),
                        onSelectFolder: (path) => setState(() {
                          folderFilter = folderFilter == path ? null : path;
                          _recomputeView();
                        }),
                        onClearFolder: () => setState(() {
                          folderFilter = null;
                          _recomputeView();
                        }),
                        onSelectStatusFilter: (next) => setState(() {
                          statusFilter = next;
                          _recomputeView();
                        }),
                        onSelectAll: () => setState(
                          () => selected.addAll(
                            filteredItems
                                .where((i) => i.canApply && i.status != 'already')
                                .map((i) => i.media.id),
                          ),
                        ),
                        onSelectNone: () => setState(() => selected.clear()),
                      ),
                    ),
                  ),
                  if (items.isEmpty && error == null)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: EmptyState(
                        icon: Icons.perm_media_outlined,
                        title: l.organizeNoFiles,
                      ),
                    )
                  else if (filteredItems.isEmpty && error == null)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(l.organizeFilteredEmpty),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      sliver: SliverList.builder(
                        itemCount: filteredItems.length,
                        itemBuilder: (context, index) {
                          final item = filteredItems[index];
                          final moved = movedInfo(item);
                          final displayStatus =
                              results
                                  .where((r) => r.assetId == item.media.assetId)
                                  .firstOrNull
                                  ?.status ??
                              item.status;
                          return _OrganizeItemCard(
                            key: Key('organize-media-${item.media.id}'),
                            item: item,
                            moved: moved,
                            displayStatus: displayStatus,
                            checked: selected.contains(item.media.id),
                            disabled: busy || loading,
                            onToggle: (on) => setState(() {
                              if (on == true) {
                                selected.add(item.media.id);
                              } else {
                                selected.remove(item.media.id);
                              }
                            }),
                            onChooseOwner: (id) {
                              choices[item.media.id] = id;
                              load(changedMedia: item.media.id);
                            },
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

class _SummaryDashboard extends StatelessWidget {
  const _SummaryDashboard({
    required this.l,
    required this.rootPath,
    required this.summary,
    required this.hasPending,
    required this.busy,
    required this.loading,
    required this.error,
    required this.results,
    required this.currentPolicy,
    required this.statusFilter,
    required this.folderFilter,
    required this.breakdownExpanded,
    required this.hasChooseOwner,
    required this.policyLabel,
    required this.onResume,
    required this.onCancelPending,
    required this.onSelectPolicy,
    required this.onToggleBreakdown,
    required this.onSelectFolder,
    required this.onClearFolder,
    required this.onSelectStatusFilter,
    required this.onSelectAll,
    required this.onSelectNone,
  });

  final AppLocalizations l;
  final String rootPath;
  final OrganizePlanSummary summary;
  final bool hasPending;
  final bool busy;
  final bool loading;
  final String? error;
  final List<OriginalMoveResult> results;
  final SharedFolderPolicy currentPolicy;
  final _OrganizeStatusFilter statusFilter;
  final String? folderFilter;
  final bool breakdownExpanded;
  final bool hasChooseOwner;
  final String Function(SharedFolderPolicy) policyLabel;
  final VoidCallback onResume;
  final VoidCallback onCancelPending;
  final ValueChanged<SharedFolderPolicy> onSelectPolicy;
  final VoidCallback onToggleBreakdown;
  final ValueChanged<String> onSelectFolder;
  final VoidCallback onClearFolder;
  final ValueChanged<_OrganizeStatusFilter> onSelectStatusFilter;
  final VoidCallback onSelectAll;
  final VoidCallback onSelectNone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l.organizeIntro),
        const SizedBox(height: 8),
        SelectionArea(child: Text(rootPath, style: theme.textTheme.titleSmall)),
        Text(l.organizeNaming),
        const SizedBox(height: 12),
        if (hasPending) ...[
          OutlinedButton.icon(
            key: const Key('organize-resume'),
            onPressed: busy ? null : onResume,
            icon: const Icon(Icons.history),
            label: Text(l.organizeResume),
          ),
          TextButton(
            key: const Key('organize-cancel-pending'),
            onPressed: busy ? null : onCancelPending,
            child: Text(l.organizeCancelPending),
          ),
        ],
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(error!, style: TextStyle(color: scheme.error)),
          ),
        if (results.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              l.organizeResult(
                results.where((r) => r.moved).length,
                results.where((r) => !r.moved).length,
              ),
            ),
          ),
        if (summary.total > 0) ...[
          Card(
            key: const Key('organize-summary-dashboard'),
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _MetricPill(
                        label: l.organizeSummaryReady(summary.ready),
                        color: scheme.primaryContainer,
                        foreground: scheme.onPrimaryContainer,
                      ),
                      _MetricPill(
                        label: l.organizeSummaryAlready(summary.already),
                        color: scheme.secondaryContainer,
                        foreground: scheme.onSecondaryContainer,
                      ),
                      if (summary.chooseOwner > 0)
                        _MetricPill(
                          label: l.organizeSummaryChoose(summary.chooseOwner),
                          color: scheme.tertiaryContainer,
                          foreground: scheme.onTertiaryContainer,
                        ),
                      if (summary.skipped > 0)
                        _MetricPill(
                          label: l.organizeSummarySkipped(summary.skipped),
                          color: scheme.surfaceContainerHighest,
                          foreground: scheme.onSurfaceVariant,
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(l.organizePolicyLabel, style: theme.textTheme.labelMedium),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final policy in SharedFolderPolicy.values)
                        ChoiceChip(
                          key: Key('organize-policy-${policy.name}'),
                          label: Text(policyLabel(policy)),
                          selected: currentPolicy == policy,
                          showCheckmark: false,
                          onSelected: busy || loading
                              ? null
                              : (_) => onSelectPolicy(policy),
                        ),
                    ],
                  ),
                  if (summary.folders.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    InkWell(
                      key: const Key('organize-folder-breakdown-toggle'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: onToggleBreakdown,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            const Icon(Icons.folder_copy_outlined, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l.organizeDestinationsCount(
                                  summary.folders.length,
                                ),
                                style: theme.textTheme.labelLarge,
                              ),
                            ),
                            Icon(
                              breakdownExpanded
                                  ? Icons.expand_less
                                  : Icons.expand_more,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (folderFilter != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: InputChip(
                          key: const Key('organize-clear-folder-filter'),
                          label: Text(
                            folderFilter!,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onDeleted: onClearFolder,
                        ),
                      ),
                    if (breakdownExpanded)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 220),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: summary.folders.length,
                          itemBuilder: (context, index) {
                            final entry = summary.folders[index];
                            final active = folderFilter == entry.folderPath;
                            return ListTile(
                              key: Key('organize-folder-entry-$index'),
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              selected: active,
                              title: Text(
                                entry.folderPath,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Text(
                                '${entry.count}',
                                style: theme.textTheme.labelLarge,
                              ),
                              onTap: () => onSelectFolder(entry.folderPath),
                            );
                          },
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                key: const Key('organize-filter-all'),
                label: Text(l.organizeFilterAll(summary.total)),
                selected: statusFilter == _OrganizeStatusFilter.all,
                showCheckmark: false,
                onSelected: (_) =>
                    onSelectStatusFilter(_OrganizeStatusFilter.all),
              ),
              ChoiceChip(
                key: const Key('organize-filter-ready'),
                label: Text(l.organizeFilterReady(summary.ready)),
                selected: statusFilter == _OrganizeStatusFilter.ready,
                showCheckmark: false,
                onSelected: (_) =>
                    onSelectStatusFilter(_OrganizeStatusFilter.ready),
              ),
              if (summary.chooseOwner > 0)
                ChoiceChip(
                  key: const Key('organize-filter-choose'),
                  label: Text(l.organizeFilterChoose(summary.chooseOwner)),
                  selected: statusFilter == _OrganizeStatusFilter.choose,
                  showCheckmark: false,
                  onSelected: (_) =>
                      onSelectStatusFilter(_OrganizeStatusFilter.choose),
                ),
              ChoiceChip(
                key: const Key('organize-filter-already'),
                label: Text(l.organizeFilterAlready(summary.already)),
                selected: statusFilter == _OrganizeStatusFilter.already,
                showCheckmark: false,
                onSelected: (_) =>
                    onSelectStatusFilter(_OrganizeStatusFilter.already),
              ),
            ],
          ),
          if (hasChooseOwner)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                l.organizeSharedHint,
                style: TextStyle(color: scheme.primary),
              ),
            ),
          Wrap(
            spacing: 8,
            children: [
              TextButton(
                key: const Key('organize-select-all'),
                onPressed: busy ? null : onSelectAll,
                child: Text(l.selectAll),
              ),
              TextButton(
                key: const Key('organize-select-none'),
                onPressed: busy ? null : onSelectNone,
                child: Text(l.organizeSelectNone),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({
    required this.label,
    required this.color,
    required this.foreground,
  });

  final String label;
  final Color color;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: foreground,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _OrganizeItemCard extends ConsumerWidget {
  const _OrganizeItemCard({
    super.key,
    required this.item,
    required this.moved,
    required this.displayStatus,
    required this.checked,
    required this.disabled,
    required this.onToggle,
    required this.onChooseOwner,
  });

  final PersonOrganizeItem item;
  final OriginalMediaInfo? moved;
  final String displayStatus;
  final bool checked;
  final bool disabled;
  final ValueChanged<bool?> onToggle;
  final ValueChanged<int?> onChooseOwner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppLocalizations.of(context);
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  key: Key('organize-check-${item.media.id}'),
                  value: checked,
                  onChanged: disabled || !item.canApply ? null : onToggle,
                ),
                SizedBox(
                  width: 60,
                  height: 68,
                  child: FutureBuilder<Uint8List?>(
                    future: ref
                        .read(thumbnailServiceProvider)
                        .get(
                          item.media.assetId,
                          width: item.media.width ?? 0,
                          height: item.media.height ?? 0,
                        ),
                    builder: (context, snapshot) => snapshot.data == null
                        ? Icon(
                            item.media.kind == 'video'
                                ? Icons.video_library_outlined
                                : Icons.image_outlined,
                          )
                        : PreviewImage.memory(
                            snapshot.data!,
                            fit: BoxFit.contain,
                            fullSource: ImagePreviewSource.asset(
                              item.media.assetId,
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.source?.name ?? item.media.assetId,
                        style: textTheme.titleSmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        item.source?.path ?? '',
                        style: textTheme.bodySmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (item.owners.length > 1)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DropdownButtonFormField<int>(
                  key: ValueKey(
                    'organize-owner-${item.media.id}-${item.ownerId}',
                  ),
                  initialValue: item.ownerId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l.organizeChooseOwner,
                    hintText: item.route?.isShared == true
                        ? l.organizeSharedFolderDestination
                        : null,
                  ),
                  items: [
                    for (final owner in item.owners)
                      DropdownMenuItem(
                        value: owner.id,
                        child: Text(
                          owner.name?.trim().isNotEmpty == true
                              ? owner.name!
                              : l.personFallbackName(owner.id),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: disabled ? null : onChooseOwner,
                ),
              ),
            if (item.request != null) ...[
              const SizedBox(height: 8),
              Text(
                moved?.path ?? item.request!.targetPath,
                style: textTheme.bodySmall,
              ),
              Text(
                moved?.name ?? item.request!.targetName,
                style: textTheme.titleSmall,
              ),
            ],
            const SizedBox(height: 4),
            Text(l.organizeStatus(displayStatus)),
          ],
        ),
      ),
    );
  }
}
