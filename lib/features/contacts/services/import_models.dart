import 'package:bulk_sms/core/utils/phone_normalizer.dart';

/// How duplicate phone numbers (in-file or already in SQLite) are handled.
enum DuplicateStrategy {
  /// Keep the first/existing contact and skip subsequent duplicates.
  skip,

  /// Update existing contact's `name` and `groupTag` from the imported row.
  update,
}

/// Column mapping and import options chosen by the user in the preview step.
class ImportColumnMapping {
  /// Creates an [ImportColumnMapping].
  const ImportColumnMapping({
    required this.phoneColumnIndex,
    this.nameColumnIndex,
    this.groupTagColumnIndex,
    this.hasHeader = true,
    this.defaultGroupTag = '',
    this.duplicateStrategy = DuplicateStrategy.skip,
  });

  /// Zero-based column index containing phone numbers (required).
  final int phoneColumnIndex;

  /// Optional zero-based column index containing contact names.
  final int? nameColumnIndex;

  /// Optional zero-based column index containing group/tag labels.
  final int? groupTagColumnIndex;

  /// Whether row 1 in the spreadsheet is a header row.
  final bool hasHeader;

  /// Fallback group/tag applied when [groupTagColumnIndex] is unset or blank.
  final String defaultGroupTag;

  /// Duplicate resolution rule (`skip` or `update`).
  final DuplicateStrategy duplicateStrategy;
}

/// 5-row preview generated from parsed CSV or XLSX rows.
class ImportPreview {
  /// Creates an [ImportPreview].
  const ImportPreview({
    required this.headers,
    required this.rows,
    required this.hasHeader,
    required this.totalColumnCount,
  });

  /// Maximum number of data rows shown in the import preview table.
  static const int maxPreviewRows = 5;

  /// Builds a preview from [rawRows], toggling [hasHeader].
  factory ImportPreview.fromRows(
    List<List<String>> rawRows, {
    bool hasHeader = true,
  }) {
    if (rawRows.isEmpty) {
      return ImportPreview(
        headers: const [],
        rows: const [],
        hasHeader: hasHeader,
        totalColumnCount: 0,
      );
    }

    var columnCount = 0;
    for (final row in rawRows.take(maxPreviewRows + 1)) {
      if (row.length > columnCount) {
        columnCount = row.length;
      }
    }

    final List<String> headers;
    final Iterable<List<String>> dataSource;
    if (hasHeader) {
      final firstRow = rawRows.first;
      headers = List<String>.generate(columnCount, (index) {
        final raw = index < firstRow.length ? firstRow[index].trim() : '';
        return raw.isEmpty ? 'Column ${index + 1}' : raw;
      }, growable: false);
      dataSource = rawRows.skip(1);
    } else {
      headers = List<String>.generate(
        columnCount,
        (index) => 'Column ${index + 1}',
        growable: false,
      );
      dataSource = rawRows;
    }

    final previewRows = dataSource
        .where((row) => row.any((cell) => cell.trim().isNotEmpty))
        .take(maxPreviewRows)
        .map(
          (row) => List<String>.generate(
            columnCount,
            (index) => index < row.length ? row[index] : '',
            growable: false,
          ),
        )
        .toList(growable: false);

    return ImportPreview(
      headers: headers,
      rows: previewRows,
      hasHeader: hasHeader,
      totalColumnCount: columnCount,
    );
  }

  /// Column headers displayed above the preview table.
  final List<String> headers;

  /// Up to 5 normalized-width preview rows.
  final List<List<String>> rows;

  /// Whether the first row of the source file was treated as a header.
  final bool hasHeader;

  /// Number of columns detected across the preview slice.
  final int totalColumnCount;
}

/// Details for a row rejected during import validation.
class InvalidImportRow {
  /// Creates an [InvalidImportRow].
  const InvalidImportRow({
    required this.rowNumber,
    required this.rawPhone,
    required this.reason,
  });

  /// 1-based row number in the source file.
  final int rowNumber;

  /// Raw phone cell text prior to normalization.
  final String rawPhone;

  /// Typed validation error from [PhoneNormalizer].
  final PhoneValidationError reason;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InvalidImportRow &&
          runtimeType == other.runtimeType &&
          rowNumber == other.rowNumber &&
          rawPhone == other.rawPhone &&
          reason == other.reason;

  @override
  int get hashCode => Object.hash(rowNumber, rawPhone, reason);
}

/// Validated contact candidate produced inside the background parsing isolate.
class ParsedContactCandidate {
  /// Creates a [ParsedContactCandidate].
  const ParsedContactCandidate({
    required this.phoneNumber,
    required this.name,
    required this.groupTag,
  });

  /// Normalized canonical `+251XXXXXXXXX` phone number.
  final String phoneNumber;

  /// Contact display name (may be empty).
  final String name;

  /// Contact group/tag (defaults to filename if blank).
  final String groupTag;
}

/// Result returned by the background parsing isolate before SQLite persistence.
class ParsedImportResult {
  /// Creates a [ParsedImportResult].
  const ParsedImportResult({
    required this.totalRows,
    required this.candidates,
    required this.inFileSkippedCount,
    required this.inFileUpdatedCount,
    required this.invalidRows,
  });

  /// Total non-blank data rows inspected.
  final int totalRows;

  /// Deduplicated valid contacts ready for transactional persistence.
  final List<ParsedContactCandidate> candidates;

  /// Duplicates skipped within the imported file.
  final int inFileSkippedCount;

  /// Duplicates collapsed/updated within the imported file.
  final int inFileUpdatedCount;

  /// Rejected rows with 1-based source row numbers and reasons.
  final List<InvalidImportRow> invalidRows;
}

/// Final summary produced after committing an import batch to SQLite.
class ImportSummary {
  /// Creates an [ImportSummary].
  const ImportSummary({
    required this.batchId,
    required this.totalRows,
    required this.importedCount,
    required this.skippedCount,
    required this.updatedCount,
    required this.restoredCount,
    required this.invalidRows,
  });

  /// Created `import_batches.id`.
  final int batchId;

  /// Total non-blank data rows processed.
  final int totalRows;

  /// Newly inserted (or restored under `skip`) contacts.
  final int importedCount;

  /// Duplicate rows skipped (in-file and database).
  final int skippedCount;

  /// Duplicate rows updated (in-file and database).
  final int updatedCount;

  /// Previously archived contacts restored (`deleted_at` cleared).
  final int restoredCount;

  /// Invalid rows with 1-based source row numbers and typed reasons.
  final List<InvalidImportRow> invalidRows;

  /// Count of invalid rows.
  int get invalidCount => invalidRows.length;
}
