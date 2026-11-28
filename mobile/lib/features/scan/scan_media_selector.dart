import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/media/scan_scope.dart';
import '../../data/repositories/app_settings.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';

final _videoCountsProvider =
    FutureProvider.autoDispose<Map<VideoDurationLimit, int>>((ref) async {
      final albumIds = ref.watch(
        settingsProvider.select(
          (settings) => jsonEncode(settings.value?.albumIds ?? []),
        ),
      );
      final library = ref.watch(mediaLibraryProvider);
      final counts = {for (final limit in VideoDurationLimit.values) limit: 0};
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      final albums = await ref.watch(albumsProvider.future);
      if (cancelled) return counts;
      final selected = (jsonDecode(albumIds) as List<dynamic>)
          .cast<String>()
          .toSet();
      final all = albums.where(
        (album) => album.isAll && selected.contains(album.id),
      );
      final seen = <String>{};
      await for (final page in library.photos(
        all.isEmpty ? selected : {all.first.id},
      )) {
        if (cancelled) break;
        for (final asset in page) {
          if (asset.kind != 'video' || !seen.add(asset.id)) continue;
          for (final limit in VideoDurationLimit.values) {
            if (limit.includes(asset.durationMs)) {
              counts.update(limit, (count) => count + 1);
            }
          }
        }
      }
      return counts;
    });

String _mediaTypeLabel(AppLocalizations l10n, ScanMediaType type) =>
    switch (type) {
      ScanMediaType.all => l10n.scanMediaAll,
      ScanMediaType.photos => l10n.scanMediaPhotos,
      ScanMediaType.videos => l10n.scanMediaVideos,
    };

class ScanMediaSelector extends ConsumerWidget {
  const ScanMediaSelector({
    super.key,
    required this.settings,
    required this.enabled,
  });

  final SettingsSnapshot settings;
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = Theme.of(context).textTheme;
    final store = ref.read(appSettingsProvider);
    final counts = settings.scanVideos && settings.albumIds.isNotEmpty
        ? ref.watch(_videoCountsProvider)
        : null;
    final values = counts?.asData?.value;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.scanMediaType, style: text.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final type in ScanMediaType.values)
                ChoiceChip(
                  key: Key('scan-media-${type.name}'),
                  label: Text(_mediaTypeLabel(l10n, type)),
                  selected: settings.mediaType == type,
                  onSelected: enabled
                      ? (selected) {
                          if (selected) store.setMediaType(type);
                        }
                      : null,
                ),
            ],
          ),
          if (settings.scanVideos) ...[
            const SizedBox(height: 12),
            Text(l10n.scanVideoLength, style: text.titleSmall),
            if (counts != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.scanVideoCountsScope,
                      style: text.bodySmall,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.scanVideoCountsRefresh,
                    icon: const Icon(Icons.refresh, size: 20),
                    onPressed: counts.isLoading
                        ? null
                        : () => ref.invalidate(_videoCountsProvider),
                  ),
                ],
              )
            else
              const SizedBox(height: 8),
            if (counts?.isLoading == true)
              LinearProgressIndicator(
                semanticsLabel: l10n.scanVideoCountsLoading,
              ),
            if (counts?.hasError == true)
              Text(l10n.scanVideoCountsError, style: text.bodySmall),
            Wrap(
              spacing: 8,
              children: [
                for (final limit in VideoDurationLimit.values)
                  ChoiceChip(
                    key: Key('scan-duration-${limit.name}'),
                    label: Text(_durationLabel(l10n, limit, values?[limit])),
                    selected: settings.videoDurationLimit == limit,
                    onSelected: enabled
                        ? (selected) {
                            if (selected) store.setVideoDurationLimit(limit);
                          }
                        : null,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _durationLabel(
    AppLocalizations l10n,
    VideoDurationLimit limit,
    int? count,
  ) {
    final label = limit == VideoDurationLimit.any
        ? l10n.scanVideoDurationAny
        : l10n.scanVideoDurationUnder(limit.minutes);
    return count == null ? label : l10n.scanVideoDurationCount(label, count);
  }
}
