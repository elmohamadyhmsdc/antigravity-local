import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/app_localizations.dart';
import '../chrome/status_badge_button.dart';

class TabRootScaffold extends StatelessWidget {
  const TabRootScaffold({
    super.key,
    required this.title,
    required this.body,
    this.primaryAction,
    this.bottom,
    this.floatingActionButton,
    this.bottomNavigationBar,
    this.onSettingsTap,
  });

  final Widget title;
  final Widget body;
  final Widget? primaryAction;
  final PreferredSizeWidget? bottom;
  final Widget? floatingActionButton;
  final Widget? bottomNavigationBar;
  final VoidCallback? onSettingsTap;

  @override
  Widget build(BuildContext context) {
    assert(() {
      if (primaryAction is PopupMenuButton) {
        throw FlutterError(
          'TabRootScaffold prohibits overflow menus (⋮). Use in-context sheets instead.',
        );
      }
      return true;
    }(), 'TabRootScaffold assertion');

    final l10n =
        Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        lookupAppLocalizations(const Locale('en'));
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: title,
        titleTextStyle: theme.textTheme.titleLarge?.copyWith(
          color: theme.colorScheme.onSurface,
          fontSize: 22,
          fontWeight: FontWeight.w700,
        ),
        actions: [
          ?primaryAction,
          if (GoRouter.maybeOf(context) != null) const StatusBadgeButton(),
          IconButton(
            key: const Key('tab-root-settings'),
            visualDensity: VisualDensity.compact,
            tooltip: l10n.settings,
            icon: const Icon(Icons.settings_outlined, size: 22),
            onPressed: onSettingsTap ?? () => context.push('/settings'),
          ),
        ],
        bottom: bottom,
      ),
      body: body,
      bottomNavigationBar: bottomNavigationBar,
      floatingActionButton: floatingActionButton,
    );
  }
}
