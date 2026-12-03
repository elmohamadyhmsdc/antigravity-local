import 'dart:convert';

import '../../data/db/app_database.dart';
import '../../data/repositories/app_settings.dart';

/// A readable, portable single path component; never accepts a path supplied as a name.
String organizationSegment(String name, {String fallback = 'Unnamed'}) {
  var value = name
      .trim()
      .replaceAll(RegExp(r'[\x00-\x1f/\\:*?"<>|]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (value.isEmpty) value = fallback;
  final out = StringBuffer();
  var bytes = 0;
  for (final rune in value.runes) {
    final character = String.fromCharCode(rune);
    final size = utf8.encode(character).length;
    if (bytes + size > 80) break;
    out.write(character);
    bytes += size;
  }
  return out.toString();
}

bool canOrganizePerson(PersonRow? person) =>
    person != null &&
    person.kind == 'person' &&
    (person.name ?? '').trim().isNotEmpty;

String pairFrequencyKey(int personA, int personB) =>
    personA < personB ? '$personA:$personB' : '$personB:$personA';

/// Counts how often each unordered pair of named owners appears across media items
/// that have exact two named owners.
Map<String, int> computePairFrequencies(Iterable<Iterable<int>> ownerSets) {
  final counts = <String, int>{};
  for (final owners in ownerSets) {
    final unique = owners.toSet().toList();
    if (unique.length != 2) continue;
    final key = pairFrequencyKey(unique[0], unique[1]);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  return counts;
}

class OrganizeRoutingConfig {
  const OrganizeRoutingConfig({
    this.policy = SharedFolderPolicy.smartShared,
    this.sharedPairMinMedia = 3,
    this.keepOriginalFilenames = false,
  });

  final SharedFolderPolicy policy;
  final int sharedPairMinMedia;
  final bool keepOriginalFilenames;
}

enum FolderRouteKind {
  singleOwner,
  sharedPair,
  sharedGroup,
  sharedSingle,
  primaryOwner,
  manualOverride,
  unresolved,
}

class FolderRoute {
  const FolderRoute({
    required this.kind,
    required this.ownerId,
    required this.targetPath,
    required this.filePrefixSlug,
    required this.sequenceKeyPrefix,
    this.commonGroupId,
  });

  const FolderRoute.unresolved()
    : kind = FolderRouteKind.unresolved,
      ownerId = null,
      targetPath = null,
      filePrefixSlug = '',
      sequenceKeyPrefix = '',
      commonGroupId = null;

  final FolderRouteKind kind;
  final int? ownerId;
  final String? targetPath;
  final String filePrefixSlug;
  final String sequenceKeyPrefix;
  final int? commonGroupId;

  bool get isResolved => targetPath != null;
  bool get isShared =>
      kind == FolderRouteKind.sharedPair ||
      kind == FolderRouteKind.sharedGroup ||
      kind == FolderRouteKind.sharedSingle;

  String filePrefix(String mediaKind) =>
      '${filePrefixSlug}_${mediaKind == 'video' ? 'video' : 'image'}_';
}

class FolderBreakdownEntry {
  const FolderBreakdownEntry({required this.folderPath, required this.count});

  final String folderPath;
  final int count;
}

class OrganizePlanSummary {
  const OrganizePlanSummary({
    required this.total,
    required this.ready,
    required this.already,
    required this.chooseOwner,
    required this.pending,
    required this.skipped,
    required this.folders,
  });

  final int total;
  final int ready;
  final int already;
  final int chooseOwner;
  final int pending;
  final int skipped;
  final List<FolderBreakdownEntry> folders;
}

/// Computes summary counts and per-destination folder breakdown in a single linear pass.
OrganizePlanSummary summarizePlanEntries(
  Iterable<({String status, String? targetPath})> entries,
) {
  var total = 0;
  var ready = 0;
  var already = 0;
  var chooseOwner = 0;
  var pending = 0;
  var skipped = 0;
  final byFolder = <String, int>{};

  for (final entry in entries) {
    total++;
    switch (entry.status) {
      case 'ready':
        ready++;
      case 'already':
        already++;
      case 'choose_owner':
        chooseOwner++;
      case 'pending':
        pending++;
      default:
        skipped++;
    }
    final path = entry.targetPath;
    if (path != null && path.isNotEmpty) {
      byFolder[path] = (byFolder[path] ?? 0) + 1;
    }
  }

  final folders = [
    for (final e in byFolder.entries)
      FolderBreakdownEntry(folderPath: e.key, count: e.value),
  ]..sort((a, b) {
      final countCmp = b.count.compareTo(a.count);
      return countCmp != 0 ? countCmp : a.folderPath.compareTo(b.folderPath);
    });

  return OrganizePlanSummary(
    total: total,
    ready: ready,
    already: already,
    chooseOwner: chooseOwner,
    pending: pending,
    skipped: skipped,
    folders: folders,
  );
}

const Map<String, String> _mimeToExt = {
  'image/jpeg': 'jpg',
  'image/png': 'png',
  'image/heic': 'heic',
  'image/heif': 'heif',
  'image/webp': 'webp',
  'image/avif': 'avif',
  'image/gif': 'gif',
  'video/mp4': 'mp4',
  'video/quicktime': 'mov',
  'video/x-matroska': 'mkv',
  'video/webm': 'webm',
};

String? resolveMediaExtension(String sourceName, String mimeType) {
  final ext = sourceName.contains('.')
      ? sourceName.split('.').last.toLowerCase()
      : _mimeToExt[mimeType] ?? '';
  return RegExp(r'^[a-z0-9]{1,12}$').hasMatch(ext) ? ext : null;
}

bool isValidMediaFileName(String value) {
  if (value.trim().isEmpty || value == '.' || value == '..') return false;
  if (utf8.encode(value).length > 240) return false;
  return !RegExp(r'[\x00-\x1f/\\:*?"<>|]').hasMatch(value);
}

/// Pure folder destination and filename resolver for solo and multi-person media.
class FolderLayout {
  FolderLayout(
    this.root,
    List<IdentityGroupRow> groupRows,
    List<PersonRow> rows,
  ) : groups = {for (final group in groupRows) group.id: group},
      people = {
        for (final row in rows)
          if (canOrganizePerson(row)) row.id: row,
      };

  final String root;
  final Map<int, IdentityGroupRow> groups;
  final Map<int, PersonRow> people;
  final _soloPaths = <int, String>{};

  String _groupSegment(IdentityGroupRow group) {
    final base = organizationSegment(group.name);
    final duplicate = groups.values.any(
      (g) =>
          g.id != group.id &&
          organizationSegment(g.name).toLowerCase() == base.toLowerCase(),
    );
    return duplicate ? '${base}_${group.id}/' : '$base/';
  }

  String soloPath(PersonRow person) => _soloPaths.putIfAbsent(person.id, () {
    final group = groups[person.groupId];
    final category = group == null ? '' : _groupSegment(group);
    final base = organizationSegment(person.name!);
    final duplicate = people.values.any(
      (p) =>
          p.id != person.id &&
          p.groupId == person.groupId &&
          organizationSegment(p.name!).toLowerCase() == base.toLowerCase(),
    );
    final folder = duplicate ? '${base}_${person.id}' : base;
    return '$root$category$folder/';
  });

  String soloSlug(PersonRow person) =>
      organizationSegment(person.name!).replaceAll(' ', '_');

  (String prefix, int? groupId) commonGroupPrefix(List<PersonRow> owners) {
    if (owners.isEmpty) return ('', null);
    final groupIds = owners.map((p) => p.groupId).toSet();
    if (groupIds.length != 1) return ('', null);
    final groupId = groupIds.single;
    if (groupId == null) return ('', null);
    final group = groups[groupId];
    if (group == null) return ('', null);
    return (_groupSegment(group), groupId);
  }

  String sharedRootPath(List<PersonRow> owners) =>
      '$root${commonGroupPrefix(owners).$1}Shared/';

  String sharedPairPath(List<PersonRow> owners) {
    assert(owners.length == 2);
    final sorted = [...owners]
      ..sort((a, b) {
        final cmp = a.name!.trim().toLowerCase().compareTo(
          b.name!.trim().toLowerCase(),
        );
        return cmp != 0 ? cmp : a.id.compareTo(b.id);
      });
    final segA = organizationSegment(sorted[0].name!);
    final segB = organizationSegment(sorted[1].name!);
    final labelA = segA.toLowerCase() == segB.toLowerCase()
        ? '${sorted[0].name!.trim()}_${sorted[0].id}'
        : sorted[0].name!.trim();
    final labelB = segA.toLowerCase() == segB.toLowerCase()
        ? '${sorted[1].name!.trim()}_${sorted[1].id}'
        : sorted[1].name!.trim();
    final pairFolder = organizationSegment('$labelA & $labelB');
    return '${sharedRootPath(owners)}$pairFolder/';
  }

  String sharedGroupPath(List<PersonRow> owners) =>
      '${sharedRootPath(owners)}Group Photos/';

  PersonRow pickPrimaryOwner(
    List<PersonRow> owners, {
    Map<int, double> faceAreas = const {},
    Map<int, int> personFaceCounts = const {},
  }) {
    final ranked = [...owners]
      ..sort((a, b) {
        final areaA = faceAreas[a.id] ?? 0.0;
        final areaB = faceAreas[b.id] ?? 0.0;
        if ((areaB - areaA).abs() > 1e-9) return areaB.compareTo(areaA);
        final countA = personFaceCounts[a.id] ?? 0;
        final countB = personFaceCounts[b.id] ?? 0;
        if (countB != countA) return countB.compareTo(countA);
        final nameCmp = a.name!.trim().toLowerCase().compareTo(
          b.name!.trim().toLowerCase(),
        );
        return nameCmp != 0 ? nameCmp : a.id.compareTo(b.id);
      });
    return ranked.first;
  }

  FolderRoute resolve({
    required List<PersonRow> owners,
    required SharedFolderPolicy policy,
    int sharedPairMinMedia = 3,
    Map<String, int> pairCounts = const {},
    int? explicitChoice,
    bool hasExplicitChoiceKey = false,
    Map<int, double> faceAreas = const {},
    Map<int, int> personFaceCounts = const {},
  }) {
    final named = <int, PersonRow>{
      for (final owner in owners)
        if (canOrganizePerson(owner)) owner.id: owner,
    }.values.toList();
    if (named.isEmpty) return const FolderRoute.unresolved();

    if (explicitChoice != null) {
      final chosen = named.where((p) => p.id == explicitChoice).firstOrNull;
      if (chosen != null) {
        return FolderRoute(
          kind: named.length == 1
              ? FolderRouteKind.singleOwner
              : FolderRouteKind.manualOverride,
          ownerId: chosen.id,
          targetPath: soloPath(chosen),
          filePrefixSlug: soloSlug(chosen),
          sequenceKeyPrefix: '${chosen.id}',
          commonGroupId: chosen.groupId,
        );
      }
    } else if (hasExplicitChoiceKey && named.length > 1) {
      return const FolderRoute.unresolved();
    }

    if (named.length == 1) {
      final solo = named.single;
      return FolderRoute(
        kind: FolderRouteKind.singleOwner,
        ownerId: solo.id,
        targetPath: soloPath(solo),
        filePrefixSlug: soloSlug(solo),
        sequenceKeyPrefix: '${solo.id}',
        commonGroupId: solo.groupId,
      );
    }

    switch (policy) {
      case SharedFolderPolicy.askManually:
        return const FolderRoute.unresolved();
      case SharedFolderPolicy.primaryOwner:
        final primary = pickPrimaryOwner(
          named,
          faceAreas: faceAreas,
          personFaceCounts: personFaceCounts,
        );
        return FolderRoute(
          kind: FolderRouteKind.primaryOwner,
          ownerId: primary.id,
          targetPath: soloPath(primary),
          filePrefixSlug: soloSlug(primary),
          sequenceKeyPrefix: '${primary.id}',
          commonGroupId: primary.groupId,
        );
      case SharedFolderPolicy.singleShared:
        final path = sharedRootPath(named);
        final (_, commonGroupId) = commonGroupPrefix(named);
        return FolderRoute(
          kind: FolderRouteKind.sharedSingle,
          ownerId: null,
          targetPath: path,
          filePrefixSlug: 'Shared',
          sequenceKeyPrefix: 'path:$path',
          commonGroupId: commonGroupId,
        );
      case SharedFolderPolicy.smartShared:
        final (_, commonGroupId) = commonGroupPrefix(named);
        if (named.length == 2) {
          final key = pairFrequencyKey(named[0].id, named[1].id);
          final freq = pairCounts[key] ?? 0;
          if (freq >= sharedPairMinMedia) {
            final path = sharedPairPath(named);
            return FolderRoute(
              kind: FolderRouteKind.sharedPair,
              ownerId: null,
              targetPath: path,
              filePrefixSlug: 'Shared',
              sequenceKeyPrefix: 'path:$path',
              commonGroupId: commonGroupId,
            );
          }
        }
        final path = sharedGroupPath(named);
        return FolderRoute(
          kind: FolderRouteKind.sharedGroup,
          ownerId: null,
          targetPath: path,
          filePrefixSlug: 'Shared',
          sequenceKeyPrefix: 'path:$path',
          commonGroupId: commonGroupId,
        );
    }
  }

  String buildTargetFileName({
    required FolderRoute route,
    required String mediaKind,
    required String sourceName,
    required String extension,
    required int sequence,
    required bool keepOriginalFilenames,
  }) {
    if (!keepOriginalFilenames) {
      return '${route.filePrefix(mediaKind)}${sequence.toString().padLeft(4, '0')}.$extension';
    }
    final dot = sourceName.lastIndexOf('.');
    final rawStem = dot > 0 ? sourceName.substring(0, dot) : sourceName;
    final stem = organizationSegment(
      rawStem,
      fallback: mediaKind == 'video' ? 'video' : 'image',
    );
    return '$stem.$extension';
  }

  bool accepts(
    int? ownerId,
    String mediaKind,
    String targetPath,
    String targetName, {
    List<PersonRow> mediaOwners = const [],
    SharedFolderPolicy policy = SharedFolderPolicy.smartShared,
    bool keepOriginalFilenames = false,
  }) {
    if (!isValidMediaFileName(targetName)) return false;
    if (ownerId != null) {
      final owner = people[ownerId];
      if (owner == null || soloPath(owner) != targetPath) return false;
      if (keepOriginalFilenames) return true;
      final prefix = '${soloSlug(owner)}_${mediaKind == 'video' ? 'video' : 'image'}_';
      return targetName.startsWith(prefix);
    }

    final named = [
      for (final p in mediaOwners)
        if (canOrganizePerson(p)) p,
    ];
    if (named.length < 2) return false;
    final allowedPaths = <String>{
      if (policy == SharedFolderPolicy.singleShared) sharedRootPath(named),
      if (policy == SharedFolderPolicy.smartShared) ...[
        sharedGroupPath(named),
        if (named.length == 2) sharedPairPath(named),
      ],
    };
    if (!allowedPaths.contains(targetPath)) return false;
    if (keepOriginalFilenames) return true;
    final prefix = 'Shared_${mediaKind == 'video' ? 'video' : 'image'}_';
    return targetName.startsWith(prefix);
  }
}
