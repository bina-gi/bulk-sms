import 'dart:isolate';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/utils/phone_normalizer.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/services/csv_parser.dart';
import 'package:bulk_sms/features/contacts/services/excel_parser.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Orchestrates background Isolate parsing/validation and atomic SQLite import.
class ContactImportService {
  /// Creates a [ContactImportService].
  const ContactImportService({
    required AppDatabase appDatabase,
    required ImportBatchRepository importBatchRepository,
    required ContactRepository contactRepository,
  }) : _appDatabase = appDatabase,
       _importBatchRepository = importBatchRepository,
       _contactRepository = contactRepository;

  final AppDatabase _appDatabase;
  final ImportBatchRepository _importBatchRepository;
  final ContactRepository _contactRepository;

  /// Parses [bytes] in a background [Isolate] and returns a 5-row [ImportPreview].
  Future<ImportPreview> previewFile({
    required Uint8List bytes,
    required ImportFileType fileType,
    bool hasHeader = true,
  }) {
    return Isolate.run(
      () => _previewInIsolate(
        bytes: bytes,
        fileType: fileType,
        hasHeader: hasHeader,
      ),
    );
  }

  /// Parses, validates, deduplicates in an [Isolate], and persists all rows
  /// inside a single SQLite transaction using `batch.commit(noResult: true)`.
  Future<ImportSummary> importContacts({
    required Uint8List bytes,
    required String fileName,
    required ImportFileType fileType,
    required ImportColumnMapping mapping,
    int? nowMs,
  }) async {
    final effectiveTag = mapping.defaultGroupTag.trim().isNotEmpty
        ? mapping.defaultGroupTag.trim()
        : fileName;

    final parsed = await Isolate.run(
      () => _parseAndValidateInIsolate(
        bytes: bytes,
        fileType: fileType,
        mapping: mapping,
        effectiveDefaultTag: effectiveTag,
      ),
    );

    final timestamp = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    return _appDatabase.runInTransaction((txn) async {
      final phoneIndex = await _contactRepository.getPhoneIndex(executor: txn);
      final batchRecord = await _importBatchRepository.insert(
        ImportBatch(
          fileName: fileName,
          fileType: fileType,
          importedCount: 0,
          createdAt: timestamp,
        ),
        executor: txn,
      );
      final batchId = batchRecord.id!;

      final inserts = <Contact>[];
      final updates =
          <({int id, int importBatchId, String name, String groupTag})>[];
      final restores = <({int id, int importBatchId})>[];

      var importedCount = 0;
      var dbSkippedCount = 0;
      var dbUpdatedCount = 0;
      var restoredCount = 0;

      for (final candidate in parsed.candidates) {
        final existing = phoneIndex[candidate.phoneNumber];
        if (existing == null) {
          inserts.add(
            Contact(
              importBatchId: batchId,
              name: candidate.name,
              phoneNumber: candidate.phoneNumber,
              groupTag: candidate.groupTag,
              createdAt: timestamp,
            ),
          );
          importedCount++;
          continue;
        }

        if (mapping.duplicateStrategy == DuplicateStrategy.update) {
          updates.add((
            id: existing.id,
            importBatchId: batchId,
            name: candidate.name,
            groupTag: candidate.groupTag,
          ));
          dbUpdatedCount++;
          if (existing.isArchived) {
            restoredCount++;
          }
        } else if (existing.isArchived) {
          // Archived contacts are restored when re-imported even under skip.
          restores.add((id: existing.id, importBatchId: batchId));
          restoredCount++;
          importedCount++;
        } else {
          dbSkippedCount++;
        }
      }

      await _contactRepository.applyImportBatch(
        txn,
        inserts: inserts,
        updates: updates,
        restores: restores,
      );
      await _importBatchRepository.updateImportedCount(
        batchId,
        importedCount,
        executor: txn,
      );

      return ImportSummary(
        batchId: batchId,
        totalRows: parsed.totalRows,
        importedCount: importedCount,
        skippedCount: parsed.inFileSkippedCount + dbSkippedCount,
        updatedCount: parsed.inFileUpdatedCount + dbUpdatedCount,
        restoredCount: restoredCount,
        invalidRows: parsed.invalidRows,
      );
    });
  }
}

/// Riverpod provider for [ContactImportService].
final contactImportServiceProvider = Provider<ContactImportService>(
  (ref) => ContactImportService(
    appDatabase: ref.watch(appDatabaseProvider),
    importBatchRepository: ref.watch(importBatchRepositoryProvider),
    contactRepository: ref.watch(contactRepositoryProvider),
  ),
);

List<List<String>> _parseByType(Uint8List bytes, ImportFileType fileType) {
  return switch (fileType) {
    ImportFileType.csv => CsvParser.parseBytes(bytes),
    ImportFileType.xlsx => ExcelParser.parseBytes(bytes),
  };
}

ImportPreview _previewInIsolate({
  required Uint8List bytes,
  required ImportFileType fileType,
  required bool hasHeader,
}) {
  return ImportPreview.fromRows(
    _parseByType(bytes, fileType),
    hasHeader: hasHeader,
  );
}

ParsedImportResult _parseAndValidateInIsolate({
  required Uint8List bytes,
  required ImportFileType fileType,
  required ImportColumnMapping mapping,
  required String effectiveDefaultTag,
}) {
  final rows = _parseByType(bytes, fileType);
  if (rows.isEmpty) {
    return const ParsedImportResult(
      totalRows: 0,
      candidates: [],
      inFileSkippedCount: 0,
      inFileUpdatedCount: 0,
      invalidRows: [],
    );
  }

  final startIndex = mapping.hasHeader ? 1 : 0;
  var totalRows = 0;
  var inFileSkippedCount = 0;
  var inFileUpdatedCount = 0;

  final invalidRows = <InvalidImportRow>[];
  final seenByPhone = <String, int>{};
  final candidates = <ParsedContactCandidate>[];

  for (var i = startIndex; i < rows.length; i++) {
    final row = rows[i];
    if (row.every((cell) => cell.trim().isEmpty)) {
      continue;
    }

    totalRows++;
    final rowNumber = i + 1;
    final rawPhone =
        mapping.phoneColumnIndex >= 0 && mapping.phoneColumnIndex < row.length
        ? row[mapping.phoneColumnIndex]
        : '';
    final rawName =
        mapping.nameColumnIndex != null &&
            mapping.nameColumnIndex! >= 0 &&
            mapping.nameColumnIndex! < row.length
        ? row[mapping.nameColumnIndex!].trim()
        : '';
    final mappedTag =
        mapping.groupTagColumnIndex != null &&
            mapping.groupTagColumnIndex! >= 0 &&
            mapping.groupTagColumnIndex! < row.length
        ? row[mapping.groupTagColumnIndex!].trim()
        : '';
    final groupTag = mappedTag.isNotEmpty ? mappedTag : effectiveDefaultTag;

    final normalized = PhoneNormalizer.normalize(rawPhone);
    if (!normalized.isValid) {
      invalidRows.add(
        InvalidImportRow(
          rowNumber: rowNumber,
          rawPhone: rawPhone.trim(),
          reason: normalized.error!,
        ),
      );
      continue;
    }

    final phone = normalized.normalized!;
    final existingIndex = seenByPhone[phone];
    if (existingIndex != null) {
      if (mapping.duplicateStrategy == DuplicateStrategy.update) {
        candidates[existingIndex] = ParsedContactCandidate(
          phoneNumber: phone,
          name: rawName,
          groupTag: groupTag,
        );
        inFileUpdatedCount++;
      } else {
        inFileSkippedCount++;
      }
      continue;
    }

    seenByPhone[phone] = candidates.length;
    candidates.add(
      ParsedContactCandidate(
        phoneNumber: phone,
        name: rawName,
        groupTag: groupTag,
      ),
    );
  }

  return ParsedImportResult(
    totalRows: totalRows,
    candidates: candidates,
    inFileSkippedCount: inFileSkippedCount,
    inFileUpdatedCount: inFileUpdatedCount,
    invalidRows: invalidRows,
  );
}
