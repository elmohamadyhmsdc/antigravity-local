import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../shared/screen_layout.dart';
import 'sections/albums_and_scan_section.dart';
import 'sections/maintenance_section.dart';
import 'sections/smart_folders_section.dart';

enum LibrarySettingsPage { all, scan, folders, maintenance }

class LibrarySettingsScreen extends ConsumerWidget {
  const LibrarySettingsScreen({super.key, this.page = LibrarySettingsPage.all});
  final LibrarySettingsPage page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final showScan =
        page == LibrarySettingsPage.all || page == LibrarySettingsPage.scan;
    final haveAlbums =
        (ref.watch(settingsProvider).value?.albumIds.isNotEmpty ?? false);
    final scanning = ref.watch(scanProgressProvider).value?.isActive == true;
    final title = switch (page) {
      LibrarySettingsPage.all => l10n.settingsLibrarySection,
      LibrarySettingsPage.scan => l10n.settingsScanAlbums,
      LibrarySettingsPage.folders => l10n.settingsSmartFolders,
      LibrarySettingsPage.maintenance => l10n.settingsMaintenance,
    };
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      bottomNavigationBar: showScan
          ? StickyActionBar(
              child: FilledButton.icon(
                key: const Key('scan-start'),
                icon: const Icon(Icons.play_arrow),
                label: Text(haveAlbums ? l10n.scanNow : l10n.chooseAlbumsFirst),
                onPressed: scanning || !haveAlbums
                    ? null
                    : () => ref.read(scanEngineProvider).start(),
              ),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (showScan) const AlbumsAndScanSection(),
          if (page == LibrarySettingsPage.all ||
              page == LibrarySettingsPage.folders)
            SmartFoldersSection(focused: page == LibrarySettingsPage.folders),
          if (page == LibrarySettingsPage.all ||
              page == LibrarySettingsPage.maintenance)
            MaintenanceSection(
              focused: page == LibrarySettingsPage.maintenance,
              includeUpgrades: page == LibrarySettingsPage.all,
            ),
        ],
      ),
    );
  }
}
