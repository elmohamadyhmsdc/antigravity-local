import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../l10n/app_localizations.dart';
import '../../providers.dart';
import '../activity/activity_state_provider.dart';
import 'control_center_sheet.dart';

({String label, Color dot}) pcStatusPresentation(
  AppLocalizations l10n,
  ServerStatus? status, {
  required bool paired,
}) {
  if (!paired) {
    return (label: l10n.notPaired, dot: AppSurfaceTokens.statusOffline);
  }
  return switch (status) {
    ServerReady() => (
      label: l10n.controlPcReady,
      dot: AppSurfaceTokens.statusReady,
    ),
    ServerBusy() => (
      label: l10n.controlPcBusy,
      dot: AppSurfaceTokens.statusBusy,
    ),
    ServerOffline() || ServerRevoked() => (
      label: l10n.controlPcOffline,
      dot: AppSurfaceTokens.statusOffline,
    ),
    _ => (label: l10n.controlPcChecking, dot: AppSurfaceTokens.statusOffline),
  };
}

class StatusBadgeButton extends ConsumerWidget {
  const StatusBadgeButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n =
        Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        lookupAppLocalizations(const Locale('en'));
    final paired = ref.watch(sessionProvider) != null;
    final status = pcStatusPresentation(
      l10n,
      paired ? ref.watch(serverStatusProvider).value : null,
      paired: paired,
    );
    final activity = ref.watch(activityStateProvider);
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      key: const Key('tab-root-control-center'),
      tooltip: '${l10n.controlCenter} · ${status.label}',
      onPressed: () => ControlCenterSheet.show(context),
      icon: DecoratedBox(
        decoration: ShapeDecoration(
          shape: StadiumBorder(
            side: activity.isIdle
                ? BorderSide.none
                : BorderSide(color: scheme.primary.withValues(alpha: 0.45)),
          ),
          color: scheme.surfaceContainer,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.computer_rounded, size: 16),
              const SizedBox(width: 5),
              Icon(Icons.circle, size: 7, color: status.dot),
            ],
          ),
        ),
      ),
    );
  }
}
