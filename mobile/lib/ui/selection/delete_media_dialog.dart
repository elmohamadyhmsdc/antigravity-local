import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/platform/media_delete_channel.dart';
import '../../features/library/native_gallery.dart';
import '../../l10n/app_localizations.dart';
import '../../library_providers.dart';

/// Formats a byte count into a readable MB / GB / KB label.
String formatMediaBytes(int bytes) {
  if (bytes >= 1073741824) {
    return '${(bytes / 1073741824).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1048576) {
    return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

/// Shows a Material 3 confirmation dialog defaulting to 30-day Android Trash
/// with an explicit opt-in switch to delete permanently, executes the deletion,
/// refreshes active gallery state, and reports the result via SnackBar.
Future<MediaDeleteResult> confirmAndDeleteMedia(
  BuildContext context,
  WidgetRef ref,
  List<MediaDeleteTarget> targets, {
  int? totalBytes,
  bool initialPermanent = false,
  bool showFeedback = true,
}) async {
  final seen = <String>{};
  final unique = [
    for (final target in targets)
      if (seen.add(target.assetId)) target,
  ];
  if (unique.isEmpty) return const MediaDeleteResult();

  final photos = unique.where((t) => t.kind == 'photo').length;
  final videos = unique.where((t) => t.kind == 'video').length;
  final breakdown = switch ((photos, videos)) {
    (final p, final v) when p > 0 && v > 0 =>
      '$p ${p == 1 ? 'photo' : 'photos'}, $v ${v == 1 ? 'video' : 'videos'}',
    (_, final v) when v > 0 => '$v ${v == 1 ? 'video' : 'videos'}',
    (final p, _) => '$p ${p == 1 ? 'photo' : 'photos'}',
  };
  final summary = totalBytes != null && totalBytes > 0
      ? '$breakdown · ${formatMediaBytes(totalBytes)}'
      : breakdown;
  final cancelLabel =
      Localizations.of<AppLocalizations>(context, AppLocalizations)?.cancel ??
      'Cancel';

  var permanent = initialPermanent;
  final permanentChoice = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        final theme = Theme.of(dialogContext);
        final scheme = theme.colorScheme;
        return AlertDialog(
          icon: Icon(
            permanent ? Icons.delete_forever_outlined : Icons.delete_outline,
            color: permanent ? scheme.error : scheme.primary,
          ),
          title: Text(
            'Delete ${unique.length == 1 ? '1 item' : '${unique.length} items'}?',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                summary,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                permanent
                    ? 'Selected items will be permanently removed from your device and cannot be recovered.'
                    : 'Items are moved to Android Trash and can be restored for 30 days.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: permanent ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                key: const Key('delete-media-permanent-toggle'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Delete permanently (skip Trash)'),
                value: permanent,
                onChanged: (value) => setDialogState(() => permanent = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              key: const Key('delete-media-cancel'),
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(cancelLabel),
            ),
            FilledButton(
              key: const Key('delete-media-confirm'),
              style: permanent
                  ? FilledButton.styleFrom(
                      backgroundColor: scheme.error,
                      foregroundColor: scheme.onError,
                    )
                  : null,
              onPressed: () => Navigator.pop(dialogContext, permanent),
              child: Text(permanent ? 'Delete permanently' : 'Move to Trash'),
            ),
          ],
        );
      },
    ),
  );

  if (permanentChoice == null || !context.mounted) {
    return const MediaDeleteResult(cancelled: true);
  }

  final result = await ref
      .read(mediaDeleteServiceProvider)
      .deleteTargets(unique, permanent: permanentChoice);

  if (result.hasDeleted) {
    final galleryState = ref.read(nativeGalleryProvider);
    if (galleryState.assets.isNotEmpty || galleryState.albumId != null) {
      unawaited(ref.read(nativeGalleryProvider.notifier).refresh());
    }
  }

  if (showFeedback && context.mounted) {
    final messenger = ScaffoldMessenger.of(context);
    if (result.error != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(result.error!)));
    } else if (!result.cancelled && result.hasDeleted) {
      final count = result.deletedAssetIds.length;
      final noun = count == 1 ? 'item' : 'items';
      final message = permanentChoice
          ? 'Deleted $count $noun permanently'
          : 'Moved $count $noun to Trash';
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  return result;
}
