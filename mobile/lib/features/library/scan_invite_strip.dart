import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/scan/scan_state.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';

class ScanInviteStrip extends ConsumerStatefulWidget {
  const ScanInviteStrip({super.key});

  @override
  ConsumerState<ScanInviteStrip> createState() => _ScanInviteStripState();
}

class _ScanInviteStripState extends ConsumerState<ScanInviteStrip> {
  var _dismissed = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final pending = ref.watch(scanCountsProvider).value?.pending ?? 0;
    final scan = ref.watch(scanProgressProvider).value;
    if (_dismissed ||
        pending == 0 ||
        (scan != null &&
            scan.phase != ScanPhase.idle &&
            scan.phase != ScanPhase.completed)) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Material(
        key: const Key('scan-invite-strip'),
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  l10n.libraryUnanalyzedItems(pending),
                  style: theme.textTheme.labelMedium,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
              TextButton(
                key: const Key('scan-invite-start'),
                onPressed: () => ref.read(scanEngineProvider).start(),
                child: Text(l10n.scanNow),
              ),
              IconButton(
                key: const Key('scan-invite-dismiss'),
                tooltip: l10n.close,
                onPressed: () => setState(() => _dismissed = true),
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
