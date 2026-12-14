import 'package:flutter/services.dart';

/// One device photo or video targeted for Android Trash or permanent deletion.
class MediaDeleteTarget {
  const MediaDeleteTarget({
    required this.assetId,
    required this.kind,
    this.mediaId,
  });

  final String assetId;
  final String kind; // 'photo' | 'video'
  final int? mediaId;
}

/// Outcome of an Android MediaStore Trash or permanent delete operation.
class MediaDeleteResult {
  const MediaDeleteResult({
    this.deletedAssetIds = const [],
    this.cancelled = false,
    this.error,
  });

  final List<String> deletedAssetIds;
  final bool cancelled;
  final String? error;

  bool get hasDeleted => deletedAssetIds.isNotEmpty;
}

/// Native bridge for Android MediaStore Trash / permanent delete and file sizes.
abstract interface class MediaDeleteBridge {
  Future<MediaDeleteResult> trashMedia(List<MediaDeleteTarget> targets);

  Future<MediaDeleteResult> deleteMediaPermanently(
    List<MediaDeleteTarget> targets,
  );

  Future<Map<String, int>> queryMediaSizes(List<MediaDeleteTarget> targets);
}

class MethodChannelMediaDeleteBridge implements MediaDeleteBridge {
  const MethodChannelMediaDeleteBridge();

  static const channel = MethodChannel('antigravity/media_delete');

  @override
  Future<MediaDeleteResult> trashMedia(List<MediaDeleteTarget> targets) =>
      _invokeDelete('trashMedia', targets);

  @override
  Future<MediaDeleteResult> deleteMediaPermanently(
    List<MediaDeleteTarget> targets,
  ) => _invokeDelete('deleteMediaPermanently', targets);

  Future<MediaDeleteResult> _invokeDelete(
    String method,
    List<MediaDeleteTarget> targets,
  ) async {
    if (targets.isEmpty) return const MediaDeleteResult();
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(method, {
        'ids': [for (final t in targets) t.assetId],
        'kinds': [for (final t in targets) t.kind],
      });
      if (raw == null) {
        return const MediaDeleteResult(cancelled: true);
      }
      final cancelled = raw['cancelled'] == true;
      final deletedIds = (raw['deletedIds'] as List<Object?>? ?? const [])
          .whereType<String>()
          .toList();
      return MediaDeleteResult(
        deletedAssetIds: deletedIds,
        cancelled: cancelled,
        error: raw['error'] as String?,
      );
    } on PlatformException catch (error) {
      return MediaDeleteResult(error: error.message ?? error.code);
    } on MissingPluginException {
      return const MediaDeleteResult(
        error: 'Media deletion is unavailable on this platform.',
      );
    }
  }

  @override
  Future<Map<String, int>> queryMediaSizes(
    List<MediaDeleteTarget> targets,
  ) async {
    if (targets.isEmpty) return const {};
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(
        'queryMediaSizes',
        {
          'ids': [for (final t in targets) t.assetId],
          'kinds': [for (final t in targets) t.kind],
        },
      );
      if (raw == null) return const {};
      final out = <String, int>{};
      for (final entry in raw.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is num) {
          out[key] = value.toInt();
        }
      }
      return out;
    } on PlatformException {
      return const {};
    } on MissingPluginException {
      return const {};
    }
  }
}
