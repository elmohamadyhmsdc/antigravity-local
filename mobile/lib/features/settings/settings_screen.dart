import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../core/router.dart';
import '../../data/repositories/app_settings.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../providers.dart';
import '../../ui/activity/activity_state_provider.dart';
import '../../ui/settings/setting_group.dart';
import '../../ui/settings/setting_tile.dart';
import '../../ui/settings/settings_scaffold.dart';

/// S1 — Settings Hub screen.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final session = ref.watch(sessionProvider);
    final settings =
        ref.watch(settingsProvider).value ?? const SettingsSnapshot();
    final activeCount = ref.watch(activeTasksProvider).length;

    final lastBackup = settings.lastBackupAt;
    final lastBackupLabel = lastBackup == null
        ? l10n.neverBackedUp
        : l10n.lastBackup(DateFormat.yMMMd().add_jm().format(lastBackup));

    return SettingsScaffold(
      title: l10n.settings,
      children: [
        SettingGroup(
          title: l10n.settingsPcEngine,
          children: [
            SettingTile.nav(
              key: const Key('settings-pc'),
              leading: const Icon(Icons.computer_outlined),
              title: session?.name ?? l10n.notPaired,
              subtitle: session == null
                  ? null
                  : '${session.host}:${session.port}',
              onTap: () => context.push(Routes.settingsComputer),
            ),
            SettingTile.nav(
              key: const Key('settings-activity'),
              leading: const Icon(Icons.show_chart),
              title: l10n.settingsActivity,
              subtitle: l10n.settingsActivityHint,
              trailing: activeCount > 0
                  ? Badge.count(
                      count: activeCount,
                      backgroundColor: Theme.of(context).colorScheme.primary,
                    )
                  : null,
              onTap: () => context.push(Routes.activity),
            ),
          ],
        ),

        SettingGroup(
          title: l10n.settingsScanAlbums,
          children: [
            SettingTile.nav(
              key: const Key('settings-library'),
              leading: const Icon(Icons.photo_library_outlined),
              title: l10n.settingsLibrarySection,
              subtitle: l10n.sourcesTitle,
              onTap: () =>
                  context.push('${Routes.settingsLibrary}?section=scan'),
            ),
          ],
        ),

        SettingGroup(
          title: l10n.settingsSmartFolders,
          children: [
            SettingTile.nav(
              key: const Key('settings-smart-folders'),
              leading: const Icon(Icons.folder_copy_outlined),
              title: l10n.peopleOrganize,
              subtitle: l10n.autoSyncOrganizedFolders,
              onTap: () => context.push(Routes.settingsFolders),
            ),
          ],
        ),
        SettingGroup(
          title: l10n.settingsPrivacyBackup,
          children: [
            SettingTile.nav(
              key: const Key('settings-privacy'),
              leading: const Icon(Icons.lock_outline),
              title: l10n.appLockTitle,
              onTap: () => context.push(Routes.settingsPrivacy),
            ),
            SettingTile.nav(
              key: const Key('settings-storage'),
              leading: const Icon(Icons.storage_outlined),
              title: l10n.storageTitle,
              onTap: () => context.push(Routes.settingsStorage),
            ),
            SettingTile.nav(
              key: const Key('settings-backup'),
              leading: const Icon(Icons.backup_outlined),
              title: l10n.backupTitle,
              subtitle: lastBackupLabel,
              onTap: () => context.push(Routes.settingsBackup),
            ),
            SettingTile.nav(
              key: const Key('settings-background'),
              leading: const Icon(Icons.battery_charging_full),
              title: l10n.backgroundTitle,
              subtitle: l10n.backgroundSettingsHint,
              onTap: () => context.push(Routes.settingsBackground),
            ),
          ],
        ),

        SettingGroup(
          title: l10n.settingsMaintenance,
          children: [
            SettingTile.nav(
              key: const Key('settings-maintenance'),
              leading: const Icon(Icons.build_outlined),
              title: l10n.settingsMaintenance,
              subtitle: l10n.settingsMaintenanceHint,
              onTap: () => context.push(Routes.settingsMaintenance),
            ),
            SettingTile.nav(
              leading: const Icon(Icons.info_outline),
              title: l10n.appTitle,
              trailing: const SizedBox.shrink(),
            ),
            SettingTile.action(
              leading: const Icon(Icons.description_outlined),
              title: l10n.settingsLicenses,
              onTap: () => showLicensePage(
                context: context,
                applicationName: l10n.appTitle,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
