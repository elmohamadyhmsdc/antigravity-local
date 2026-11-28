import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/selection/selection_collection.dart';
import '../shared/empty_state.dart';
import 'review_action_scope.dart';

class ReviewQueueOption<T> {
  const ReviewQueueOption(this.id, this.label, {this.includes, this.compare});

  final String id, label;
  final bool Function(T)? includes;
  final Comparator<T>? compare;
}

/// Controls and results for one review tab. The data source and case actions
/// belong to the tab; filtering never changes the scope of another queue.
class ReviewQueuePage<T> extends StatefulWidget {
  const ReviewQueuePage({
    super.key,
    required this.id,
    required this.tabIndex,
    required this.title,
    required this.emptyTitle,
    required this.icon,
    required this.data,
    required this.retry,
    required this.idOf,
    required this.summary,
    required this.itemBuilder,
    this.matchesSearch,
    this.options = const [],
    this.defaultOptionLabel,
    this.bulkAction,
    this.selectionActions,
    this.selectionName,
  });

  final String id, title, emptyTitle;
  final int tabIndex;
  final IconData icon;
  final AsyncValue<List<T>> data;
  final VoidCallback retry;
  final Object Function(T) idOf;
  final String Function(List<T>) summary;
  final Widget Function(BuildContext, T) itemBuilder;
  final bool Function(T, String query)? matchesSearch;
  final List<ReviewQueueOption<T>> options;
  final String? defaultOptionLabel;
  final Widget Function(BuildContext, List<T>)? bulkAction;
  final List<CollectionAction<T>> Function(List<T>)? selectionActions;
  final String? selectionName;

  @override
  State<ReviewQueuePage<T>> createState() => _ReviewQueuePageState<T>();
}

class _ReviewQueuePageState<T> extends State<ReviewQueuePage<T>>
    with AutomaticKeepAliveClientMixin<ReviewQueuePage<T>> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  var _searchOpen = false;
  var _selecting = false;
  String? _optionId;

  @override
  bool get wantKeepAlive => _searchOpen || _optionId != null || _selecting;

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changeFilters(VoidCallback change) {
    setState(change);
    updateKeepAlive();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l = AppLocalizations.of(context);
    final source = widget.data.value;
    final query = _search.text.trim().toLowerCase();
    final option = widget.options
        .where((option) => option.id == _optionId)
        .firstOrNull;
    final includes = option?.includes;
    final compare = option?.compare;
    final search = widget.matchesSearch;
    final filtering = query.isNotEmpty || includes != null;
    final List<T> shown;
    if (source == null) {
      shown = [];
    } else if (!filtering && compare == null) {
      shown = source;
    } else {
      shown = [
        for (final item in source)
          if ((includes?.call(item) ?? true) &&
              (query.isEmpty || (search?.call(item, query) ?? true)))
            item,
      ];
      if (compare != null) {
        // A stable tie uses the repository's ordering for items with the same metric.
        final ordered = shown.indexed.toList()
          ..sort((a, b) {
            final result = compare(a.$2, b.$2);
            return result == 0 ? a.$1.compareTo(b.$1) : result;
          });
        for (final (index, entry) in ordered.indexed) {
          shown[index] = entry.$2;
        }
      }
    }
    final positions = {
      for (final (index, item) in shown.indexed) widget.idOf(item): index,
    };
    final summary = source == null ? null : widget.summary(shown);
    final actions = widget.selectionActions;
    final selectionName = widget.selectionName ?? widget.id;
    final hasItems = source?.isNotEmpty == true;

    Widget buildPage(BuildContext context, CollectionSelection<T>? selection) {
      final theme = Theme.of(context);
      final scheme = theme.colorScheme;
      final active = selection?.active ?? false;
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: CustomScrollView(
            key: Key(widget.id),
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                sliver: SliverToBoxAdapter(
                  child: Material(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.title,
                                      key: Key('${widget.id}-heading'),
                                      style: theme.textTheme.titleLarge,
                                    ),
                                    if (summary != null)
                                      Text(
                                        summary,
                                        key: Key('${widget.id}-summary'),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                  ],
                                ),
                              ),
                              if (search != null && hasItems && !active)
                                IconButton(
                                  key: Key('${widget.id}-search-toggle'),
                                  tooltip: l.reviewSearchQueue,
                                  isSelected: _searchOpen,
                                  icon: const Icon(Icons.search),
                                  selectedIcon: const Icon(Icons.search_off),
                                  onPressed: () => _changeFilters(() {
                                    _searchOpen = !_searchOpen;
                                    if (!_searchOpen) _search.clear();
                                  }),
                                ),
                              if (widget.options.isNotEmpty &&
                                  hasItems &&
                                  !active)
                                PopupMenuButton<String>(
                                  key: Key('${widget.id}-options'),
                                  icon: const Icon(Icons.tune),
                                  tooltip:
                                      option?.label ??
                                      widget.defaultOptionLabel ??
                                      l.peopleFilters,
                                  initialValue: option?.id ?? '',
                                  onSelected: (id) => _changeFilters(
                                    () => _optionId = id.isEmpty ? null : id,
                                  ),
                                  itemBuilder: (_) => [
                                    PopupMenuItem(
                                      value: '',
                                      child: Text(
                                        widget.defaultOptionLabel ??
                                            l.reviewSuggestedOrder,
                                      ),
                                    ),
                                    for (final option in widget.options)
                                      PopupMenuItem(
                                        key: Key(
                                          '${widget.id}-option-${option.id}',
                                        ),
                                        value: option.id,
                                        child: Text(option.label),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                          if (option != null)
                            Text(
                              option.label,
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: scheme.primary,
                              ),
                            ),
                          if (_searchOpen && !active) ...[
                            const SizedBox(height: 8),
                            TextField(
                              key: Key('${widget.id}-search'),
                              controller: _search,
                              autofocus: true,
                              onChanged: (_) => _changeFilters(() {}),
                              textInputAction: TextInputAction.search,
                              decoration: InputDecoration(
                                labelText: l.reviewSearchName,
                                prefixIcon: const Icon(Icons.search),
                                suffixIcon: query.isEmpty
                                    ? null
                                    : IconButton(
                                        tooltip: l.clearSearch,
                                        icon: const Icon(Icons.close),
                                        onPressed: () =>
                                            _changeFilters(_search.clear),
                                      ),
                              ),
                            ),
                          ],
                          if (!active &&
                              hasItems &&
                              (selection != null ||
                                  widget.bulkAction != null)) ...[
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (selection != null && shown.isNotEmpty)
                                  TextButton.icon(
                                    key: Key('$selectionName-select'),
                                    onPressed: () {
                                      FocusScope.of(context).unfocus();
                                      selection.begin();
                                    },
                                    icon: const Icon(Icons.checklist, size: 18),
                                    label: Text(l.reviewSelectCases),
                                  ),
                                if (shown.isNotEmpty)
                                  if (widget.bulkAction case final action?)
                                    action(context, shown),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (shown.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  sliver: SliverList.builder(
                    itemCount: shown.length,
                    findChildIndexCallback: (key) =>
                        positions[(key as ValueKey<Object>).value],
                    itemBuilder: (context, index) {
                      final item = shown[index];
                      final card = widget.itemBuilder(context, item);
                      return KeyedSubtree(
                        key: ValueKey<Object>(widget.idOf(item)),
                        child: selection?.tile(item, child: card) ?? card,
                      );
                    },
                  ),
                )
              else
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: source == null && widget.data.isLoading
                      ? ReviewLoadingIndicator(
                          label: l.reviewLoadingSuggestions,
                        )
                      : source == null && widget.data.hasError
                      ? RetryState(onRetry: widget.retry)
                      : EmptyState(
                          icon: filtering && hasItems
                              ? Icons.search_off
                              : widget.icon,
                          title: filtering && hasItems
                              ? l.reviewNoFilteredCases
                              : widget.emptyTitle,
                          actionLabel: filtering && hasItems
                              ? l.reviewResetFilters
                              : null,
                          onAction: filtering && hasItems
                              ? () => _changeFilters(() {
                                  _search.clear();
                                  _optionId = null;
                                })
                              : null,
                        ),
                ),
            ],
          ),
        ),
      );
    }

    if (actions == null) return buildPage(context, null);
    final tabs = DefaultTabController.of(context);
    return ListenableBuilder(
      listenable: tabs,
      builder: (context, _) => SelectionCollection<T>(
        name: selectionName,
        items: shown,
        idOf: widget.idOf,
        actions: actions,
        builder: buildPage,
        showSelectButton: false,
        manageBack: tabs.index == widget.tabIndex,
        onSelectionChanged: (active) {
          _selecting = active;
          updateKeepAlive();
        },
      ),
    );
  }
}
