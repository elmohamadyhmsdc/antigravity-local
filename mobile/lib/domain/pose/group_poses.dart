/// Roadmap section 4 (Tier A): multi-person facts about one PHOTO. Photos only: in a video a detection can
/// point at one of up to three views of a track, whose keypoints come from another frame.
///
/// Known limits (roadmap 4.0): the scan keeps at most 40 faceless bodies per photo and drops faceless
/// bodies wearing the same outfit as another one in the same photo (a team in uniform is mostly missing),
/// and a face's yaw exists only for faces that passed the quality gate. A rule that needs data a body does not
/// have yields nothing instead of a wrong answer.
library;

import 'dart:math' as math;

import '../../data/db/app_database.dart';
import 'pose_geometry.dart';
import 'pose_rules.dart';

abstract final class GroupTag {
  static const duo = 'duo'; // exactly 2 bodies
  static const group = 'group'; // 3 or more bodies
  static const lineup =
      'lineup'; // side by side, shoulders level, not overlapping
  static const allFacing =
      'all_facing'; // every body has a face looking at the camera
  static const closeContact = 'close_contact';
  static const sideBySideSitting = 'side_by_side_sitting';
  static const mixedHeights = 'mixed_heights';
  static const facingEachOther = 'facing_each_other';
  static const oneBehindOther = 'one_behind_other';
  static const all = [
    duo,
    group,
    lineup,
    allFacing,
    closeContact,
    sideBySideSitting,
    mixedHeights,
    facingEachOther,
    oneBehindOther,
  ];
}

class GroupMember {
  const GroupMember({required this.box, this.pose, this.faceYaw});

  /// Normalised x, y, w, h of the body box.
  final ({double x, double y, double w, double h}) box;
  final Pose? pose;

  /// Of the linked face, when one passed the quality gate.
  final double? faceYaw;
}

double _iou(
  ({double x, double y, double w, double h}) a,
  ({double x, double y, double w, double h}) b,
) {
  final ix = math.max(0.0, math.min(a.x + a.w, b.x + b.w) - math.max(a.x, b.x));
  final iy = math.max(0.0, math.min(a.y + a.h, b.y + b.h) - math.max(a.y, b.y));
  final inter = ix * iy;
  final union = a.w * a.h + b.w * b.h - inter;
  return union > 0 ? inter / union : 0;
}

double _median(List<double> v) {
  final s = [...v]..sort();
  return s.length.isOdd
      ? s[s.length ~/ 2]
      : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
}

/// The Tier-A multi-person tags of one photo.
Set<String> multiPersonTags(List<GroupMember> members) {
  final tags = <String>{};
  if (members.length < 2) return tags;
  if (members.length == 2) tags.add(GroupTag.duo);
  if (members.length >= 3) tags.add(GroupTag.group);
  if (_lineup(members)) tags.add(GroupTag.lineup);
  if (members.every((m) => m.faceYaw != null && m.faceYaw!.abs() < 20)) {
    tags.add(GroupTag.allFacing);
  }
  if (_closeContact(members)) tags.add(GroupTag.closeContact);
  if (_sideBySideSitting(members)) tags.add(GroupTag.sideBySideSitting);
  if (_mixedHeights(members)) tags.add(GroupTag.mixedHeights);
  if (_facingEachOther(members)) tags.add(GroupTag.facingEachOther);
  if (_oneBehindOther(members)) tags.add(GroupTag.oneBehindOther);
  return tags;
}

List<double> _torsos(List<GroupMember> members) => [
  for (final m in members)
    if (m.pose?.torso != null && m.pose!.torso! > 0) m.pose!.torso!,
];

bool _closeContact(List<GroupMember> members) {
  final torsos = _torsos(members);
  final medTorso = torsos.isEmpty ? null : _median(torsos);
  for (var i = 0; i < members.length; i++) {
    for (var j = i + 1; j < members.length; j++) {
      final a = members[i];
      final b = members[j];
      if (_iou(a.box, b.box) > 0.25) return true;
      if (medTorso != null &&
          a.pose != null &&
          b.pose != null &&
          a.pose!.torso != null &&
          b.pose!.torso != null) {
        final ca = mid(a.pose!.shoulderMid, a.pose!.hipMid);
        final cb = mid(b.pose!.shoulderMid, b.pose!.hipMid);
        if (dist(ca, cb) <= 0.85 * medTorso) return true;
      }
    }
  }
  return false;
}

bool _sideBySideSitting(List<GroupMember> members) {
  var sittingCount = 0;
  for (final m in members) {
    final p = m.pose;
    if (p != null && isSitting(p)) sittingCount++;
  }
  return sittingCount >= 2;
}

bool _mixedHeights(List<GroupMember> members) {
  var hasStanding = false;
  var hasLow = false;
  for (final m in members) {
    final p = m.pose;
    if (p == null) continue;
    if (isStanding(p)) hasStanding = true;
    if (isSitting(p) ||
        isLying(p) ||
        detailedPoseTags(p).contains(PoseTag.kneeling)) {
      hasLow = true;
    }
  }
  return hasStanding && hasLow;
}

bool _facingEachOther(List<GroupMember> members) {
  for (var i = 0; i < members.length; i++) {
    for (var j = i + 1; j < members.length; j++) {
      final a = members[i];
      final b = members[j];
      if (a.faceYaw == null || b.faceYaw == null) continue;
      final bothHaveShoulders =
          a.pose?.hasShoulders == true && b.pose?.hasShoulders == true;
      final ax = bothHaveShoulders
          ? a.pose!.shoulderMid.x
          : (a.box.x + a.box.w / 2);
      final bx = bothHaveShoulders
          ? b.pose!.shoulderMid.x
          : (b.box.x + b.box.w / 2);
      if (ax == bx) continue;
      final left = ax < bx ? a : b;
      final right = ax < bx ? b : a;
      if (left.faceYaw! > 25 && right.faceYaw! < -25) return true;
    }
  }
  return false;
}

bool _oneBehindOther(List<GroupMember> members) {
  final torsos = _torsos(members);
  if (torsos.isEmpty) return false;
  final medTorso = _median(torsos);
  for (var i = 0; i < members.length; i++) {
    for (var j = i + 1; j < members.length; j++) {
      final a = members[i];
      final b = members[j];
      if (a.pose?.hasShoulders != true || b.pose?.hasShoulders != true) continue;
      final minW = math.min(a.box.w, b.box.w);
      if (minW <= 0) continue;
      final overlapX =
          math.min(a.box.x + a.box.w, b.box.x + b.box.w) -
          math.max(a.box.x, b.box.x);
      if (overlapX > 0.45 * minW &&
          (a.pose!.shoulderMid.y - b.pose!.shoulderMid.y).abs() >
              0.20 * medTorso) {
        return true;
      }
    }
  }
  return false;
}

bool _lineup(List<GroupMember> members) {
  // every body needs measurable shoulders AND a torso to say "level"
  final shoulders = <double>[];
  final torsos = <double>[];
  for (final m in members) {
    final p = m.pose;
    final torso = p?.torso;
    if (p == null || !p.hasShoulders || torso == null) return false;
    shoulders.add(p.shoulderMid.y);
    torsos.add(torso);
  }
  final limit = 0.3 * _median(torsos);
  if (shoulders.reduce(math.max) - shoulders.reduce(math.min) > limit) {
    return false;
  }
  for (var i = 0; i < members.length; i++) {
    for (var j = i + 1; j < members.length; j++) {
      if (_iou(members[i].box, members[j].box) > 0.3) return false;
    }
  }
  return true;
}

class GroupPhotos {
  GroupPhotos(this._db);

  final AppDatabase _db;

  /// Every photo with two or more people-bodies and the multi-person tags that hold for it.
  Future<Map<int, Set<String>>> tagsByPhoto() async {
    final rows = await _db
        .customSelect(
          '''SELECT b.media_id, b.kpts, b.extent, b.bbox_x, b.bbox_y, b.bbox_w, b.bbox_h,
                    m.width, m.height, f.yaw
             FROM bodies b JOIN media m ON m.id = b.media_id LEFT JOIN faces f ON f.id = b.face_id
             WHERE b.kind = 'person' AND b.hidden = 0 AND b.frame_number IS NULL AND m.kind = 'photo'
               AND b.media_id IN (SELECT media_id FROM bodies WHERE kind = 'person' AND hidden = 0 AND frame_number IS NULL
                                  GROUP BY media_id HAVING COUNT(*) >= 2)
             ORDER BY b.media_id, b.id''',
          readsFrom: {_db.bodies, _db.media, _db.faces},
        )
        .get();
    final byMedia = <int, List<GroupMember>>{};
    for (final r in rows) {
      byMedia
          .putIfAbsent(r.read<int>('media_id'), () => [])
          .add(
            GroupMember(
              box: (
                x: r.read<double>('bbox_x'),
                y: r.read<double>('bbox_y'),
                w: r.read<double>('bbox_w'),
                h: r.read<double>('bbox_h'),
              ),
              pose: Pose.fromJson(
                r.readNullable<String>('kpts'),
                r.readNullable<int>('width'),
                r.readNullable<int>('height'),
                extent: r.readNullable<String>('extent'),
              ),
              faceYaw: r.readNullable<double>('yaw'),
            ),
          );
    }
    return {
      for (final e in byMedia.entries)
        if (multiPersonTags(e.value).isNotEmpty)
          e.key: multiPersonTags(e.value),
    };
  }

  /// Photos carrying [tag], newest first.
  Future<List<int>> photosWith(String tag) async {
    final all = await tagsByPhoto();
    final ids = [
      for (final e in all.entries)
        if (e.value.contains(tag)) e.key,
    ];
    ids.sort((a, b) => b.compareTo(a));
    return ids;
  }

  Future<Map<String, int>> counts() async {
    final counts = <String, int>{};
    for (final tags in (await tagsByPhoto()).values) {
      for (final t in tags) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    return counts;
  }
}
