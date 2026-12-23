/// Locally stored contact record; soft-deleted via [deletedAt].
class Contact {
  /// Creates a [Contact].
  const Contact({
    this.id,
    this.importBatchId,
    this.name = '',
    required this.phoneNumber,
    this.groupTag = '',
    required this.createdAt,
    this.deletedAt,
  });

  /// Auto-increment primary key.
  final int? id;

  /// Originating import batch ID, or `null` if added manually.
  final int? importBatchId;

  /// Display name (may be empty).
  final String name;

  /// Unique normalized phone number.
  final String phoneNumber;

  /// Group or tag label.
  final String groupTag;

  /// Creation timestamp in Unix epoch milliseconds.
  final int createdAt;

  /// Soft-deletion timestamp in Unix epoch milliseconds, or `null` when active.
  final int? deletedAt;

  /// Whether this contact has been archived (soft-deleted).
  bool get isArchived => deletedAt != null;

  /// Reconstructs a [Contact] from a SQLite row map.
  factory Contact.fromMap(Map<String, Object?> map) {
    return Contact(
      id: map['id'] as int?,
      importBatchId: map['import_batch_id'] as int?,
      name: (map['name'] as String?) ?? '',
      phoneNumber: map['phone_number']! as String,
      groupTag: (map['group_tag'] as String?) ?? '',
      createdAt: map['created_at']! as int,
      deletedAt: map['deleted_at'] as int?,
    );
  }

  /// Serializes this contact into a SQLite column map.
  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'import_batch_id': importBatchId,
    'name': name,
    'phone_number': phoneNumber,
    'group_tag': groupTag,
    'created_at': createdAt,
    'deleted_at': deletedAt,
  };

  /// Returns a copy with updated fields.
  Contact copyWith({
    int? id,
    int? importBatchId,
    bool clearImportBatchId = false,
    String? name,
    String? phoneNumber,
    String? groupTag,
    int? createdAt,
    int? deletedAt,
    bool clearDeletedAt = false,
  }) {
    return Contact(
      id: id ?? this.id,
      importBatchId: clearImportBatchId
          ? null
          : (importBatchId ?? this.importBatchId),
      name: name ?? this.name,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      groupTag: groupTag ?? this.groupTag,
      createdAt: createdAt ?? this.createdAt,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Contact &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          importBatchId == other.importBatchId &&
          name == other.name &&
          phoneNumber == other.phoneNumber &&
          groupTag == other.groupTag &&
          createdAt == other.createdAt &&
          deletedAt == other.deletedAt;

  @override
  int get hashCode => Object.hash(
    id,
    importBatchId,
    name,
    phoneNumber,
    groupTag,
    createdAt,
    deletedAt,
  );
}
