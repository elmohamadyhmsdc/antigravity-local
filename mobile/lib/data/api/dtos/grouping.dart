import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'embedding.dart';
import 'json_util.dart';

// openapi.yaml: GroupingPlanRequest / GroupingPlanResponse. The phone sends embeddings, the PC
// answers with decisions (person_linking via grouping_core). Nothing is stored on the PC.

const groupingStages = ['match', 'cluster', 'duplicates', 'bodies'];

class GroupingModel {
  const GroupingModel({
    required this.pid,
    required this.proto,
    required this.members,
    required this.count,
  });

  final int pid;
  final Float32List proto; // q^2-weighted mean of ALL the person's faces (unit)
  final List<Float32List> members; // best quality first, capped
  final int count; // how many faces the person has in total

  Map<String, dynamic> toJson() => {
    'pid': pid,
    'proto': encodeVector(proto),
    'members': [for (final m in members) encodeVector(m)],
    'count': count,
  };

  factory GroupingModel.fromJson(Map<String, dynamic> json) => GroupingModel(
    pid: integer(json, 'pid', 'models[]'),
    proto: decodeVectorAuto(field<String>(json, 'proto', 'models[]')),
    members: [
      for (final m in list(json['members'], 'models[].members'))
        decodeVectorAuto(m as String),
    ],
    count: integer(json, 'count', 'models[]'),
  );
}

class GroupingFace {
  const GroupingFace({
    required this.id,
    required this.embedding,
    required this.quality,
    this.frameKey,
    this.rejectedPersonIds = const [],
  });

  final int id;
  final Float32List embedding;
  final double quality;

  /// Faces with the same key are in the same photo/frame and cannot be one person.
  final String? frameKey;
  final List<int> rejectedPersonIds;

  Map<String, dynamic> toJson() => {
    'id': id,
    'embedding': encodeVector(embedding),
    'quality': quality,
    'frame_key': frameKey,
    'rejected_person_ids': rejectedPersonIds,
  };

  factory GroupingFace.fromJson(Map<String, dynamic> json) => GroupingFace(
    id: integer(json, 'id', 'pending[]'),
    embedding: decodeVectorAuto(field<String>(json, 'embedding', 'pending[]')),
    quality: number(json, 'quality', 'pending[]'),
    frameKey: json['frame_key'] as String?,
    rejectedPersonIds: [
      for (final p in list(
        json['rejected_person_ids'],
        'pending[].rejected_person_ids',
      ))
        p as int,
    ],
  );
}

class GroupingBody {
  const GroupingBody({
    required this.id,
    this.mediaId,
    this.frameNumber,
    this.anchorPersonId,
    this.appearance,
    this.weakFaceEmbedding,
    this.osnetV1,
    this.weakFaceQuality,
    this.detectionScore,
    this.rejectedPersonIds = const [],
    this.takenAt,
  });

  /// Epoch ms of the photo (event-context linking, roadmap 7.2); null = unknown, never matched by time.
  final int? takenAt;

  final int id;
  final int? mediaId;
  final int? frameNumber;
  final int?
  anchorPersonId; // person it already belongs to (face or manual link)
  final List<double>? appearance; // 80-float outfit descriptor
  final Float32List? weakFaceEmbedding;
  final Uint8List? osnetV1;
  final double? weakFaceQuality;
  final double? detectionScore;
  final List<int> rejectedPersonIds;

  Map<String, dynamic> toJson() => {
    'id': id,
    'media_id': mediaId,
    'frame_number': frameNumber,
    'anchor_person_id': anchorPersonId,
    'appearance': appearance,
    if (osnetV1 != null) 'osnet_v1': base64Encode(osnetV1!),
    if (weakFaceQuality != null) 'weak_face_quality': weakFaceQuality,
    if (weakFaceEmbedding != null)
      'weak_face_embedding': encodeVector(weakFaceEmbedding!),
    if (detectionScore != null) 'detection_score': detectionScore,
    'rejected_person_ids': rejectedPersonIds,
    if (takenAt != null) 'taken_at': takenAt,
  };

  factory GroupingBody.fromJson(Map<String, dynamic> json) {
    final weak = json['weak_face_embedding'];
    final appearance = json['appearance'];
    return GroupingBody(
      id: integer(json, 'id', 'bodies[]'),
      mediaId: json['media_id'] as int?,
      frameNumber: json['frame_number'] as int?,
      anchorPersonId: json['anchor_person_id'] as int?,
      appearance: appearance == null
          ? null
          : numbers(appearance, 'bodies[].appearance'),
      weakFaceEmbedding: weak is String ? decodeVectorAuto(weak) : null,
      osnetV1: decodeOsnetV1(json['osnet_v1']),
      weakFaceQuality: (json['weak_face_quality'] as num?)?.toDouble(),
      detectionScore: (json['detection_score'] as num?)?.toDouble(),
      takenAt: json['taken_at'] as int?,
      rejectedPersonIds: [
        for (final p in list(
          json['rejected_person_ids'],
          'bodies[].rejected_person_ids',
        ))
          p as int,
      ],
    );
  }
}

class GroupingPlanRequest {
  const GroupingPlanRequest({
    required this.mode,
    required this.stages,
    required this.strictness,
    required this.models,
    required this.pending,
    this.dismissedFaceIds = const [],
    this.distinctPairs = const [],
    this.bodies = const [],
    this.maxSuggestionsPerPerson = 60,
    this.linkAlikePeople = false,
    this.provisionalPersonIds = const [],
  });

  final String mode; // apply | review
  final List<String> stages;
  final String strictness; // auto | strict | balanced | loose | character
  final List<GroupingModel> models;
  final List<GroupingFace> pending;
  final List<int> dismissedFaceIds;
  final List<(int, int)> distinctPairs;
  final List<GroupingBody> bodies;
  final int maxSuggestionsPerPerson;

  /// Unmerged duplicates of one person do not block each other, and a new group that clearly is a
  /// known person joins them (openapi.yaml `link_alike_people`).
  final bool linkAlikePeople;

  /// People the grouping made and the user never named or locked: the `people` stage may merge these
  /// into the person they clearly are (openapi.yaml `provisional_person_ids`).
  final List<int> provisionalPersonIds;

  Map<String, Object> _wireFields() => {
    'mode': mode,
    'stages': stages,
    'strictness': strictness,
    'models': models.map((m) => m.toJson()),
    'pending': pending.map((f) => f.toJson()),
    'dismissed_face_ids': dismissedFaceIds,
    'distinct_pairs': distinctPairs.map((pair) => [pair.$1, pair.$2]),
    'bodies': bodies.map((b) => b.toJson()),
    'max_suggestions_per_person': maxSuggestionsPerPerson,
    if (linkAlikePeople) 'link_alike_people': true,
    if (provisionalPersonIds.isNotEmpty)
      'provisional_person_ids': provisionalPersonIds,
  };

  Map<String, dynamic> toJson() => {
    for (final MapEntry(:key, :value) in _wireFields().entries)
      key: value is Iterable ? value.toList() : value,
  };

  factory GroupingPlanRequest.fromJson(Map<String, dynamic> json) =>
      GroupingPlanRequest(
        mode: field<String>(json, 'mode'),
        stages: [for (final s in list(json['stages'], 'stages')) s as String],
        strictness: field<String>(json, 'strictness'),
        models: [
          for (final m in list(json['models'], 'models'))
            GroupingModel.fromJson(map(m, 'models[]')),
        ],
        pending: [
          for (final f in list(json['pending'], 'pending'))
            GroupingFace.fromJson(map(f, 'pending[]')),
        ],
        dismissedFaceIds: [
          for (final i in list(
            json['dismissed_face_ids'] ?? const [],
            'dismissed_face_ids',
          ))
            i as int,
        ],
        distinctPairs: [
          for (final p in list(json['distinct_pairs'], 'distinct_pairs'))
            ((p as List)[0] as int, p[1] as int),
        ],
        bodies: [
          for (final b in list(json['bodies'], 'bodies'))
            GroupingBody.fromJson(map(b, 'bodies[]')),
        ],
        maxSuggestionsPerPerson:
            (json['max_suggestions_per_person'] as int?) ?? 60,
        linkAlikePeople: (json['link_alike_people'] as bool?) ?? false,
        provisionalPersonIds: [
          for (final i in list(
            json['provisional_person_ids'] ?? const [],
            'provisional_person_ids',
          ))
            i as int,
        ],
      );

  /// The request body exactly as it goes on the wire: JSON, gzipped (a first scan is several MB of
  /// base64 embeddings). Heavy - call it off the UI isolate.
  Uint8List encodeGzip() {
    final output = _GroupingGzipSink();
    final compressed = gzip.encoder.startChunkedConversion(output);
    final utf8Sink = utf8.encoder.startChunkedConversion(compressed);
    utf8Sink.add('{');
    var firstField = true;
    for (final MapEntry(:key, :value) in _wireFields().entries) {
      if (!firstField) utf8Sink.add(',');
      firstField = false;
      utf8Sink.add('${jsonEncode(key)}:');
      if (value is Iterable) {
        utf8Sink.add('[');
        var firstItem = true;
        for (final item in value) {
          if (!firstItem) utf8Sink.add(',');
          firstItem = false;
          utf8Sink.add(jsonEncode(item));
        }
        utf8Sink.add(']');
      } else {
        utf8Sink.add(jsonEncode(value));
      }
    }
    utf8Sink.add('}');
    utf8Sink.close();
    return output.bytes.takeBytes();
  }
}

class _GroupingGzipSink implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> data) => bytes.add(data);

  @override
  void close() {}
}

class FaceAssignment {
  const FaceAssignment({
    required this.faceId,
    required this.personId,
    required this.score,
    required this.margin,
    required this.decision,
  });

  final int faceId;
  final int personId;
  final double score;
  final double margin;
  final String decision; // auto | suggest

  bool get isAuto => decision == 'auto';

  factory FaceAssignment.fromJson(Map<String, dynamic> json) => FaceAssignment(
    faceId: integer(json, 'face_id', 'assignments[]'),
    personId: integer(json, 'person_id', 'assignments[]'),
    score: number(json, 'score', 'assignments[]'),
    margin: number(json, 'margin', 'assignments[]'),
    decision: field<String>(json, 'decision', 'assignments[]'),
  );

  Map<String, dynamic> toJson() => {
    'face_id': faceId,
    'person_id': personId,
    'score': score,
    'margin': margin,
    'decision': decision,
  };
}

class FaceGroup {
  const FaceGroup({
    required this.faceIds,
    required this.cohesion,
    required this.quality,
    required this.autoCreate,
  });

  final List<int> faceIds;
  final double cohesion;
  final double quality;
  final bool
  autoCreate; // big and cohesive enough that apply mode makes a person

  factory FaceGroup.fromJson(Map<String, dynamic> json) => FaceGroup(
    faceIds: [
      for (final i in list(json['face_ids'], 'groups[].face_ids')) i as int,
    ],
    cohesion: number(json, 'cohesion', 'groups[]'),
    quality: number(json, 'quality', 'groups[]'),
    autoCreate: field<bool>(json, 'auto_create', 'groups[]'),
  );

  Map<String, dynamic> toJson() => {
    'face_ids': faceIds,
    'cohesion': cohesion,
    'quality': quality,
    'auto_create': autoCreate,
  };
}

class DuplicatePeople {
  const DuplicatePeople({
    required this.personA,
    required this.personB,
    required this.score,
  });

  final int personA;
  final int personB;
  final double score;

  factory DuplicatePeople.fromJson(Map<String, dynamic> json) =>
      DuplicatePeople(
        personA: integer(json, 'person_a', 'duplicates[]'),
        personB: integer(json, 'person_b', 'duplicates[]'),
        score: number(json, 'score', 'duplicates[]'),
      );

  Map<String, dynamic> toJson() => {
    'person_a': personA,
    'person_b': personB,
    'score': score,
  };
}

/// A provisional person ([absorb]) that clearly is [into]: apply mode's `people` stage.
class PersonMergePlan {
  const PersonMergePlan({
    required this.absorb,
    required this.into,
    required this.score,
  });

  final int absorb;
  final int into;
  final double score;

  factory PersonMergePlan.fromJson(Map<String, dynamic> json) =>
      PersonMergePlan(
        absorb: integer(json, 'absorb', 'merges[]'),
        into: integer(json, 'into', 'merges[]'),
        score: number(json, 'score', 'merges[]'),
      );

  Map<String, dynamic> toJson() => {
    'absorb': absorb,
    'into': into,
    'score': score,
  };
}

class BodyLinkPlan {
  const BodyLinkPlan({
    required this.bodyId,
    required this.personId,
    required this.method,
    required this.confidence,
    required this.decision,
  });

  final int bodyId;
  final int personId;
  final String method; // appearance | weak_face | event_outfit
  final double confidence;
  final String decision; // auto | suggest

  bool get isAuto => decision == 'auto';

  factory BodyLinkPlan.fromJson(Map<String, dynamic> json) => BodyLinkPlan(
    bodyId: integer(json, 'body_id', 'body_links[]'),
    personId: integer(json, 'person_id', 'body_links[]'),
    method: field<String>(json, 'method', 'body_links[]'),
    confidence: number(json, 'confidence', 'body_links[]'),
    decision: field<String>(json, 'decision', 'body_links[]'),
  );

  Map<String, dynamic> toJson() => {
    'body_id': bodyId,
    'person_id': personId,
    'method': method,
    'confidence': confidence,
    'decision': decision,
  };
}

class GroupingPlanResponse {
  const GroupingPlanResponse({
    required this.mode,
    this.assignments = const [],
    this.groups = const [],
    this.duplicates = const [],
    this.bodyLinks = const [],
    this.unsortedFaceIds = const [],
    this.merges,
  });

  final String mode;
  final List<FaceAssignment> assignments;
  final List<FaceGroup> groups;
  final List<DuplicatePeople> duplicates;
  final List<BodyLinkPlan> bodyLinks;
  final List<int> unsortedFaceIds;

  /// Only when the `people` stage was asked for.
  final List<PersonMergePlan>? merges;

  factory GroupingPlanResponse.fromJson(Map<String, dynamic> json) =>
      GroupingPlanResponse(
        mode: field<String>(json, 'mode'),
        assignments: [
          for (final a in list(json['assignments'], 'assignments'))
            FaceAssignment.fromJson(map(a, 'assignments[]')),
        ],
        groups: [
          for (final g in list(json['groups'], 'groups'))
            FaceGroup.fromJson(map(g, 'groups[]')),
        ],
        duplicates: [
          for (final d in list(json['duplicates'], 'duplicates'))
            DuplicatePeople.fromJson(map(d, 'duplicates[]')),
        ],
        bodyLinks: [
          for (final l in list(json['body_links'], 'body_links'))
            BodyLinkPlan.fromJson(map(l, 'body_links[]')),
        ],
        unsortedFaceIds: [
          for (final i in list(json['unsorted_face_ids'], 'unsorted_face_ids'))
            i as int,
        ],
        merges: json['merges'] == null
            ? null
            : [
                for (final m in list(json['merges'], 'merges'))
                  PersonMergePlan.fromJson(map(m, 'merges[]')),
              ],
      );

  Map<String, dynamic> toJson() => {
    'mode': mode,
    'assignments': [for (final a in assignments) a.toJson()],
    'groups': [for (final g in groups) g.toJson()],
    'duplicates': [for (final d in duplicates) d.toJson()],
    'body_links': [for (final l in bodyLinks) l.toJson()],
    'unsorted_face_ids': unsortedFaceIds,
    if (merges != null) 'merges': [for (final m in merges!) m.toJson()],
  };
}
