import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';

enum ExcludedCategory {
  facesNone,
  facesDismissed,
  bodiesNone,
  bodiesHidden,
  equipmentRejected,
  sensitiveDismissed,
}

class ExcludedEntry {
  const ExcludedEntry({
    required this.id,
    this.mediaId,
    this.mediaKind,
    this.timestamp,
    this.cropPath,
    this.label,
    this.canReturnToUnsorted = false,
  });

  final int id;
  final int? mediaId, timestamp;
  final String? mediaKind, cropPath, label;
  final bool canReturnToUnsorted;
}

class ExcludedCounts {
  const ExcludedCounts({
    required this.facesNone,
    required this.facesDismissed,
    required this.bodiesNone,
    required this.bodiesHidden,
    required this.equipmentRejected,
    required this.sensitiveDismissed,
  });

  final int facesNone;
  final int facesDismissed;
  final int bodiesNone;
  final int bodiesHidden;
  final int equipmentRejected;
  final int sensitiveDismissed;

  int get total =>
      facesNone +
      facesDismissed +
      bodiesNone +
      bodiesHidden +
      equipmentRejected +
      sensitiveDismissed;

  int forCategory(ExcludedCategory category) => switch (category) {
    ExcludedCategory.facesNone => facesNone,
    ExcludedCategory.facesDismissed => facesDismissed,
    ExcludedCategory.bodiesNone => bodiesNone,
    ExcludedCategory.bodiesHidden => bodiesHidden,
    ExcludedCategory.equipmentRejected => equipmentRejected,
    ExcludedCategory.sensitiveDismissed => sensitiveDismissed,
  };
}

class MediaLinkItem {
  const MediaLinkItem({
    required this.type,
    required this.elementId,
    required this.targetLabel,
    this.methodLabel,
    this.targetId,
  });

  final String type; // 'body_person', 'body_body', 'equipment_owner'
  final int elementId;
  final String targetLabel;
  final String? methodLabel;
  final int? targetId;
}

class CorrectionsQueries {
  const CorrectionsQueries(this.db);
  final AppDatabase db;

  Selectable<ExcludedCounts> _excludedCounts() => db
      .customSelect(
        '''
      SELECT
        (SELECT COUNT(*) FROM faces WHERE ownership = 'none') AS faces_none,
        (SELECT COUNT(*) FROM faces WHERE review_dismissed = 1 AND ownership IS NULL) AS faces_dismissed,
        (SELECT COUNT(*) FROM bodies WHERE ownership = 'none') AS bodies_none,
        (SELECT COUNT(*) FROM bodies WHERE hidden = 1) AS bodies_hidden,
        (SELECT COUNT(*) FROM equipment_objects WHERE state = 'rejected') AS equipment_rejected,
        (SELECT COUNT(*) FROM sensitive_regions WHERE user_state = 'dismissed') AS sensitive_dismissed
      ''',
        readsFrom: {
          db.faces,
          db.bodies,
          db.equipmentObjects,
          db.sensitiveRegions,
        },
      )
      .map(
        (row) => ExcludedCounts(
          facesNone: row.read<int>('faces_none'),
          facesDismissed: row.read<int>('faces_dismissed'),
          bodiesNone: row.read<int>('bodies_none'),
          bodiesHidden: row.read<int>('bodies_hidden'),
          equipmentRejected: row.read<int>('equipment_rejected'),
          sensitiveDismissed: row.read<int>('sensitive_dismissed'),
        ),
      );

  Future<ExcludedCounts> excludedCounts() => _excludedCounts().getSingle();

  Stream<ExcludedCounts> watchExcludedCounts() =>
      _excludedCounts().watchSingle();

  Future<List<ExcludedEntry>> excludedPage(
    ExcludedCategory category, {
    int? before,
    int limit = 61,
  }) async {
    final (table, predicate, columns) = switch (category) {
      ExcludedCategory.facesNone => (
        'faces',
        "t.ownership = 'none'",
        't.timestamp_ms AS timestamp, t.crop_path, NULL AS label, 0 AS can_return',
      ),
      ExcludedCategory.facesDismissed => (
        'faces',
        't.review_dismissed = 1 AND t.ownership IS NULL',
        't.timestamp_ms AS timestamp, t.crop_path, NULL AS label, (t.person_id IS NULL AND t.hidden = 0) AS can_return',
      ),
      ExcludedCategory.bodiesNone => (
        'bodies',
        "t.ownership = 'none'",
        't.timestamp_ms AS timestamp, t.crop_path, NULL AS label, 0 AS can_return',
      ),
      ExcludedCategory.bodiesHidden => (
        'bodies',
        't.hidden = 1',
        't.timestamp_ms AS timestamp, t.crop_path, NULL AS label, 0 AS can_return',
      ),
      ExcludedCategory.equipmentRejected => (
        'equipment_objects',
        "t.state = 'rejected'",
        'NULL AS timestamp, NULL AS crop_path, t.label, 0 AS can_return',
      ),
      ExcludedCategory.sensitiveDismissed => (
        'sensitive_regions',
        "t.user_state = 'dismissed'",
        't.timestamp_ms AS timestamp, NULL AS crop_path, NULL AS label, 0 AS can_return',
      ),
    };
    final rows = await db
        .customSelect(
          '''
      SELECT t.id, t.media_id, m.kind AS media_kind, $columns
      FROM $table t LEFT JOIN media m ON m.id = t.media_id
      WHERE $predicate ${before == null ? '' : 'AND t.id < ?'}
      ORDER BY t.id DESC LIMIT ?
      ''',
          variables: [
            if (before != null) Variable.withInt(before),
            Variable.withInt(limit),
          ],
        )
        .get();
    return [
      for (final row in rows)
        ExcludedEntry(
          id: row.read<int>('id'),
          mediaId: row.readNullable<int>('media_id'),
          mediaKind: row.readNullable<String>('media_kind'),
          timestamp: row.readNullable<int>('timestamp'),
          cropPath: row.readNullable<String>('crop_path'),
          label: row.readNullable<String>('label'),
          canReturnToUnsorted: row.read<bool>('can_return'),
        ),
    ];
  }

  Future<bool> returnDismissedFaceToUnsorted(int id) async =>
      await (db.update(db.faces)..where(
            (face) =>
                face.id.equals(id) &
                face.reviewDismissed.equals(true) &
                face.ownership.isNull() &
                face.personId.isNull() &
                face.hidden.equals(false),
          ))
          .write(const FacesCompanion(reviewDismissed: Value(false))) ==
      1;

  Future<List<int>> noOwnerIds(String kind) async {
    if (kind == 'face') {
      final rows = await (db.select(
        db.faces,
      )..where((f) => f.ownership.equals('none'))).get();
      return rows.map((r) => r.id).toList();
    } else if (kind == 'body') {
      final rows = await (db.select(
        db.bodies,
      )..where((b) => b.ownership.equals('none'))).get();
      return rows.map((r) => r.id).toList();
    }
    return const [];
  }

  Future<List<MediaLinkItem>> linksForMedia(int mediaId) async {
    final links = <MediaLinkItem>[];

    // Bodies linked to persons
    final bodies = await db
        .customSelect(
          '''
      SELECT b.id, b.person_id, b.link_method, p.name AS person_name
      FROM bodies b
      LEFT JOIN persons p ON p.id = b.person_id
      WHERE b.media_id = ? AND b.person_id IS NOT NULL AND b.hidden = 0
      ''',
          variables: [Variable.withInt(mediaId)],
          readsFrom: {db.bodies, db.persons},
        )
        .get();

    for (final r in bodies) {
      links.add(
        MediaLinkItem(
          type: 'body_person',
          elementId: r.read<int>('id'),
          targetLabel:
              r.read<String?>('person_name') ??
              'Person #${r.read<int>('person_id')}',
          methodLabel: r.read<String?>('link_method'),
          targetId: r.read<int>('person_id'),
        ),
      );
    }

    // Equipment linked to owners
    final equipments = await db
        .customSelect(
          '''
      SELECT e.id, e.label, e.body_id
      FROM equipment_objects e
      WHERE e.media_id = ? AND e.body_id IS NOT NULL AND e.state != 'rejected'
      ''',
          variables: [Variable.withInt(mediaId)],
          readsFrom: {db.equipmentObjects},
        )
        .get();

    for (final r in equipments) {
      links.add(
        MediaLinkItem(
          type: 'equipment_owner',
          elementId: r.read<int>('id'),
          targetLabel: 'Body #${r.read<int>('body_id')}',
          methodLabel: r.read<String>('label'),
          targetId: r.read<int>('body_id'),
        ),
      );
    }

    return links;
  }
}
