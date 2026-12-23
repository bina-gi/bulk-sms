import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/utils/phone_normalizer.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/services/contact_import_service.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Uint8List _csvBytes(String text) => Uint8List.fromList(utf8.encode(text));

Uint8List _xlsxBytes(List<List<CellValue?>> rows) {
  final excel = Excel.createExcel();
  final sheet = excel[excel.getDefaultSheet()!];
  for (final row in rows) {
    sheet.appendRow(row);
  }
  return Uint8List.fromList(excel.encode()!);
}

void main() {
  sqfliteFfiInit();

  late AppDatabase appDb;
  late ImportBatchRepository batchRepo;
  late ContactRepository contactRepo;
  late ContactImportService importService;

  setUp(() async {
    appDb = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await appDb.database;
    batchRepo = ImportBatchRepository(appDb);
    contactRepo = ContactRepository(appDb);
    importService = ContactImportService(
      appDatabase: appDb,
      importBatchRepository: batchRepo,
      contactRepository: contactRepo,
    );
  });

  tearDown(() async {
    await appDb.close();
  });

  test(
    'imports CSV with BOM, CRLF, blanks, missing names, and invalid rows',
    () async {
      const csv =
          '\uFEFFPhone,Name,Tag\r\n'
          '0911223344,Abebe,\r\n'
          '   ,   ,   \r\n'
          ',MissingPhone,VIP\r\n'
          '911223345.0,,CustomTag\r\n'
          '+14155552671,Foreign,VIP\r\n'
          '0911223344,DuplicateInFile,Other\r\n';

      final bytes = _csvBytes(csv);
      final preview = await importService.previewFile(
        bytes: bytes,
        fileType: ImportFileType.csv,
      );
      expect(preview.headers, ['Phone', 'Name', 'Tag']);
      expect(preview.rows, hasLength(5));

      final summary = await importService.importContacts(
        bytes: bytes,
        fileName: 'clients_dec.csv',
        fileType: ImportFileType.csv,
        mapping: const ImportColumnMapping(
          phoneColumnIndex: 0,
          nameColumnIndex: 1,
          groupTagColumnIndex: 2,
        ),
        nowMs: 1000,
      );

      expect(summary.totalRows, 5);
      expect(summary.importedCount, 2);
      expect(summary.skippedCount, 1);
      expect(summary.updatedCount, 0);
      expect(summary.invalidRows, [
        const InvalidImportRow(
          rowNumber: 4,
          rawPhone: '',
          reason: PhoneValidationError.empty,
        ),
        const InvalidImportRow(
          rowNumber: 6,
          rawPhone: '+14155552671',
          reason: PhoneValidationError.unsupportedCountryCode,
        ),
      ]);

      final contacts = await contactRepo.getAll();
      expect(contacts, hasLength(2));
      expect(contacts.map((c) => (c.phoneNumber, c.name, c.groupTag)).toSet(), {
        ('+251911223344', 'Abebe', 'clients_dec.csv'),
        ('+251911223345', '', 'CustomTag'),
      });

      final batch = await batchRepo.findById(summary.batchId);
      expect(batch?.importedCount, 2);
    },
  );

  test(
    'imports XLSX with float numbers, blanks, and headerless mapping',
    () async {
      final bytes = _xlsxBytes([
        [DoubleCellValue(911223301.0), TextCellValue('Hana')],
        [null, null],
        [IntCellValue(712345678), TextCellValue('')],
        [TextCellValue('12345'), TextCellValue('Short')],
      ]);

      final summary = await importService.importContacts(
        bytes: bytes,
        fileName: 'march.xlsx',
        fileType: ImportFileType.xlsx,
        mapping: const ImportColumnMapping(
          phoneColumnIndex: 0,
          nameColumnIndex: 1,
          hasHeader: false,
        ),
        nowMs: 2000,
      );

      expect(summary.totalRows, 3);
      expect(summary.importedCount, 2);
      expect(summary.invalidRows, [
        const InvalidImportRow(
          rowNumber: 4,
          rawPhone: '12345',
          reason: PhoneValidationError.invalidLength,
        ),
      ]);

      final contacts = await contactRepo.getAll();
      expect(contacts.map((c) => (c.phoneNumber, c.name, c.groupTag)).toSet(), {
        ('+251911223301', 'Hana', 'march.xlsx'),
        ('+251712345678', '', 'march.xlsx'),
      });
    },
  );

  test(
    'handles DB duplicates (skip vs update) and restores archived contacts',
    () async {
      final active = await contactRepo.insert(
        const Contact(
          name: 'Old Active',
          phoneNumber: '+251911111111',
          groupTag: 'old',
          createdAt: 500,
        ),
      );
      final archived = await contactRepo.insert(
        const Contact(
          name: 'Archived User',
          phoneNumber: '+251922222222',
          groupTag: 'old_batch',
          createdAt: 500,
        ),
      );
      await contactRepo.archive(archived.id!, deletedAtMs: 800);

      // 1. Skip strategy: active is skipped, archived is restored.
      final skipSummary = await importService.importContacts(
        bytes: _csvBytes(
          'phone,name,tag\n'
          '0911111111,New Active,new_tag\n'
          '0922222222,Restored Name,new_tag\n',
        ),
        fileName: 'skip.csv',
        fileType: ImportFileType.csv,
        mapping: const ImportColumnMapping(
          phoneColumnIndex: 0,
          nameColumnIndex: 1,
          groupTagColumnIndex: 2,
          duplicateStrategy: DuplicateStrategy.skip,
        ),
        nowMs: 1000,
      );

      expect(skipSummary.skippedCount, 1);
      expect(skipSummary.restoredCount, 1);
      expect(skipSummary.importedCount, 1);

      final activeAfterSkip = await contactRepo.findById(active.id!);
      expect(activeAfterSkip?.name, 'Old Active');
      expect(activeAfterSkip?.groupTag, 'old');

      final restoredAfterSkip = await contactRepo.findById(archived.id!);
      expect(restoredAfterSkip, isNotNull);
      expect(restoredAfterSkip?.isArchived, isFalse);
      expect(restoredAfterSkip?.name, 'Archived User');
      expect(restoredAfterSkip?.importBatchId, skipSummary.batchId);

      // Archive again and test Update strategy.
      await contactRepo.archive(archived.id!, deletedAtMs: 1500);
      final updateSummary = await importService.importContacts(
        bytes: _csvBytes(
          'phone,name,tag\n'
          '0911111111,Updated Active,updated_tag\n'
          '0911111111,Updated Active Again,final_tag\n'
          '0922222222,Updated Restored,restored_tag\n',
        ),
        fileName: 'update.csv',
        fileType: ImportFileType.csv,
        mapping: const ImportColumnMapping(
          phoneColumnIndex: 0,
          nameColumnIndex: 1,
          groupTagColumnIndex: 2,
          duplicateStrategy: DuplicateStrategy.update,
        ),
        nowMs: 2000,
      );

      expect(updateSummary.updatedCount, 3);
      expect(updateSummary.restoredCount, 1);

      final activeAfterUpdate = await contactRepo.findById(active.id!);
      expect(activeAfterUpdate?.name, 'Updated Active Again');
      expect(activeAfterUpdate?.groupTag, 'final_tag');

      final restoredAfterUpdate = await contactRepo.findById(archived.id!);
      expect(restoredAfterUpdate?.isArchived, isFalse);
      expect(restoredAfterUpdate?.name, 'Updated Restored');
      expect(restoredAfterUpdate?.groupTag, 'restored_tag');
    },
  );

  test(
    'rolls back entire batch when a SQLite failure occurs mid-transaction',
    () async {
      final db = await appDb.database;
      await db.execute('''
      CREATE TEMP TRIGGER fail_third_contact
      BEFORE INSERT ON contacts
      WHEN NEW.phone_number = '+251911000003'
      BEGIN
        SELECT RAISE(ABORT, 'simulated failure');
      END;
    ''');

      final bytes = _csvBytes(
        'phone,name\n'
        '0911000001,One\n'
        '0911000002,Two\n'
        '0911000003,Three\n',
      );

      await expectLater(
        importService.importContacts(
          bytes: bytes,
          fileName: 'rollback.csv',
          fileType: ImportFileType.csv,
          mapping: const ImportColumnMapping(
            phoneColumnIndex: 0,
            nameColumnIndex: 1,
          ),
        ),
        throwsA(isA<AppDatabaseException>()),
      );

      expect(await contactRepo.getAll(includeDeleted: true), isEmpty);
      expect(await batchRepo.getAll(), isEmpty);
    },
  );

  test('imports 5,000 rows in a single transaction', () async {
    final buffer = StringBuffer('phone,name,tag\n');
    for (var i = 0; i < 5000; i++) {
      final suffix = i.toString().padLeft(8, '0');
      buffer.writeln('09$suffix,Contact $i,Bulk5K');
    }

    final summary = await importService.importContacts(
      bytes: _csvBytes(buffer.toString()),
      fileName: 'five_thousand.csv',
      fileType: ImportFileType.csv,
      mapping: const ImportColumnMapping(
        phoneColumnIndex: 0,
        nameColumnIndex: 1,
        groupTagColumnIndex: 2,
      ),
      nowMs: 9000,
    );

    expect(summary.totalRows, 5000);
    expect(summary.importedCount, 5000);
    expect(summary.invalidRows, isEmpty);

    final contacts = await contactRepo.getAll();
    expect(contacts, hasLength(5000));
    final batch = await batchRepo.findById(summary.batchId);
    expect(batch?.importedCount, 5000);
  });
}
