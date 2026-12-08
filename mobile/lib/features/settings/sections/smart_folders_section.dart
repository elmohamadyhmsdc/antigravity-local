import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/app_localizations.dart';
import '../../../library_providers.dart';

import '../../../data/repositories/app_settings.dart';
import '../../../ui/actions/action_section.dart';
import '../../../ui/scaffolds/sheet_scaffold.dart';
import '../move_without_asking_tile.dart';

class SmartFoldersSection extends ConsumerStatefulWidget {
  const SmartFoldersSection({super.key, this.focused = false});
  final bool focused;

  @override
  ConsumerState<SmartFoldersSection> createState() =>
      _SmartFoldersSectionState();
}

class _SmartFoldersSectionState extends ConsumerState<SmartFoldersSection> {
  bool _cleaningFolders = false;
  Future<void> _pruneEmptyFolders() async {
    final l10n = AppLocalizations.of(context);
    setState(() => _cleaningFolders = true);
    var message = l10n.folderCleanupFailed;
    try {
      final removed = await ref
          .read(personMediaOrganizerProvider)
          .pruneEmptyFolders();
      message = removed == null
          ? l10n.folderCleanupNeedsAccess
          : l10n.folderCleanupResult(removed);
    } catch (_) {
      // Surface the failure and let the user retry from this section.
    } finally {
      if (mounted) {
        setState(() => _cleaningFolders = false);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  String _sharedPolicyTitle(AppLocalizations l10n, SharedFolderPolicy policy) =>
      switch (policy) {
        SharedFolderPolicy.smartShared => l10n.sharedFolderPolicySmartShared,
        SharedFolderPolicy.singleShared => l10n.sharedFolderPolicySingleShared,
        SharedFolderPolicy.primaryOwner => l10n.sharedFolderPolicyPrimaryOwner,
        SharedFolderPolicy.askManually => l10n.sharedFolderPolicyAskManually,
      };

  String _sharedPolicyDescription(
    AppLocalizations l10n,
    SharedFolderPolicy policy,
    int minMedia,
  ) => switch (policy) {
    SharedFolderPolicy.smartShared => l10n.sharedFolderPolicySmartSharedDesc(
      minMedia,
    ),
    SharedFolderPolicy.singleShared => l10n.sharedFolderPolicySingleSharedDesc,
    SharedFolderPolicy.primaryOwner => l10n.sharedFolderPolicyPrimaryOwnerDesc,
    SharedFolderPolicy.askManually => l10n.sharedFolderPolicyAskManuallyDesc,
  };

  Future<void> _chooseSharedFolderPolicy(SettingsSnapshot settings) async {
    final l10n = AppLocalizations.of(context);
    final picked = await SheetScaffold.show<SharedFolderPolicy>(
      context: context,
      builder: (context) => SheetScaffold(
        title: l10n.sharedFolderPolicyTitle,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final policy in SharedFolderPolicy.values)
              ListTile(
                key: Key('settings-shared-policy-${policy.name}'),
                leading: Icon(
                  settings.sharedFolderPolicy == policy
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                title: Text(_sharedPolicyTitle(l10n, policy)),
                subtitle: Text(
                  _sharedPolicyDescription(
                    l10n,
                    policy,
                    settings.sharedPairMinMedia,
                  ),
                ),
                onTap: () => Navigator.pop(context, policy),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      await ref.read(appSettingsProvider).setSharedFolderPolicy(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final settings =
        ref.watch(settingsProvider).value ?? const SettingsSnapshot();
    final settingsStore = ref.read(appSettingsProvider);
    return ActionSection(
      key: const Key('library-organization-section'),
      title: l10n.settingsSmartFolders,
      icon: Icons.drive_file_move_outlined,
      initiallyExpanded: widget.focused,
      subtitle: settings.autoOrganizeEnabled
          ? l10n.settingsFolderSyncOn
          : l10n.settingsFolderSyncOff,
      children: [
        SwitchListTile(
          key: const Key('settings-auto-organize'),
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.sync_alt),
          value: settings.autoOrganizeEnabled,
          title: Text(l10n.autoSyncOrganizedFolders),
          subtitle: Text(l10n.autoSyncOrganizedFoldersHint),
          onChanged: settingsStore.setAutoOrganizeEnabled,
        ),
        ListTile(
          key: const Key('settings-shared-folder-policy'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_shared_outlined),
          title: Text(l10n.sharedFolderPolicyTitle),
          subtitle: Text(_sharedPolicyTitle(l10n, settings.sharedFolderPolicy)),
          onTap: () => _chooseSharedFolderPolicy(settings),
        ),
        SwitchListTile(
          key: const Key('settings-keep-original-names'),
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.badge_outlined),
          value: settings.keepOriginalFilenames,
          title: Text(l10n.keepOriginalFilenamesTitle),
          subtitle: Text(l10n.keepOriginalFilenamesHint),
          onChanged: settingsStore.setKeepOriginalFilenames,
        ),
        const MoveWithoutAskingTile(),
        ListTile(
          key: const Key('settings-prune-empty-folders'),
          contentPadding: EdgeInsets.zero,
          leading: _cleaningFolders
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.folder_off_outlined),
          title: Text(l10n.folderCleanupTitle),
          subtitle: Text(l10n.folderCleanupHint),
          onTap: _cleaningFolders ? null : _pruneEmptyFolders,
        ),
        SwitchListTile(
          key: const Key('settings-save-sidecar'),
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.description_outlined),
          value: settings.saveSidecarEnabled,
          title: Text(l10n.saveSidecarMetadata),
          subtitle: Text(l10n.saveSidecarMetadataHint),
          onChanged: settingsStore.setSaveSidecarEnabled,
        ),
      ],
    );
  }
}
