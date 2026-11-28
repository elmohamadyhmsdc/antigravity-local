/// SQL fragments take internal SQL expressions, never user input.
/// Include canonical rows and every alias/compacted video occurrence. Legacy
/// video detections without a frame cannot prove simultaneous appearances.
String faceOccurrences(String faceId) =>
    '''
  SELECT source.media_id, source.frame_number FROM faces source
  WHERE source.id = $faceId AND source.media_id IS NOT NULL
  UNION
  SELECT d.media_id, d.frame_number FROM media_detections d
  JOIN media m ON m.id = d.media_id
  WHERE d.kind = 'f' AND d.ref_id = $faceId
    AND (m.kind = 'photo' OR d.frame_number IS NOT NULL)
''';

String faceConflictWithPerson(String faceId, String personId) =>
    '''
  EXISTS (
    SELECT 1 FROM (${faceOccurrences(faceId)}) candidate
    JOIN faces other ON other.person_id = $personId AND other.id != $faceId
      AND other.hidden = 0 AND (other.ownership IS NULL OR other.ownership != 'none')
    WHERE EXISTS (
      SELECT 1 FROM (${faceOccurrences('other.id')}) occupied
      WHERE occupied.media_id = candidate.media_id
        AND occupied.frame_number IS candidate.frame_number
    )
  )
''';

/// A manual owner wins. An observed face that is still ungrouped cannot lend
/// its body to a guessed identity while the face waits for a decision.
String bodyOwner(String body, String face) =>
    '''
  CASE
    WHEN $body.hidden = 1 OR $body.ownership = 'none' THEN NULL
    WHEN $body.link_method = 'manual' OR $body.face_id IS NULL THEN $body.person_id
    WHEN $face.hidden = 0 AND $face.ownership IS NOT 'none'
      AND NOT EXISTS (SELECT 1 FROM body_rejections r
        WHERE r.body_id = $body.id AND r.person_id = $face.person_id)
    THEN $face.person_id
  END
''';

/// A distinct body's face owner matters even when bodies.person_id is null.
String bodyConflictWithPerson(String bodyId, String personId) =>
    '''
  EXISTS (
    SELECT 1 FROM body_distinct d
    JOIN bodies other ON other.id = CASE WHEN d.body_a = $bodyId THEN d.body_b ELSE d.body_a END
    LEFT JOIN faces owner ON owner.id = other.face_id
    WHERE (d.body_a = $bodyId OR d.body_b = $bodyId)
      AND ${bodyOwner('other', 'owner')} = $personId
  )
''';

/// A person already visible elsewhere in a candidate's photo/frame cannot
/// own this second body. Check the aliases of a compacted video view too.
String bodySharesFrameWithPerson(String bodyId, String personId) =>
    '''
  EXISTS (
    WITH sightings(media_id, frame_number) AS (
      SELECT src.media_id, src.frame_number FROM bodies src WHERE src.id = $bodyId
      UNION SELECT d.media_id, d.frame_number FROM media_detections d
        WHERE d.kind = 'b' AND d.ref_id = $bodyId
    ), frames AS (
      SELECT s.* FROM sightings s JOIN media m ON m.id = s.media_id
      WHERE m.kind = 'photo' OR s.frame_number IS NOT NULL
    ), neighbours(part, ref_id) AS (
      SELECT d.kind, d.ref_id FROM frames s JOIN media_detections d
        ON d.media_id = s.media_id AND d.frame_number IS s.frame_number
      UNION SELECT 'f', f.id FROM frames s JOIN faces f ON f.media_id = s.media_id AND f.frame_number IS s.frame_number
      UNION SELECT 'b', b.id FROM frames s JOIN bodies b ON b.media_id = s.media_id AND b.frame_number IS s.frame_number
    )
    SELECT 1 FROM neighbours n JOIN faces f ON n.part = 'f' AND f.id = n.ref_id
    WHERE f.person_id = $personId AND f.hidden = 0 AND f.ownership IS NOT 'none'
      AND f.id IS NOT (SELECT face_id FROM bodies WHERE id = $bodyId)
    UNION ALL
    SELECT 1 FROM neighbours n JOIN bodies other ON n.part = 'b' AND other.id = n.ref_id
    LEFT JOIN faces owner ON owner.id = other.face_id
    WHERE other.id != $bodyId AND ${bodyOwner('other', 'owner')} = $personId
  )
''';
