import 'package:drift/drift.dart' show Value;

import '../../data/db/app_database.dart';
import '../../data/media/media_library.dart';
import '../organization/folder_routing_policy.dart';

typedef BackupFolder = ({String bucket, String path});

String backupPathSegment(String value) {
  final clean = organizationSegment(value).replaceFirst(RegExp(r'[. ]+$'), '');
  final reserved = RegExp(
    r'^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(COM|LPT)[1-9¹²³])$',
    caseSensitive: false,
  );
  return reserved.hasMatch(clean.split('.').first.trimRight())
      ? '_$clean'
      : clean;
}

class BackupFolderRouter {
  BackupFolderRouter(List<IdentityGroupRow> groups, List<PersonRow> persons)
    : _people = FolderLayout(
        'People/',
        groups,
        persons.where((person) => !person.hidden).toList(),
      ),
      _characters = FolderLayout('Characters/', const [], [
        for (final person in persons)
          if (person.kind == 'character' && !person.hidden)
            person.copyWith(kind: 'person', groupId: const Value(null)),
      ]);

  final FolderLayout _people;
  final FolderLayout _characters;

  BackupFolder route(
    AssetInfo asset, {
    String? fileName,
    String? originalPath,
    String? mimeType,
    String? scanStatus,
    List<PersonRow> owners = const [],
  }) {
    final sourceName = fileName?.trim() ?? '';
    final extension =
        resolveMediaExtension(sourceName, mimeType ?? '') ??
        (asset.kind == 'video' ? 'mp4' : 'jpg');
    final name = sourceName.isEmpty
        ? 'asset_${backupPathSegment(asset.id)}.$extension'
        : isValidMediaFileName(sourceName) && !sourceName.endsWith('.')
        ? _portableName(sourceName)
        : _sanitizedName(sourceName, extension);
    if (scanStatus == 'failed' ||
        (scanStatus != 'done' && (asset.width <= 0 || asset.height <= 0))) {
      final failed = scanStatus == 'failed';
      final original = (originalPath ?? '')
          .split(RegExp(r'[/\\]'))
          .where((part) => !const ['', '.', '..'].contains(part.trim()))
          .map(backupPathSegment)
          .join('/');
      final folder = failed ? 'Scan_Failed' : 'Corrupted_Or_Raw';
      return (
        bucket: failed ? 'scan_failed' : 'corrupted_or_raw',
        path: [
          'Unreadable_Media',
          folder,
          if (original.isNotEmpty) original,
          name,
        ].join('/'),
      );
    }

    final ids = owners
        .where((owner) => !owner.hidden)
        .map((owner) => owner.id)
        .toSet();
    final people = [for (final id in ids) ?_people.people[id]];
    final characters = [for (final id in ids) ?_characters.people[id]];
    if (people.isNotEmpty) return _owned(_people, people, 'people', name);
    if (characters.isNotEmpty) {
      return _owned(_characters, characters, 'characters', name);
    }

    final timestamp = asset.takenAt > 0 ? asset.takenAt : asset.modifiedAt;
    if (timestamp <= 0 || timestamp > 253402300799999) {
      return (bucket: 'unassigned', path: 'Unassigned/Unknown_Date/$name');
    }
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final year = date.year.toString().padLeft(4, '0');
    final month = date.month.toString().padLeft(2, '0');
    return (bucket: 'unassigned', path: 'Unassigned/$year/$year-$month/$name');
  }

  BackupFolder _owned(
    FolderLayout layout,
    List<PersonRow> owners,
    String bucket,
    String file,
  ) {
    final group = layout.commonGroupPrefix(owners).$1;
    final String folder;
    if (owners.length == 1) {
      folder = layout.soloPath(owners.single);
    } else if (group.isNotEmpty) {
      folder = '${layout.root}Shared/Group/$group';
    } else if (owners.length == 2) {
      folder = layout.sharedPairPath(owners);
    } else {
      final sorted = owners.map((person) => person.name!.trim()).toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      folder = '${layout.root}Shared/${backupPathSegment(sorted.join(' & '))}/';
    }
    final segments = folder
        .split('/')
        .where((part) => part.isNotEmpty)
        .map(backupPathSegment);
    return (bucket: bucket, path: [...segments, file].join('/'));
  }

  String _portableName(String name) {
    final stem = name.split('.').first;
    return backupPathSegment(stem).startsWith('_') && !stem.startsWith('_')
        ? '_$name'
        : name;
  }

  String _sanitizedName(String name, String extension) {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    return '${backupPathSegment(stem)}.$extension';
  }
}
