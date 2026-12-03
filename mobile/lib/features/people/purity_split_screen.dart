import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/grouping/person_collector_service.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import 'person_detail_screen.dart';

/// Intra-person Purity Split screen: isolates coherent intruder groups and
/// outliers from a person's core identity with 1-tap Split / Reject / Keep.
class PuritySplitScreen extends ConsumerStatefulWidget {
  const PuritySplitScreen({super.key, required this.personId});

  final int personId;

  @override
  ConsumerState<PuritySplitScreen> createState() => _PuritySplitScreenState();
}

class _PuritySplitScreenState extends ConsumerState<PuritySplitScreen> {
  PurityReport? _report;
  Object? _error;
  bool _loading = true;
  bool _busy = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final version = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final report = await ref
          .read(personCollectorServiceProvider)
          .analyzePurity(widget.personId);
      if (!mounted || version != _generation) return;
      setState(() {
        _report = report;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || version != _generation) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _applyAction(
    List<int> faceIds,
    PurityAction action,
    String personKind,
  ) async {
    if (faceIds.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(personCollectorServiceProvider)
          .applyPurityAction(
            personId: widget.personId,
            faceIds: faceIds,
            action: action,
            peopleRepo: peopleRepositoryFor(ref, personKind),
          );
      if (!mounted) return;
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cleanAllMixups(PurityReport report, String personKind) async {
    if (report.intruders.isEmpty || _busy) return;
    setState(() => _busy = true);
    final collector = ref.read(personCollectorServiceProvider);
    final repo = peopleRepositoryFor(ref, personKind);
    try {
      for (final group in report.intruders) {
        await collector.applyPurityAction(
          personId: widget.personId,
          faceIds: group.faceIds,
          action: PurityAction.splitToNewPerson,
          peopleRepo: repo,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) {
        await _load();
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final person = ref.watch(personProvider(widget.personId)).value;
    final report = _report;
    final personKind = report?.personKind ?? person?.kind ?? 'person';

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.puritySplitTitle),
        actions: [
          IconButton(
            key: const Key('purity-refresh'),
            tooltip: l10n.retry,
            onPressed: _busy || _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const LoadingBox()
          : _error != null || report == null
          ? RetryState(onRetry: _load)
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  key: const Key('purity-core-card'),
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.verified_user_outlined,
                              color: scheme.primary,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                person == null
                                    ? l10n.purityCoreTitle
                                    : '${l10n.purityCoreTitle} · ${personName(l10n, person)}',
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.purityCoreStats(
                            report.core.faceIds.length,
                            report.core.confirmedCount,
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        if (report.core.sampleCropPaths.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _FaceStrip(paths: report.core.sampleCropPaths),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (report.isClean)
                  EmptyState(
                    key: const Key('purity-clean-state'),
                    icon: Icons.check_circle_outline,
                    title: l10n.purityCleanTitle,
                    body: l10n.purityCleanBody,
                  )
                else ...[
                  if (report.intruders.length > 1) ...[
                    FilledButton.icon(
                      key: const Key('purity-clean-all-btn'),
                      onPressed: _busy
                          ? null
                          : () => _cleanAllMixups(report, personKind),
                      icon: const Icon(Icons.cleaning_services_outlined),
                      label: Text(l10n.purityCleanAll),
                    ),
                    const SizedBox(height: 12),
                  ],
                  for (var i = 0; i < report.intruders.length; i++)
                    _IntruderGroupCard(
                      index: i,
                      cluster: report.intruders[i],
                      busy: _busy,
                      onSplit: () => _applyAction(
                        report.intruders[i].faceIds,
                        PurityAction.splitToNewPerson,
                        personKind,
                      ),
                      onReject: () => _applyAction(
                        report.intruders[i].faceIds,
                        PurityAction.rejectAndUnassign,
                        personKind,
                      ),
                      onKeep: () => _applyAction(
                        report.intruders[i].faceIds,
                        PurityAction.confirmAsCore,
                        personKind,
                      ),
                    ),
                  if (report.outlierFaceIds.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Card(
                      key: const Key('purity-outliers-section'),
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l10n.purityOutliersTitle(
                                report.outlierFaceIds.length,
                              ),
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              l10n.purityOutliersHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 10),
                            _FaceStrip(
                              paths: [
                                for (final id in report.outlierFaceIds)
                                  if (report.outlierCropPaths[id] != null)
                                    report.outlierCropPaths[id]!,
                              ],
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton(
                                    key: const Key('purity-outliers-reject'),
                                    onPressed: _busy
                                        ? null
                                        : () => _applyAction(
                                            report.outlierFaceIds,
                                            PurityAction.rejectAndUnassign,
                                            personKind,
                                          ),
                                    child: Text(l10n.purityNotThisPerson),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextButton(
                                    key: const Key('purity-outliers-keep'),
                                    onPressed: _busy
                                        ? null
                                        : () => _applyAction(
                                            report.outlierFaceIds,
                                            PurityAction.confirmAsCore,
                                            personKind,
                                          ),
                                    child: Text(l10n.purityKeep),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ],
            ),
    );
  }
}

class _IntruderGroupCard extends StatelessWidget {
  const _IntruderGroupCard({
    required this.index,
    required this.cluster,
    required this.busy,
    required this.onSplit,
    required this.onReject,
    required this.onKeep,
  });

  final int index;
  final PurityCluster cluster;
  final bool busy;
  final VoidCallback onSplit;
  final VoidCallback onReject;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final percent = (cluster.meanSimToCore.clamp(0.0, 1.0) * 100).round();

    return Card(
      key: Key('purity-intruder-$index'),
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.purityMixupGroup,
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 2),
            Text(
              l10n.purityGroupStats(cluster.faceIds.length, percent),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (cluster.sampleCropPaths.isNotEmpty) ...[
              const SizedBox(height: 10),
              _FaceStrip(paths: cluster.sampleCropPaths),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: Key('purity-split-$index'),
                  onPressed: busy ? null : onSplit,
                  icon: const Icon(Icons.call_split, size: 18),
                  label: Text(l10n.puritySplitToNew),
                ),
                OutlinedButton(
                  key: Key('purity-reject-$index'),
                  onPressed: busy ? null : onReject,
                  child: Text(l10n.purityNotThisPerson),
                ),
                TextButton(
                  key: Key('purity-keep-$index'),
                  onPressed: busy ? null : onKeep,
                  child: Text(l10n.purityKeep),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FaceStrip extends StatelessWidget {
  const _FaceStrip({required this.paths});

  final List<String> paths;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: paths.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) => ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 56,
            height: 56,
            child: CropImage(path: paths[index], expandable: false),
          ),
        ),
      ),
    );
  }
}
