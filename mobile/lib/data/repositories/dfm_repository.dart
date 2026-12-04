import 'dart:convert';

import 'package:drift/drift.dart';

import '../db/app_database.dart';
import '../files/file_store.dart';

/// Phone-owned trained `.dfm` DeepFaceLab model metadata persisted in backed-up settings.
class DfmModelRecord {
  const DfmModelRecord({
    required this.id,
    this.personId,
    required this.name,
    required this.path,
    required this.architecture,
    required this.resolution,
    required this.iterations,
    required this.createdAt,
    required this.sha256,
    required this.sizeBytes,
  });

  final String id;
  final int? personId;
  final String name;
  final String path;
  final String architecture;
  final int resolution;
  final int iterations;
  final int createdAt;
  final String sha256;
  final int sizeBytes;

  Map<String, dynamic> toJson() => {
    'id': id,
    if (personId != null) 'person_id': personId,
    'name': name,
    'path': path,
    'architecture': architecture,
    'resolution': resolution,
    'iterations': iterations,
    'created_at': createdAt,
    'sha256': sha256,
    'size_bytes': sizeBytes,
  };

  factory DfmModelRecord.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final path = json['path'];
    if (id is! String || id.isEmpty || name is! String || path is! String) {
      throw const FormatException('Invalid DfmModelRecord JSON.');
    }
    return DfmModelRecord(
      id: id,
      personId: json['person_id'] is int ? json['person_id'] as int : null,
      name: name,
      path: path,
      architecture: json['architecture'] is String
          ? json['architecture'] as String
          : 'amp',
      resolution: json['resolution'] is int ? json['resolution'] as int : 192,
      iterations: json['iterations'] is int
          ? json['iterations'] as int
          : 50000,
      createdAt: json['created_at'] is int ? json['created_at'] as int : 0,
      sha256: json['sha256'] is String ? json['sha256'] as String : '',
      sizeBytes: json['size_bytes'] is int ? json['size_bytes'] as int : 0,
    );
  }

  static DfmModelRecord? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) return null;
      return DfmModelRecord.fromJson(parsed);
    } on FormatException {
      return null;
    }
  }
}

/// Phone-owned aligned DFL faceset archive persisted in backed-up settings.
class DfmFacesetRecord {
  const DfmFacesetRecord({
    required this.id,
    this.personId,
    required this.path,
    required this.faceCount,
    required this.createdAt,
    required this.sha256,
  });

  final String id;
  final int? personId;
  final String path;
  final int faceCount;
  final int createdAt;
  final String sha256;

  Map<String, dynamic> toJson() => {
    'id': id,
    if (personId != null) 'person_id': personId,
    'path': path,
    'face_count': faceCount,
    'created_at': createdAt,
    'sha256': sha256,
  };

  factory DfmFacesetRecord.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final path = json['path'];
    if (id is! String || id.isEmpty || path is! String) {
      throw const FormatException('Invalid DfmFacesetRecord JSON.');
    }
    return DfmFacesetRecord(
      id: id,
      personId: json['person_id'] is int ? json['person_id'] as int : null,
      path: path,
      faceCount: json['face_count'] is int ? json['face_count'] as int : 0,
      createdAt: json['created_at'] is int ? json['created_at'] as int : 0,
      sha256: json['sha256'] is String ? json['sha256'] as String : '',
    );
  }

  static DfmFacesetRecord? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) return null;
      return DfmFacesetRecord.fromJson(parsed);
    } on FormatException {
      return null;
    }
  }
}

/// Stores and manages phone-owned `.dfm` models (`dfms/<id>.dfm`) and facesets (`dfm_facesets/<id>.zip`).
class DfmRepository {
  DfmRepository(this.db, this.files);

  final AppDatabase db;
  final FileStore files;

  static const modelPrefix = 'dfm.model.v1.';
  static const facesetPrefix = 'dfm.faceset.v1.';

  Stream<List<DfmModelRecord>> watchModels() => (db.select(db.settings)
        ..where((s) => s.key.like('$modelPrefix%')))
      .watch()
      .map(_decodeModels);

  Stream<List<DfmModelRecord>> watchModelsForPerson(int personId) =>
      watchModels().map(
        (items) => items.where((m) => m.personId == personId).toList(),
      );

  Future<List<DfmModelRecord>> listModelsForPerson(int personId) async {
    final rows = await (db.select(
      db.settings,
    )..where((s) => s.key.like('$modelPrefix%'))).get();
    return _decodeModels(rows)
        .where((m) => m.personId == personId)
        .toList();
  }

  Future<DfmModelRecord?> model(String id) async =>
      DfmModelRecord.decode(await db.setting('$modelPrefix$id'));

  Future<void> saveModel(DfmModelRecord record) =>
      db.putSetting('$modelPrefix${record.id}', jsonEncode(record.toJson()));

  Future<void> deleteModel(String id) async {
    final existing = await model(id);
    await (db.delete(
      db.settings,
    )..where((s) => s.key.equals('$modelPrefix$id'))).go();
    if (existing != null && existing.path.isNotEmpty) {
      await files.delete(existing.path);
    }
  }

  Stream<List<DfmFacesetRecord>> watchFacesetsForPerson(int personId) =>
      (db.select(
        db.settings,
      )..where((s) => s.key.like('$facesetPrefix%')))
          .watch()
          .map(
            (rows) => _decodeFacesets(rows)
                .where((f) => f.personId == personId)
                .toList(),
          );

  Future<List<DfmFacesetRecord>> listFacesetsForPerson(int personId) async {
    final rows = await (db.select(
      db.settings,
    )..where((s) => s.key.like('$facesetPrefix%'))).get();
    return _decodeFacesets(rows)
        .where((f) => f.personId == personId)
        .toList();
  }

  Future<void> saveFaceset(DfmFacesetRecord record) =>
      db.putSetting('$facesetPrefix${record.id}', jsonEncode(record.toJson()));

  Future<void> deleteFaceset(String id) async {
    final existing = DfmFacesetRecord.decode(
      await db.setting('$facesetPrefix$id'),
    );
    await (db.delete(
      db.settings,
    )..where((s) => s.key.equals('$facesetPrefix$id'))).go();
    if (existing != null && existing.path.isNotEmpty) {
      await files.delete(existing.path);
    }
  }

  Future<Set<String>> referencedPaths() async {
    final rows = await (db.select(db.settings)
          ..where(
            (s) =>
                s.key.like('$modelPrefix%') | s.key.like('$facesetPrefix%'),
          ))
        .get();
    final out = <String>{};
    for (final row in rows) {
      if (row.key.startsWith(modelPrefix)) {
        final model = DfmModelRecord.decode(row.value);
        if (model != null && model.path.isNotEmpty) out.add(model.path);
      } else if (row.key.startsWith(facesetPrefix)) {
        final faceset = DfmFacesetRecord.decode(row.value);
        if (faceset != null && faceset.path.isNotEmpty) out.add(faceset.path);
      }
    }
    return out;
  }

  static List<DfmModelRecord> _decodeModels(List<SettingRow> rows) {
    final out = <DfmModelRecord>[];
    for (final row in rows) {
      final parsed = DfmModelRecord.decode(row.value);
      if (parsed != null) out.add(parsed);
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }

  static List<DfmFacesetRecord> _decodeFacesets(List<SettingRow> rows) {
    final out = <DfmFacesetRecord>[];
    for (final row in rows) {
      final parsed = DfmFacesetRecord.decode(row.value);
      if (parsed != null) out.add(parsed);
    }
    out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return out;
  }
}
