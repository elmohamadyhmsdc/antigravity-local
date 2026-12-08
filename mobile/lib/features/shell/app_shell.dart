import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';
import '../../ui/activity/activity_pill.dart';

/// Bottom navigation shell: Photos, People, Search, Studio.
/// Hosts [ActivityPill] directly above the [NavigationBar].
class AppShell extends ConsumerWidget {
  const AppShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;

    final l10n = AppLocalizations.of(context);
    final reviewCount = ref.watch(reviewCountsProvider).value?.total ?? 0;

    Widget peopleIcon(IconData icon) => Badge(
      isLabelVisible: reviewCount > 0,
      label: reviewCount > 0
          ? Text(reviewCount > 99 ? '99+' : '$reviewCount')
          : null,
      child: Icon(icon),
    );

    return Scaffold(
      body: navigationShell,
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.6),
              width: 0.5,
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedSize(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              alignment: Alignment.bottomCenter,
              child: const ActivityPill(),
            ),
            NavigationBar(
              selectedIndex: navigationShell.currentIndex,
              onDestinationSelected: (index) =>
                  navigationShell.goBranch(index, initialLocation: false),
              destinations: [
                NavigationDestination(
                  icon: const Icon(Icons.photo_library_outlined),
                  selectedIcon: const Icon(Icons.photo_library_rounded),
                  label: l10n.tabPhotos,
                ),
                NavigationDestination(
                  icon: peopleIcon(Icons.people_outline_rounded),
                  selectedIcon: peopleIcon(Icons.people_rounded),
                  label: l10n.navPeople,
                ),
                NavigationDestination(
                  icon: const Icon(Icons.search_rounded),
                  selectedIcon: const Icon(Icons.saved_search_rounded),
                  label: l10n.navSearch,
                ),
                NavigationDestination(
                  icon: const Icon(Icons.auto_awesome_outlined),
                  selectedIcon: const Icon(Icons.auto_awesome_rounded),
                  label: l10n.studioTitle,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
