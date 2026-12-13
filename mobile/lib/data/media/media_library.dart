import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:photo_manager/photo_manager.dart';

/// One album (MediaStore bucket) the user can choose to scan.
class AlbumInfo {
  const AlbumInfo({
    required this.id,
    required this.name,
    required this.count,
    this.isAll = false,
  });

  final String id;
  final String name;
  final int count;
  final bool isAll; // the "all photos" pseudo album
}

/// One photo as MediaStore describes it. `modifiedAt`/`takenAt` are epoch milliseconds.
class AssetInfo {
  const AssetInfo({
    required this.id,
    required this.width,
    required this.height,
    required this.modifiedAt,
    required this.takenAt,
    this.kind = 'photo',
    this.durationMs,
    this.illustrated = false,
    this.studioGenerated = false,
  });

  final String id;
  final int width;
  final int height;
  final int modifiedAt;
  final int takenAt;
  final String kind;
  final int? durationMs;

  /// In an album the user marked as anime/cartoon.
  final bool illustrated;
  final bool studioGenerated;

  AssetInfo withIllustrated(bool value) => AssetInfo(
    id: id,
    width: width,
    height: height,
    modifiedAt: modifiedAt,
    takenAt: takenAt,
    kind: kind,
    durationMs: durationMs,
    illustrated: value,
    studioGenerated: studioGenerated,
  );

  /// The scan's "did this file change?" signature: modified time + pixel size. (File size would
  /// need opening every file; an edit changes the modified time anyway.)
  bool sameSignatureAs({
    required int modifiedAt,
    required int width,
    required int height,
  }) =>
      this.modifiedAt == modifiedAt &&
      this.width == width &&
      this.height == height;
}

/// What the scan needs from the phone's photo library. Originals are only ever *read*: nothing is
/// copied into the app; the thing sent to the PC is a downscaled JPEG that exists in memory only.
abstract interface class MediaLibrary {
  Future<bool> requestAccess();

  Future<List<AlbumInfo>> albums();

  /// Photos of the chosen albums, newest first, one page at a time (a library can hold 100k).
  Stream<List<AssetInfo>> photos(Set<String> albumIds, {int pageSize = 400});

  /// The photo as a JPEG, EXIF-rotated, long side <= [maxSide]. Null when it cannot be read.
  Future<Uint8List?> downscaledJpeg(
    String assetId, {
    required int width,
    required int height,
    required int maxSide,
  });

  /// A small JPEG for grids; null when the asset is gone.
  Future<Uint8List?> thumbnail(
    String assetId, {
    required int width,
    required int height,
    int size = 256,
  });

  /// The photo for the viewer (long side about [maxSide]); null when the original is gone.
  Future<Uint8List?> viewerImage(String assetId, {int maxSide = 1800});

  /// Drops files the photo plugin cached while reading originals.
  Future<void> clearCache();
}

abstract interface class VideoMediaLibrary {
  Future<File?> videoFile(String assetId);
  Future<String?> videoUri(String assetId);
}

Future<Uri?> resolveVideoSource(MediaLibrary library, String assetId) async {
  if (library is! VideoMediaLibrary) return null;
  final videos = library as VideoMediaLibrary;
  final source = await videos.videoUri(assetId);
  final uri = source == null ? null : Uri.tryParse(source);
  if (uri != null &&
      (uri.isScheme('content') || uri.isScheme('file')) &&
      uri.path.isNotEmpty) {
    return uri;
  }
  return (await videos.videoFile(assetId))?.uri;
}

/// Optional access to the actual original. Browsing and previews never require it.
abstract interface class OriginalMediaLibrary {
  Future<File?> originalFile(String assetId);
}

class MediaLocation {
  const MediaLocation({this.fileName, this.relativePath});
  final String? fileName;
  final String? relativePath;

  String? get folderName {
    final parts = relativePath
        ?.split(RegExp(r'[/\\]'))
        .where((part) => part.trim().isNotEmpty)
        .toList();
    return parts == null || parts.isEmpty ? null : parts.last;
  }
}

abstract interface class MediaLocationLibrary {
  Future<MediaLocation?> location(String assetId);
}

class BackupAssetDescriptor {
  const BackupAssetDescriptor({
    required this.asset,
    this.fileName,
    this.relativePath,
    this.mimeType,
  });

  final AssetInfo asset;
  final String? fileName, relativePath, mimeType;
}

class BackupReadableFile {
  const BackupReadableFile(this.file, {this.size = 0, this.reason, this.temporary});
  final File? file;
  final int size;
  final String? reason;
  final Directory? temporary;

  Future<void> dispose() async {
    final directory = temporary;
    if (directory != null && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

abstract interface class BackupMediaSource {
  Future<bool> requestBackupAccess();
  Stream<List<BackupAssetDescriptor>> allDeviceMedia({int pageSize = 400});
  Future<BackupReadableFile> openRawForBackup(String assetId);
}

class PhotoManagerLibrary
    implements
        MediaLibrary,
        VideoMediaLibrary,
        OriginalMediaLibrary,
        MediaLocationLibrary,
        BackupMediaSource {
  @override
  Future<bool> requestAccess() async {
    final state = await PhotoManager.requestPermissionExtend();
    return state.hasAccess;
  }

  FilterOptionGroup get _newestFirst => FilterOptionGroup(
    imageOption: const FilterOption(needTitle: true),
    videoOption: const FilterOption(needTitle: true),
    orders: const [OrderOption(type: OrderOptionType.createDate)],
  );

  @override
  Future<List<AlbumInfo>> albums() async {
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.common,
      filterOption: _newestFirst,
    );
    final out = <AlbumInfo>[];
    for (final path in paths) {
      out.add(
        AlbumInfo(
          id: path.id,
          name: path.name,
          count: await path.assetCountAsync,
          isAll: path.isAll,
        ),
      );
    }
    out.sort((a, b) {
      if (a.isAll != b.isAll) return a.isAll ? -1 : 1;
      return b.count.compareTo(a.count);
    });
    return out;
  }

  @override
  Stream<List<AssetInfo>> photos(
    Set<String> albumIds, {
    int pageSize = 400,
  }) async* {
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.common,
      filterOption: _newestFirst,
    );
    for (final path in paths.where((p) => albumIds.contains(p.id))) {
      for (var page = 0; ; page++) {
        final assets = await path.getAssetListPaged(page: page, size: pageSize);
        if (assets.isEmpty) break;
        yield [
          for (final a in assets)
            if (a.type == AssetType.image || a.type == AssetType.video)
              AssetInfo(
                id: a.id,
                width: a.width,
                height: a.height,
                modifiedAt: (a.modifiedDateSecond ?? 0) * 1000,
                takenAt:
                    (a.createDateSecond ?? a.modifiedDateSecond ?? 0) * 1000,
                kind: a.type == AssetType.video ? 'video' : 'photo',
                studioGenerated:
                    a.title?.startsWith('Antigravity-AI-') ?? false,
                durationMs: a.type == AssetType.video
                    ? a.duration * 1000
                    : null,
              ),
        ];
        if (assets.length < pageSize) break;
      }
    }
  }

  @override
  Future<bool> requestBackupAccess() async =>
      (await PhotoManager.requestPermissionExtend()).isAuth;

  @override
  Stream<List<BackupAssetDescriptor>> allDeviceMedia({int pageSize = 400}) async* {
    final albums = await PhotoManager.getAssetPathList(
      onlyAll: true,
      type: RequestType.common,
      filterOption: _newestFirst,
    );
    if (albums.isEmpty) return;
    final all = albums.first;
    for (var page = 0; ; page++) {
      final assets = await all.getAssetListPaged(page: page, size: pageSize);
      yield [
        for (final a in assets)
          BackupAssetDescriptor(
            asset: AssetInfo(
              id: a.id,
              width: a.width,
              height: a.height,
              modifiedAt: (a.modifiedDateSecond ?? 0) * 1000,
              takenAt: (a.createDateSecond ?? 0) * 1000,
              kind: a.type == AssetType.video ? 'video' : 'photo',
              durationMs: a.type == AssetType.video ? a.duration * 1000 : null,
            ),
            fileName: a.title,
            relativePath: a.relativePath,
            mimeType: a.mimeType,
          ),
      ];
      if (assets.length < pageSize) break;
    }
  }

  @override
  Future<BackupReadableFile> openRawForBackup(String assetId) async {
    final errors = <String>[];
    final AssetEntity? entity;
    try {
      entity = await AssetEntity.fromId(assetId);
    } catch (error) {
      return BackupReadableFile(null, reason: 'MediaStore lookup failed: $error');
    }
    if (entity == null) {
      return const BackupReadableFile(null, reason: 'MediaStore entry is missing or inaccessible.');
    }

    final readableEntity = entity;
    for (final (label, open) in [
      ('Original file', () => readableEntity.originFile),
      ('Device file', () => readableEntity.file),
    ]) {
      try {
        final file = await open();
        if (file != null) {
          final handle = await file.open();
          try {
            return BackupReadableFile(file, size: await handle.length());
          } finally {
            await handle.close();
          }
        }
        errors.add('$label unavailable');
      } catch (error) {
        errors.add('$label: $error');
      }
    }

    Directory? temporary;
    try {
      // The plugin returns all original bytes in one allocation. The platform
      // size query bounds that fallback before it goes through the channel.
      const maximum = 8 * 1024 * 1024;
      final size = await entity.fileSize;
      if (size <= 0 || size > maximum) {
        errors.add('Original bytes size is unknown or exceeds the 8 MiB fallback limit');
      } else {
        final bytes = await entity.originBytes;
        if (bytes != null && bytes.length <= maximum) {
          temporary = await Directory.systemTemp.createTemp('external-backup-media-');
          final file = File('${temporary.path}/original');
          await file.writeAsBytes(bytes, flush: true);
          return BackupReadableFile(file, size: bytes.length, temporary: temporary);
        }
        errors.add('Original bytes unavailable');
      }
    } catch (error) {
      if (temporary != null) await temporary.delete(recursive: true);
      errors.add('Original bytes: $error');
    }
    return BackupReadableFile(null, reason: errors.join('. '));
  }

  @override
  Future<File?> videoFile(String assetId) => originalFile(assetId);

  @override
  Future<String?> videoUri(String assetId) async {
    try {
      // On Android the media URL is derived by the plugin from the ID and type.
      final entity = Platform.isAndroid && int.tryParse(assetId) != null
          ? AssetEntity(
              id: assetId,
              typeInt: AssetType.video.index,
              width: 0,
              height: 0,
            )
          : await AssetEntity.fromId(assetId);
      if (entity == null) return null;
      return await entity.getMediaUrl();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<File?> originalFile(String assetId) async =>
      (await AssetEntity.fromId(assetId))?.originFile;

  @override
  Future<MediaLocation?> location(String assetId) async {
    final entity = await AssetEntity.fromId(assetId);
    if (entity == null) return null;
    return MediaLocation(
      fileName: entity.title ?? await entity.titleAsync,
      relativePath: entity.relativePath,
    );
  }

  @override
  Future<Uint8List?> downscaledJpeg(
    String assetId, {
    required int width,
    required int height,
    required int maxSide,
  }) async {
    final entity = await AssetEntity.fromId(assetId);
    if (entity == null) return null;
    // flutter_image_compress scales so that the result is at least minWidth x minHeight (cover);
    // asking for exactly the target size on both axes gives "long side <= maxSide" for any ratio.
    final w = entity.width > 0 ? entity.width : width;
    final h = entity.height > 0 ? entity.height : height;
    final maxDim = math.max(w, h);
    final scale = maxDim > 0 ? math.min(1.0, maxSide / maxDim) : 1.0;
    final targetW = maxDim > 0 ? math.max(1, (w * scale).round()) : maxSide;
    final targetH = maxDim > 0 ? math.max(1, (h * scale).round()) : maxSide;
    try {
      final file = await entity.originFile;
      if (file != null) {
        final bytes = await FlutterImageCompress.compressWithFile(
          file.path,
          minWidth: targetW,
          minHeight: targetH,
          quality: 90,
          format: CompressFormat.jpeg,
          autoCorrectionAngle: true,
          keepExif: false,
        );
        if (bytes != null && bytes.isNotEmpty) return bytes;
      }
    } catch (_) {
      // MediaStore/ImageDecoder supports some HEIF, AVIF, GIF and WebP assets
      // that the original-file compressor cannot convert on this Android version.
      // Also catches CompressError (which extends Error, not Exception) when
      // BitmapFactory fails to decode and throws NPE during recycle().
    }
    try {
      return await entity.thumbnailDataWithSize(
        ThumbnailSize(targetW, targetH),
        quality: 90,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List?> thumbnail(
    String assetId, {
    required int width,
    required int height,
    int size = 256,
  }) async {
    // 1. Direct platform channel call bypassing expensive AssetEntity.fromId metadata SQL queries
    try {
      final ThumbnailOption option;
      if (Platform.isIOS || Platform.isMacOS) {
        option = ThumbnailOption.ios(
          size: ThumbnailSize.square(size),
          quality: 75,
        );
      } else {
        option = ThumbnailOption(
          size: ThumbnailSize.square(size),
          quality: 75,
          frame: 0,
        );
      }
      final bytes = await PhotoManager.plugin.getThumbnail(
        id: assetId,
        option: option,
      );
      if (bytes != null && bytes.isNotEmpty) return bytes;
    } catch (_) {}

    // 2. Fallback via AssetEntity
    try {
      final entity = await AssetEntity.fromId(assetId);
      return await entity?.thumbnailDataWithSize(
        ThumbnailSize.square(size),
        quality: 75,
      );
    } catch (_) {
      return null;
    }
  }

  /// Triggers background pre-caching for a batch of assets on native platform (e.g. Glide).
  Future<void> preheatThumbnails(
    List<String> assetIds, {
    int size = 256,
  }) async {
    if (assetIds.isEmpty) return;
    try {
      final ThumbnailOption option;
      if (Platform.isIOS || Platform.isMacOS) {
        option = ThumbnailOption.ios(
          size: ThumbnailSize.square(size),
          quality: 75,
        );
      } else {
        option = ThumbnailOption(
          size: ThumbnailSize.square(size),
          quality: 75,
          frame: 0,
        );
      }
      await PhotoManager.plugin.requestCacheAssetsThumbnail(assetIds, option);
    } catch (_) {}
  }

  @override
  Future<Uint8List?> viewerImage(String assetId, {int maxSide = 1800}) async {
    try {
      final entity = await AssetEntity.fromId(assetId);
      if (entity == null) return null;
      final ratio = entity.width / math.max(1, entity.height);
      final w = ratio >= 1 ? maxSide : (maxSide * ratio).round();
      final h = ratio >= 1 ? (maxSide / ratio).round() : maxSide;
      return await entity.thumbnailDataWithSize(
        ThumbnailSize(w, h),
        quality: 90,
      );
    } catch (_) {
      return null;
    }
  }

  /// Use dimensions already obtained from MediaStore to avoid a metadata read.
  Future<Uint8List?> viewerImageWithDimensions(
    String assetId, {
    required int width,
    required int height,
    int maxSide = 1800,
  }) async {
    final scale = math.min(1.0, maxSide / math.max(width, height));
    final size = ThumbnailSize(
      math.max(1, (width * scale).round()),
      math.max(1, (height * scale).round()),
    );
    try {
      final option = Platform.isIOS || Platform.isMacOS
          ? ThumbnailOption.ios(size: size, quality: 90)
          : ThumbnailOption(size: size, quality: 90);
      final bytes = await PhotoManager.plugin.getThumbnail(
        id: assetId,
        option: option,
      );
      if (bytes != null && bytes.isNotEmpty) return bytes;
    } catch (_) {
      // An older catalog entry may need a fresh asset lookup.
    }
    return viewerImage(assetId, maxSide: maxSide);
  }

  @override
  Future<void> clearCache() async {
    try {
      await PhotoManager.clearFileCache();
    } catch (_) {
      // a cache that cannot be cleared is only wasted space
    }
  }
}
