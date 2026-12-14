import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router.dart';
import '../../domain/grouping/person_collector_service.dart';
import '../../domain/identity/identity_fingerprint_service.dart';
import '../../domain/scan/active_scan_state.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../scan/scan_progress_card.dart' show startScan;
import '../shared/crop_image.dart';
import '../shared/empty_state.dart';
import '../shared/image_preview.dart';
import 'person_detail_screen.dart';

/// Guided 4-step workflow for any Person or Character:
/// 1. Deep Precision Rescan (Face + Body + Pose, plus optional Detailed Video Scan)
/// 2. Review Results (Faces purity, Bodies anomalies, Poses coverage & tags)
/// 3. Confirm all as Ground Truth & Build Verified Fingerprint
/// 4. Sweep Remaining Library Photos & Videos (auto-assign Almost Certain; review the rest)
class IdentityFingerprintScreen extends ConsumerStatefulWidget {
  const IdentityFingerprintScreen({super.key, required this.personId});

  final int personId;

  @override
  ConsumerState<IdentityFingerprintScreen> createState() =>
      _IdentityFingerprintScreenState();
}

class _IdentityFingerprintScreenState
    extends ConsumerState<IdentityFingerprintScreen> {
  IdentityReviewReport? _report;
  DeepRescanReport? _rescanReport;
  FingerprintSweepResult? _sweepResult;
  Object? _error;
  bool _loading = true;
  bool _rescanning = false;
  bool _rescanCancel = false;
  int _rescanDone = 0;
  int _rescanTotal = 0;
  String _rescanStage = '';
  bool _detailedVideos = false;
  bool _confirming = false;
  bool _sweeping = false;
  bool _acting = false;
  int _reviewTab = 0; // 0 = Faces, 1 = Bodies, 2 = Poses
  int _generation = 0;

  bool get _busy => _rescanning || _confirming || _sweeping || _acting;

  @override
  void initState() {
    super.initState();
    _loadReport();
  }

  Future<void> _loadReport({bool silent = false}) async {
    final version = ++_generation;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final report = await ref
          .read(identityFingerprintServiceProvider)
          .buildReviewReport(widget.personId);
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

  Future<void> _runDeepRescan() async {
    if (_busy) return;
    if (ref.read(mobileApiProvider) == null) {
      context.push(Routes.connection);
      return;
    }
    setState(() {
      _rescanning = true;
      _rescanCancel = false;
      _rescanDone = 0;
      _rescanTotal = _report?.photoCount ?? 0;
      _rescanStage = 'photos';
      _rescanReport = null;
    });
    final scanId = 'deep-rescan-${widget.personId}';
    final activeScans = ref.read(activeScanProvider.notifier);
    activeScans.start(
      id: scanId,
      title: 'Deep precision rescan',
      detail: 'Re-scanning photos (4096 px)',
      total: _report?.photoCount ?? 0,
      onCancel: () {
        _rescanCancel = true;
        if (mounted) {
          setState(() => _rescanCancel = true);
        }
      },
    );
    try {
      final result = await ref
          .read(identityFingerprintServiceProvider)
          .runDeepRescan(
            widget.personId,
            detailedVideos: _detailedVideos,
            cancelled: () => _rescanCancel,
            onProgress: (done, total, stage) {
              activeScans.update(
                scanId,
                detail: stage == 'poses'
                    ? 'Rebuilding pose features'
                    : 'Re-scanning photos (4096 px)',
                done: done,
                total: total,
              );
              if (!mounted) return;
              setState(() {
                _rescanDone = done;
                _rescanTotal = total;
                _rescanStage = stage;
              });
            },
            onStartVideoScan: () => startScan(ref, enumerate: false),
          );
      if (!mounted) return;
      setState(() {
        _rescanReport = result;
        _rescanning = false;
      });
      await _loadReport(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _rescanning = false);
      _showSnack('$e');
    } finally {
      activeScans.finish(scanId);
    }
  }

  Future<void> _applyFaceAction(
    List<int> faceIds,
    PurityAction action,
    String kind,
  ) async {
    if (_busy || faceIds.isEmpty) return;
    setState(() => _acting = true);
    try {
      await ref
          .read(personCollectorServiceProvider)
          .applyPurityAction(
            personId: widget.personId,
            faceIds: faceIds,
            action: action,
            peopleRepo: peopleRepositoryFor(ref, kind),
          );
      if (!mounted) return;
      await _loadReport(silent: true);
    } catch (e) {
      if (mounted) _showSnack('$e');
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _confirmBody(FlaggedBodyItem item, String kind) async {
    if (_busy) return;
    setState(() => _acting = true);
    try {
      await ref
          .read(identityFingerprintServiceProvider)
          .confirmBody(widget.personId, item.bodyId, kind);
      if (!mounted) return;
      await _loadReport(silent: true);
    } catch (e) {
      if (mounted) _showSnack('$e');
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _rejectBody(FlaggedBodyItem item, String kind) async {
    if (_busy) return;
    setState(() => _acting = true);
    try {
      await ref
          .read(identityFingerprintServiceProvider)
          .rejectBody(widget.personId, item.bodyId, kind);
      if (!mounted) return;
      await _loadReport(silent: true);
    } catch (e) {
      if (mounted) _showSnack('$e');
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _confirmAndBuildFingerprint() async {
    if (_busy) return;
    setState(() => _confirming = true);
    try {
      await ref
          .read(identityFingerprintServiceProvider)
          .confirmAndBuildFingerprint(widget.personId);
      if (!mounted) return;
      _showSnack(AppLocalizations.of(context).fingerprintBuiltSnackbar);
      await _loadReport(silent: true);
    } catch (e) {
      if (mounted) _showSnack('$e');
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  Future<void> _runSweep() async {
    if (_busy) return;
    setState(() {
      _sweeping = true;
      _sweepResult = null;
    });
    try {
      final result = await ref
          .read(identityFingerprintServiceProvider)
          .runFingerprintSweep(widget.personId);
      if (!mounted) return;
      setState(() {
        _sweepResult = result;
        _sweeping = false;
      });
      await _loadReport(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _sweeping = false);
      _showSnack('$e');
    }
  }

  Future<void> _inspectMedia({
    required int? mediaId,
    required String? cropPath,
    required bool isVideo,
    required int? timestampMs,
  }) async {
    ImagePreviewSource? source;
    if (mediaId != null) {
      final db = ref.read(databaseProvider);
      final rows = await db
          .customSelect(
            'SELECT asset_id FROM media WHERE id = ?',
            variables: [Variable.withInt(mediaId)],
          )
          .get();
      if (rows.isNotEmpty) {
        source = ImagePreviewSource.asset(
          rows.first.read<String>('asset_id'),
          video: isVideo,
          timestampMs: timestampMs ?? 0,
        );
      }
    }
    source ??= cropPath != null ? ImagePreviewSource.crop(cropPath) : null;
    if (!mounted || source == null) return;
    await openImagePreview(context, source);
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final person = ref.watch(personProvider(widget.personId)).value;
    final name = person == null ? l10n.fingerprintTitle : personName(l10n, person);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.fingerprintTitle),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _busy ? null : _loadReport,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? RetryState(onRetry: _loadReport)
          : _report == null
          ? EmptyState(
              icon: Icons.fingerprint,
              title: l10n.personGone,
            )
          : _buildBody(context, l10n, name, person?.avatarCropPath, _report!),
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    String name,
    String? avatarCropPath,
    IdentityReviewReport report,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final fp = report.fingerprint;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 72),
      children: [
        // Header identity summary card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                PersonAvatar(cropPath: avatarCropPath, radius: 30),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l10n.fingerprintStatsLine(
                          report.totalFaces,
                          report.totalBodies,
                          report.bodiesWithPoses,
                        ),
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          Chip(
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              fp != null
                                  ? Icons.verified
                                  : Icons.fingerprint,
                              size: 16,
                              color: fp != null ? cs.primary : cs.outline,
                            ),
                            label: Text(
                              fp != null
                                  ? l10n.fingerprintStatusActive
                                  : l10n.fingerprintStatusNotBuilt,
                            ),
                          ),
                          Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(
                              l10n.profileMediaCount(
                                report.photoCount,
                                report.videoCount,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        // STEP 1: Deep Precision Rescan
        _StepCard(
          stepNumber: '1',
          title: l10n.fingerprintStepRescanTitle,
          subtitle: l10n.fingerprintStepRescanSubtitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (report.videoCount > 0)
                SwitchListTile(
                  key: const Key('fp-detailed-videos-toggle'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.fingerprintDetailedVideosLabel),
                  subtitle: Text(
                    l10n.fingerprintDetailedVideosHint(
                      report.videoCount,
                      report.quickVideoCount,
                    ),
                  ),
                  value: _detailedVideos,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _detailedVideos = v),
                ),
              if (_rescanning) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: _rescanTotal > 0
                      ? (_rescanDone / _rescanTotal).clamp(0.0, 1.0)
                      : null,
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _rescanStage == 'poses'
                            ? l10n.fingerprintRescanPosesStage
                            : l10n.fingerprintRescanPhotosProgress(
                                _rescanDone,
                                _rescanTotal,
                              ),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _rescanCancel = true),
                      child: Text(l10n.cancel),
                    ),
                  ],
                ),
              ] else ...[
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  key: const Key('fp-run-rescan'),
                  onPressed: _busy ? null : _runDeepRescan,
                  icon: const Icon(Icons.center_focus_strong),
                  label: Text(l10n.fingerprintRunRescanButton),
                ),
              ],
              if (_rescanReport != null) ...[
                const SizedBox(height: 10),
                _RescanResultBanner(report: _rescanReport!, l10n: l10n),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // STEP 2: Review Results (Faces · Bodies · Poses)
        _StepCard(
          stepNumber: '2',
          title: l10n.fingerprintStepReviewTitle,
          subtitle: report.totalIssues == 0
              ? l10n.fingerprintReviewAllClean
              : l10n.fingerprintReviewIssuesCount(report.totalIssues),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 6),
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: 0,
                    label: Text(
                      '${l10n.fingerprintTabFaces} (${report.totalFaces})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: 1,
                    label: Text(
                      '${l10n.fingerprintTabBodies} (${report.totalBodies})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ButtonSegment(
                    value: 2,
                    label: Text(
                      '${l10n.fingerprintTabPoses} (${report.bodiesWithPoses})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {_reviewTab},
                onSelectionChanged: (s) => setState(() => _reviewTab = s.first),
              ),
              const SizedBox(height: 12),
              if (_reviewTab == 0)
                _buildFacesReview(context, l10n, report)
              else if (_reviewTab == 1)
                _buildBodiesReview(context, l10n, report)
              else
                _buildPosesReview(context, l10n, report),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // STEP 3: Confirm & Build Fingerprint
        _StepCard(
          stepNumber: '3',
          title: l10n.fingerprintStepConfirmTitle,
          subtitle: l10n.fingerprintStepConfirmSubtitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (fp != null) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        l10n.fingerprintChipFaces(fp.confirmedFaceCount),
                      ),
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text(l10n.fingerprintChipBodies(fp.bodyCount)),
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      label: Text(l10n.fingerprintChipPoses(fp.poseCount)),
                    ),
                    if (fp.hasGlintV2)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          fp.kind == 'character' ? 'CCIP' : 'GlintR100',
                        ),
                      ),
                    if (fp.hasBodyEmbeddings)
                      const Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text('DINOv2 / OSNet'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              FilledButton.icon(
                key: const Key('fp-confirm-build'),
                onPressed: _busy || !report.isReadyToConfirm
                    ? null
                    : _confirmAndBuildFingerprint,
                icon: _confirming
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_outlined),
                label: Text(
                  fp == null
                      ? l10n.fingerprintConfirmBuildButton
                      : l10n.fingerprintRebuildButton,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // STEP 4: Sweep Remaining Photos & Videos
        _StepCard(
          stepNumber: '4',
          title: l10n.fingerprintStepSweepTitle,
          subtitle: l10n.fingerprintStepSweepSubtitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              FilledButton.icon(
                key: const Key('fp-sweep-library'),
                onPressed: _busy || fp == null ? null : _runSweep,
                icon: _sweeping
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.person_search),
                label: Text(l10n.fingerprintSweepButton),
              ),
              if (fp == null) ...[
                const SizedBox(height: 6),
                Text(
                  l10n.fingerprintSweepNeedsConfirmHint,
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.outline),
                ),
              ],
              if (_sweepResult != null) ...[
                const SizedBox(height: 12),
                _SweepResultCard(
                  result: _sweepResult!,
                  l10n: l10n,
                  onOpenCollect: () => context.push(
                    '${Routes.people}/${widget.personId}/collect',
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFacesReview(
    BuildContext context,
    AppLocalizations l10n,
    IdentityReviewReport report,
  ) {
    final theme = Theme.of(context);
    final purity = report.purity;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.fingerprintFacesSummary(
            report.confirmedFaces,
            report.totalFaces,
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        if (purity.isClean)
          Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                color: theme.colorScheme.primary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(l10n.fingerprintFacesClean)),
            ],
          )
        else ...[
          for (var i = 0; i < purity.intruders.length; i++) ...[
            _IntruderMiniCard(
              index: i,
              cluster: purity.intruders[i],
              busy: _busy,
              l10n: l10n,
              onSplit: () => _applyFaceAction(
                purity.intruders[i].faceIds,
                PurityAction.splitToNewPerson,
                report.personKind,
              ),
              onReject: () => _applyFaceAction(
                purity.intruders[i].faceIds,
                PurityAction.rejectAndUnassign,
                report.personKind,
              ),
              onKeep: () => _applyFaceAction(
                purity.intruders[i].faceIds,
                PurityAction.confirmAsCore,
                report.personKind,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (purity.outlierFaceIds.isNotEmpty) ...[
            Card(
              color: theme.colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.purityOutliersTitle(purity.outlierFaceIds.length),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final id in purity.outlierFaceIds.take(6))
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: CropImage(
                                path: purity.outlierCropPaths[id],
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton(
                          onPressed: _busy
                              ? null
                              : () => _applyFaceAction(
                                  purity.outlierFaceIds,
                                  PurityAction.rejectAndUnassign,
                                  report.personKind,
                                ),
                          child: Text(l10n.purityNotThisPerson),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => _applyFaceAction(
                                  purity.outlierFaceIds,
                                  PurityAction.confirmAsCore,
                                  report.personKind,
                                ),
                          child: Text(l10n.purityKeep),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () async {
                await context.push('${Routes.people}/${widget.personId}/purity');
                if (mounted) await _loadReport(silent: true);
              },
              icon: const Icon(Icons.cleaning_services_outlined, size: 18),
              label: Text(l10n.fingerprintOpenPurityButton),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildBodiesReview(
    BuildContext context,
    AppLocalizations l10n,
    IdentityReviewReport report,
  ) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.fingerprintBodiesSummary(
            report.confirmedBodies,
            report.totalBodies,
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        if (report.flaggedBodies.isEmpty)
          Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                color: theme.colorScheme.primary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(l10n.fingerprintBodiesClean)),
            ],
          )
        else ...[
          for (final item in report.flaggedBodies.take(12)) ...[
            Card(
              color: theme.colorScheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    GestureDetector(
                      onTap: () => _inspectMedia(
                        mediaId: item.mediaId,
                        cropPath: item.cropPath,
                        isVideo: item.isVideo,
                        timestampMs: item.timestampMs,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 56,
                          height: 72,
                          child: CropImage(
                            path: item.cropPath,
                            fit: BoxFit.cover,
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
                            item.reason == 'skin_mismatch'
                                ? l10n.fingerprintBodySkinMismatch
                                : l10n.fingerprintBodyDerivedLink(
                                    item.reason == 'visual_outlier'
                                        ? 'visual outlier'
                                        : (item.linkMethod ?? 'auto'),
                                  ),
                            style: theme.textTheme.titleSmall,
                          ),
                          if (item.poseTags.isNotEmpty)
                            Text(
                              item.poseTags.take(3).join(' · '),
                              style: theme.textTheme.bodySmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              FilledButton.tonal(
                                key: Key('fp-body-keep-${item.bodyId}'),
                                onPressed: _busy
                                    ? null
                                    : () => _confirmBody(
                                        item,
                                        report.personKind,
                                      ),
                                child: Text(l10n.purityKeep),
                              ),
                              OutlinedButton(
                                key: Key('fp-body-reject-${item.bodyId}'),
                                onPressed: _busy
                                    ? null
                                    : () => _rejectBody(
                                        item,
                                        report.personKind,
                                      ),
                                child: Text(l10n.purityNotThisPerson),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
          ],
          if (report.flaggedBodies.length > 12)
            Text(
              'Showing 12 of ${report.flaggedBodies.length} flagged bodies',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ],
    );
  }

  Widget _buildPosesReview(
    BuildContext context,
    AppLocalizations l10n,
    IdentityReviewReport report,
  ) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.fingerprintPosesSummary(
            report.bodiesWithPoses,
            report.totalBodies,
            report.bodiesMissingPoses,
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        if (report.topPoseTags.isEmpty)
          Text(
            l10n.fingerprintNoPosesYet,
            style: theme.textTheme.bodySmall,
          )
        else ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tag in report.topPoseTags)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text('${tag.tag.replaceAll('_', ' ')} (${tag.count})'),
                ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 64,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final tag in report.topPoseTags.take(6))
                  for (final path in tag.sampleCropPaths.take(2))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 48,
                          height: 64,
                          child: CropImage(path: path, fit: BoxFit.cover),
                        ),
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

class _StepCard extends StatelessWidget {
  const _StepCard({
    required this.stepNumber,
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String stepNumber;
  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 13,
                  backgroundColor: cs.primaryContainer,
                  foregroundColor: cs.onPrimaryContainer,
                  child: Text(
                    stepNumber,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium),
                      const SizedBox(height: 2),
                      Text(subtitle, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            child,
          ],
        ),
      ),
    );
  }
}

class _RescanResultBanner extends StatelessWidget {
  const _RescanResultBanner({required this.report, required this.l10n});

  final DeepRescanReport report;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            report.cancelled
                ? l10n.fingerprintRescanCancelled
                : l10n.fingerprintRescanDoneSummary(
                    report.photosProcessed,
                    report.photosTotal,
                    report.posesUpdated,
                  ),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Faces: ${report.facesBefore} → ${report.facesAfter} · Bodies: ${report.bodiesBefore} → ${report.bodiesAfter}'
            '${report.videosQueuedDetailed > 0 ? ' · Detailed videos queued: ${report.videosQueuedDetailed}' : ''}',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _IntruderMiniCard extends StatelessWidget {
  const _IntruderMiniCard({
    required this.index,
    required this.cluster,
    required this.busy,
    required this.l10n,
    required this.onSplit,
    required this.onReject,
    required this.onKeep,
  });

  final int index;
  final PurityCluster cluster;
  final bool busy;
  final AppLocalizations l10n;
  final VoidCallback onSplit;
  final VoidCallback onReject;
  final VoidCallback onKeep;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${l10n.purityMixupGroup} #${index + 1} (${cluster.faceIds.length})',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final path in cluster.sampleCropPaths.take(5))
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: CropImage(path: path, fit: BoxFit.cover),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                FilledButton.tonal(
                  onPressed: busy ? null : onSplit,
                  child: Text(l10n.puritySplitToNew),
                ),
                OutlinedButton(
                  onPressed: busy ? null : onReject,
                  child: Text(l10n.purityNotThisPerson),
                ),
                TextButton(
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

class _SweepResultCard extends StatelessWidget {
  const _SweepResultCard({
    required this.result,
    required this.l10n,
    required this.onOpenCollect,
  });

  final FingerprintSweepResult result;
  final AppLocalizations l10n;
  final VoidCallback onOpenCollect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: const Key('fp-sweep-result'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.fingerprintSweepAutoAdded(
              result.autoAddedFaces,
              result.autoLinkedBodies,
            ),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            l10n.fingerprintSweepRemainingSummary(
              result.remainingLikelyFaces + result.remainingToughFaces,
              result.remainingBodyCandidates,
              result.remainingRadarClusters,
            ),
            style: theme.textTheme.bodySmall,
          ),
          if (result.totalRemainingForReview > 0) ...[
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              key: const Key('fp-open-collect'),
              onPressed: onOpenCollect,
              icon: const Icon(Icons.fact_check_outlined),
              label: Text(l10n.fingerprintReviewRemainingButton),
            ),
          ],
        ],
      ),
    );
  }
}
