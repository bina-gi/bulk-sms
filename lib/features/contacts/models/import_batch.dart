import 'package:bulk_sms/core/database/db_enum.dart';

/// Supported import file formats.
enum ImportFileType {
  csv('csv'),
  xlsx('xlsx');

  const ImportFileType(this.dbValue);

  /// String representation stored in SQLite.
  final String dbValue;

  /// Parses an [ImportFileType] from its persisted SQLite value.
  static ImportFileType fromDbValue(String raw) => enumFromDbValue(
    ImportFileType.values,
    raw,
    (value) => value.dbValue,
    fieldName: 'file_type',
  );
}

/// Metadata for a CSV or Excel contact import batch.
class ImportBatch {
  /// Creates an [ImportBatch].
  const ImportBatch({
    this.id,
    required this.fileName,
    required this.fileType,
    this.importedCount = 0,
    required this.createdAt,
  });

  /// Auto-increment primary key.
  final int? id;

  /// Original imported file name.
  final String fileName;

  /// Source file format (`csv` or `xlsx`).
  final ImportFileType fileType;

  /// Count of contacts imported in this batch.
  final int importedCount;

  /// Creation timestamp in Unix epoch milliseconds.
  final int createdAt;

  /// Reconstructs an [ImportBatch] from a SQLite row map.
  factory ImportBatch.fromMap(Map<String, Object?> map) {
    return ImportBatch(
      id: map['id'] as int?,
      fileName: map['file_name']! as String,
      fileType: ImportFileType.fromDbValue(map['file_type']! as String),
      importedCount: map['imported_count']! as int,
      createdAt: map['created_at']! as int,
    );
  }

  /// Serializes this batch into a SQLite column map.
  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'file_name': fileName,
    'file_type': fileType.dbValue,
    'imported_count': importedCount,
    'created_at': createdAt,
  };

  /// Returns a copy with updated fields.
  ImportBatch copyWith({
    int? id,
    String? fileName,
    ImportFileType? fileType,
    int? importedCount,
    int? createdAt,
  }) {
    return ImportBatch(
      id: id ?? this.id,
      fileName: fileName ?? this.fileName,
      fileType: fileType ?? this.fileType,
      importedCount: importedCount ?? this.importedCount,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ImportBatch &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          fileName == other.fileName &&
          fileType == other.fileType &&
          importedCount == other.importedCount &&
          createdAt == other.createdAt;

  @override
  int get hashCode =>
      Object.hash(id, fileName, fileType, importedCount, createdAt);
}

/// Aggregated sent vs successful delivery counts for an import batch or contact.
class DeliveryCounts {
  /// Creates a [DeliveryCounts] summary.
  const DeliveryCounts({this.sentCount = 0, this.successfulCount = 0});

  /// Total dispatched/attempted SMS rows (`sent`, `delivered`, `failed`, or `sending`).
  final int sentCount;

  /// Successful SMS rows (`sent` or `delivered`).
  final int successfulCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DeliveryCounts &&
          runtimeType == other.runtimeType &&
          sentCount == other.sentCount &&
          successfulCount == other.successfulCount;

  @override
  int get hashCode => Object.hash(sentCount, successfulCount);
}
