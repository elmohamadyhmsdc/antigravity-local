import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/api/dtos/external_backup.dart';
import '../../data/api/external_backup_api.dart';
import '../../data/db/app_database.dart';
import '../../domain/backup/external_backup_engine.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';

class ExternalBackupScreen extends ConsumerStatefulWidget {
  const ExternalBackupScreen({super.key});

  @override
  ConsumerState<ExternalBackupScreen> createState() =>
      _ExternalBackupScreenState();
}

class _ExternalBackupScreenState extends ConsumerState<ExternalBackupScreen> {
  static const _standardRoot = ExternalBackupApi.defaultRoot;
  final _root = TextEditingController(text: _standardRoot);
  String _driveQuery = _standardRoot;
  String? _letter;
  var _includeDbBackup = false;
  var _submitting = false;
  Timer? _rootEdit;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await ref.read(externalBackupEngineProvider).recoverInterrupted();
    } on Object catch (error) {
      _presentError(error);
    }
  }

  void _presentError(Object error) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('$error')));
    });
  }

  @override
  void dispose() {
    _rootEdit?.cancel();
    _root.dispose();
    super.dispose();
  }

  String get _rootName => _root.text.trim();
  bool get _validRoot =>
      _rootName.isNotEmpty &&
      _rootName.length <= 255 &&
      !_rootName.endsWith('.') &&
      !RegExp(r'[\x00-\x1f/\\:*?"<>|]').hasMatch(_rootName) &&
      !RegExp(
        r'^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(COM|LPT)[1-9¹²³])$',
        caseSensitive: false,
      ).hasMatch(_rootName.split('.').first.trimRight());

  void _refresh() {
    if (!_validRoot) return;
    _rootEdit?.cancel();
    final root = _rootName;
    if (_driveQuery == root) {
      ref.invalidate(externalBackupDrivesProvider(root));
    } else {
      setState(() => _driveQuery = root);
    }
  }

  void _editRoot(String _) {
    setState(() {});
    _rootEdit?.cancel();
    if (_validRoot) {
      _rootEdit = Timer(const Duration(milliseconds: 350), _refresh);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _submitting = true);
    try {
      await action();
    } on Object catch (error) {
      _presentError(error);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final engine = ref.watch(externalBackupEngineProvider);
    final session = ref.watch(sessionProvider);
    final state = ref.watch(serverStatusProvider).value;
    final online =
        session != null && (state is ServerReady || state is ServerBusy);
    final driveState = online
        ? ref.watch(externalBackupDrivesProvider(_driveQuery))
        : null;
    final drives = driveState?.value ?? const <BackupDrive>[];
    final selected = drives
        .where((drive) => drive.letter == _letter)
        .firstOrNull;
    final driveError = driveState?.hasError ?? false;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.externalBackupTitle)),
      body: ValueListenableBuilder<ExternalBackupSnapshot>(
        valueListenable: engine.snapshot,
        builder: (context, snapshot, _) {
          final run = snapshot.run;
          final busy = snapshot.busy;
          final paused = run?.status == 'paused' && !busy;
          final samePc = run?.serverId == session?.serverId;
          final sameDestination =
              samePc &&
              run?.driveLetter == selected?.letter &&
              run?.rootFolder.toLowerCase() == _rootName.toLowerCase();
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            children: [
              if (!online)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(l10n.externalBackupOffline),
                ),
              if (run != null) ...[
                _progressCard(context, engine, snapshot, run, online && samePc),
                if (online && paused && !samePc)
                  Text(l10n.externalBackupWrongPc),
                const SizedBox(height: 20),
              ],
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.externalBackupDestination,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.externalBackupRefresh,
                    onPressed: online && !busy && _validRoot ? _refresh : null,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              TextField(
                key: const Key('external-backup-root'),
                controller: _root,
                enabled: !busy && !_submitting,
                onChanged: _editRoot,
                decoration: InputDecoration(
                  labelText: l10n.externalBackupRoot,
                  errorText: _validRoot ? null : l10n.externalBackupInvalidRoot,
                ),
              ),
              const SizedBox(height: 12),
              if (driveState?.isLoading ?? false)
                const LinearProgressIndicator()
              else if (driveError)
                Text(driveState!.error.toString())
              else if (online && drives.isEmpty)
                Text(l10n.externalBackupNoDrives),
              RadioGroup<String>(
                groupValue: _letter,
                onChanged: (letter) => setState(() => _letter = letter),
                child: Column(
                  children: [
                    for (final drive in drives)
                      _DriveTile(drive: drive, enabled: !busy && !_submitting),
                  ],
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _includeDbBackup,
                onChanged: busy || _submitting
                    ? null
                    : (enabled) => setState(() => _includeDbBackup = enabled),
                title: Text(l10n.externalBackupDatabase),
                subtitle: Text(l10n.externalBackupDatabaseDetail),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const Key('external-backup-start'),
                onPressed:
                    online &&
                        !busy &&
                        !_submitting &&
                        (!paused || !sameDestination) &&
                        !driveError &&
                        selected != null &&
                        _validRoot &&
                        _driveQuery == _rootName
                    ? () => _run(
                        () => engine.startNewRun(
                          drive: selected,
                          rootFolder: _rootName,
                          includeDbBackup: _includeDbBackup,
                        ),
                      )
                    : null,
                icon: const Icon(Icons.backup_outlined),
                label: Text(l10n.externalBackupStart),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _progressCard(
    BuildContext context,
    ExternalBackupEngine engine,
    ExternalBackupSnapshot state,
    ExternalBackupRunRow run,
    bool available,
  ) {
    final l10n = AppLocalizations.of(context);
    final failed = state.counts['failed'] ?? 0;
    final unreadable = state.counts['unreadable_device'] ?? 0;
    final heading = switch (run.status) {
      'running' => l10n.externalBackupRunning,
      'paused' => l10n.externalBackupPaused,
      'completed_with_errors' => l10n.externalBackupFinishedErrors,
      _ => l10n.externalBackupFinished,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(heading, style: Theme.of(context).textTheme.titleLarge),
            Text('${run.driveLetter}:\\${run.rootFolder}'),
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: !run.enumerated && state.busy
                  ? null
                  : run.totalItems == 0
                  ? 0
                  : (state.processed / run.totalItems).clamp(0, 1).toDouble(),
            ),
            const SizedBox(height: 8),
            Text(l10n.externalBackupProgress(state.processed, run.totalItems)),
            Text(
              [
                l10n.externalBackupBytes(_size(context, state.bytes)),
                if (state.bytesPerSecond > 0)
                  l10n.externalBackupSpeed(
                    _size(context, state.bytesPerSecond.round()),
                  ),
              ].join(' · '),
            ),
            if (state.currentFile case final current?)
              Text(current, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (run.lastError case final reason?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  reason,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final (label, key) in [
                    (l10n.externalBackupVerified, 'verified'),
                    (l10n.externalBackupSkipped, 'skipped'),
                    (l10n.externalBackupRelocated, 'relocated'),
                  ])
                    Chip(label: Text('$label · ${state.counts[key] ?? 0}')),
                  ActionChip(
                    key: const Key('external-backup-inspect-failed'),
                    label: Text('${l10n.externalBackupFailed} · $failed'),
                    onPressed: () => _inspect(engine, run.id, 'failed'),
                  ),
                  ActionChip(
                    label: Text(
                      '${l10n.externalBackupUnreadable} · $unreadable',
                    ),
                    onPressed: () =>
                        _inspect(engine, run.id, 'unreadable_device'),
                  ),
                ],
              ),
            ),
            if (state.busy)
              OutlinedButton(
                onPressed: engine.pause,
                child: Text(l10n.externalBackupPause),
              )
            else if (run.status == 'paused')
              FilledButton(
                key: const Key('external-backup-resume'),
                onPressed: available && !_submitting
                    ? () => _run(() => engine.resumeRun(run.id))
                    : null,
                child: Text(l10n.externalBackupResume),
              ),
            if (!state.busy &&
                !const ['paused', 'running'].contains(run.status) &&
                failed > 0)
              OutlinedButton(
                onPressed: available && !_submitting
                    ? () => _run(() => engine.retryFailed(run.id))
                    : null,
                child: Text(l10n.externalBackupRetry(failed)),
              ),
          ],
        ),
      ),
    );
  }

  void _inspect(ExternalBackupEngine engine, String runId, String status) {
    final pending = engine.inspect(runId, status);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.72,
          child: _BackupInspector(
            engine: engine,
            runId: runId,
            initial: status,
            initialItems: pending,
            onRetry: () {
              Navigator.pop(context);
              unawaited(_run(() => engine.retryFailed(runId)));
            },
          ),
        ),
      ),
    );
  }
}

class _DriveTile extends StatelessWidget {
  const _DriveTile({required this.drive, required this.enabled});
  final BackupDrive drive;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final volume = '${drive.letter}:';
    final used = drive.totalBytes <= 0
        ? 0.0
        : (1 - drive.freeBytes / drive.totalBytes).clamp(0.0, 1.0).toDouble();
    return Card(
      child: RadioListTile<String>(
        value: drive.letter,
        enabled: enabled,
        title: Text(drive.label.isEmpty ? volume : '$volume  ${drive.label}'),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.externalBackupSpace(
                _size(context, drive.freeBytes),
                _size(context, drive.totalBytes),
              ),
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: used),
            Wrap(
              spacing: 8,
              children: [
                if (drive.fileSystem.isNotEmpty)
                  Chip(label: Text(drive.fileSystem)),
                if (drive.isSystem)
                  Chip(label: Text(l10n.externalBackupSystem)),
                if (drive.hasExistingBackup)
                  Chip(label: Text(l10n.externalBackupExisting)),
              ],
            ),
            if (drive.maxFileBytes != null) Text(l10n.externalBackupFat32),
          ],
        ),
      ),
    );
  }
}

class _BackupInspector extends ConsumerStatefulWidget {
  const _BackupInspector({
    required this.engine,
    required this.runId,
    required this.initial,
    required this.initialItems,
    required this.onRetry,
  });

  final ExternalBackupEngine engine;
  final String runId, initial;
  final Future<List<ExternalBackupItemRow>> initialItems;
  final VoidCallback onRetry;

  @override
  ConsumerState<_BackupInspector> createState() => _BackupInspectorState();
}

class _BackupInspectorState extends ConsumerState<_BackupInspector> {
  late String _status = widget.initial;
  late Future<List<ExternalBackupItemRow>> _items = widget.initialItems;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final status = ref.watch(serverStatusProvider).value;
    final session = ref.watch(sessionProvider);
    return Column(
      children: [
        SegmentedButton<String>(
          segments: [
            ButtonSegment(
              value: 'failed',
              label: Text(l10n.externalBackupFailed),
            ),
            ButtonSegment(
              value: 'unreadable_device',
              label: Text(l10n.externalBackupUnreadable),
            ),
          ],
          selected: {_status},
          onSelectionChanged: (selection) => setState(() {
            _status = selection.single;
            _items = widget.engine.inspect(widget.runId, _status);
          }),
        ),
        Expanded(
          child: FutureBuilder<List<ExternalBackupItemRow>>(
            future: _items,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(child: Text('${snapshot.error}'));
              }
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              final items = snapshot.data ?? const [];
              if (items.isEmpty) {
                return Center(child: Text(l10n.externalBackupNoDetails));
              }
              return ValueListenableBuilder<ExternalBackupSnapshot>(
                valueListenable: widget.engine.snapshot,
                builder: (context, active, _) {
                  final run = active.run;
                  final canRetry =
                      _status == 'failed' &&
                      !active.busy &&
                      run?.serverId == session?.serverId &&
                      session != null &&
                      run?.id == widget.runId &&
                      run?.status != 'paused' &&
                      (status is ServerReady || status is ServerBusy);
                  return Column(
                    children: [
                      Expanded(
                        child: ListView.builder(
                          itemCount: items.length,
                          itemBuilder: (context, index) {
                            final item = items[index];
                            return ListTile(
                              title: Text(item.fileName),
                              subtitle: Text(
                                [
                                  ?item.originalRelPath,
                                  ?item.lastError,
                                ].join('\n'),
                              ),
                            );
                          },
                        ),
                      ),
                      if (_status == 'failed')
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: FilledButton(
                            onPressed: canRetry ? widget.onRetry : null,
                            child: Text(l10n.externalBackupRetry(items.length)),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

String _size(BuildContext context, int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final number = NumberFormat.decimalPatternDigits(
    locale: Localizations.localeOf(context).toLanguageTag(),
    decimalDigits: unit == 0 ? 0 : 1,
  ).format(value);
  return '$number ${units[unit]}';
}
