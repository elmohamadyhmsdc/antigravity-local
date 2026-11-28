import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../../data/db/app_database.dart';

typedef BodySimilarity = ({int bodyId, double similarity});

/// Keep the closest appearance per other file, including unnamed people.
Future<List<BodySimilarity>> similarBodies(
  AppDatabase db,
  int reference,
) async {
  final rows = await db
      .customSelect(
        '''
    SELECT b.id, b.media_id, b.osnet_v1
    FROM bodies b
    WHERE b.kind = 'person' AND b.hidden = 0 AND b.ownership IS NOT 'none'
      AND b.media_id IS NOT NULL AND LENGTH(b.osnet_v1) = 512
      AND NOT EXISTS (SELECT 1 FROM body_distinct d WHERE
        (d.body_a = ?1 AND d.body_b = b.id) OR (d.body_b = ?1 AND d.body_a = b.id))
  ''',
        variables: [Variable.withInt(reference)],
      )
      .get();
  final items = [
    for (final r in rows)
      (
        id: r.read<int>('id'),
        media: r.read<int>('media_id'),
        vector: Int8List.sublistView(r.read<Uint8List>('osnet_v1')),
      ),
  ];
  return Isolate.run(() {
    final ref = items.where((r) => r.id == reference).firstOrNull;
    if (ref == null) return <BodySimilarity>[];
    final refNorm = ref.vector.fold<int>(0, (sum, x) => sum + x * x);
    final best = <int, BodySimilarity>{};
    for (final candidate in items) {
      if (candidate.media == ref.media) continue;
      var dot = 0, norm = 0;
      for (var i = 0; i < ref.vector.length; i++) {
        final x = candidate.vector[i];
        dot += x * ref.vector[i];
        norm += x * x;
      }
      if (norm == 0 || refNorm == 0) continue;
      final similarity = dot / math.sqrt(refNorm * norm);
      if (similarity >= .70 &&
          similarity > (best[candidate.media]?.similarity ?? 0)) {
        best[candidate.media] = (bodyId: candidate.id, similarity: similarity);
      }
    }
    final ranked = best.values.toList()
      ..sort((a, b) => b.similarity.compareTo(a.similarity));
    return ranked.take(100).toList();
  });
}
