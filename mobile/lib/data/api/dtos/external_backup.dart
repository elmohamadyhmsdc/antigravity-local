class BackupDrive {
  const BackupDrive({
    required this.letter,
    required this.label,
    required this.fileSystem,
    required this.totalBytes,
    required this.freeBytes,
    this.isSystem = false,
    this.hasExistingBackup = false,
    this.maxFileBytes,
  });

  factory BackupDrive.fromJson(Map<String, dynamic> json) => BackupDrive(
    letter: json['letter'] as String,
    label: json['label'] as String,
    fileSystem: json['fs_type'] as String,
    totalBytes: json['total_bytes'] as int,
    freeBytes: json['free_bytes'] as int,
    isSystem: json['is_system'] as bool,
    hasExistingBackup: json['has_existing_backup'] as bool,
    maxFileBytes: json['max_file_bytes'] as int?,
  );

  final String letter, label, fileSystem;
  final int totalBytes, freeBytes;
  final bool isSystem, hasExistingBackup;
  final int? maxFileBytes;
}

class BackupPlanItem {
  const BackupPlanItem({
    required this.assetId,
    required this.bucket,
    required this.targetPath,
    required this.fileName,
    required this.size,
    required this.modifiedAt,
    this.originalPath,
    this.scanStatus,
    this.scanError,
    this.sha256,
  });

  final String assetId, bucket, targetPath, fileName;
  final String? originalPath, scanStatus, scanError, sha256;
  final int size, modifiedAt;

  Map<String, Object?> toJson() => {
    'asset_id': assetId,
    'bucket': bucket,
    'target_rel_path': targetPath,
    'original_rel_path': originalPath,
    'file_name': fileName,
    'size_bytes': size,
    'modified_at': modifiedAt,
    'scan_status': scanStatus,
    'scan_error': scanError,
    'sha256': sha256,
  };
}

class BackupPlanResult {
  const BackupPlanResult({
    required this.itemKey,
    required this.assetId,
    required this.status,
    required this.targetPath,
    required this.offset,
  });

  factory BackupPlanResult.fromJson(Map<String, dynamic> json) =>
      BackupPlanResult(
        itemKey: json['item_key'] as String,
        assetId: json['asset_id'] as String,
        status: json['status'] as String,
        targetPath: json['target_rel_path'] as String,
        offset: json['partial_offset'] as int,
      );

  final String itemKey, assetId, status, targetPath;
  final int offset;
}

class PcBackupRun {
  const PcBackupRun(this.id, this.status, this.counts);

  factory PcBackupRun.fromJson(Map<String, dynamic> json) => PcBackupRun(
    json['run_id'] as String,
    json['status'] as String,
    Map<String, int>.from(json['counts'] as Map),
  );

  final String id, status;
  final Map<String, int> counts;
}
