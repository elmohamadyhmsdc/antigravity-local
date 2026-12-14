import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../chrome/control_center_sheet.dart';
import 'activity_presentation.dart';
import 'activity_state_provider.dart';

/// The global activity pill shown above navigation on root screens or hosted
/// at the bottom of interior screens. Tapping opens Control Center.
class ActivityPill extends ConsumerWidget {
  const ActivityPill({super.key, this.onTap, this.enabled = true});

  final VoidCallback? onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(activityStateProvider);
    if (state.isIdle) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final l10n =
        Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        lookupAppLocalizations(const Locale('en'));
    final label = activityLabel(l10n, state);
    final icon = switch (state) {
      ActivityScanning() => Icons.sync,
      ActivityBackgroundScan() => Icons.document_scanner_outlined,
      ActivityJob() => Icons.auto_awesome,
      ActivityUpgrade() => Icons.upgrade,
      ActivityOrganizing() => Icons.auto_fix_high,
      ActivityLibraryUpdate() => Icons.sync,
      ActivityMultiple() => Icons.layers_outlined,
      ActivityFailed() => Icons.error_outline,
      ActivityIdle() => Icons.history,
    };
    final progress = switch (state) {
      ActivityScanning(:final progress) ||
      ActivityJob(:final progress) ||
      ActivityUpgrade(:final progress) => progress,
      ActivityOrganizing(:final progress) => progress.fraction,
      ActivityLibraryUpdate(:final progress) => progress,
      ActivityBackgroundScan(:final progress) => progress,
      _ => null,
    };

    return SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Material(
          key: const Key('activity-pill'),
          color: colorScheme.surfaceContainer,
          elevation: 3,
          shadowColor: Colors.black.withValues(alpha: 0.3),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: state is ActivityFailed
                  ? colorScheme.error.withValues(alpha: 0.6)
                  : colorScheme.primary.withValues(alpha: 0.28),
              width: 0.8,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(24),
            onTap: enabled
                ? () {
                    if (onTap != null) {
                      onTap!();
                    } else {
                      ControlCenterSheet.show(context);
                    }
                  }
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconTheme(
                    data: IconThemeData(
                      color: state is ActivityFailed
                          ? colorScheme.error
                          : colorScheme.primary,
                    ),
                    child: Icon(icon, size: 18),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: state is ActivityFailed
                            ? colorScheme.error
                            : colorScheme.onSurface,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                  if (progress != null) ...[
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 40,
                      child: LinearProgressIndicator(
                        value: progress.clamp(0, 1),
                        minHeight: 3,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
