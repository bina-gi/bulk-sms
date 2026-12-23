import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/screens/import_wizard_controller.dart';
import 'package:bulk_sms/features/contacts/services/contact_import_service.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeContactFilePicker implements ContactFilePicker {
  _FakeContactFilePicker(this._handler);

  final Future<PickedImportFile?> Function() _handler;

  @override
  Future<PickedImportFile?> pickContactFile() => _handler();
}

class _SlowImportService extends ContactImportService {
  _SlowImportService({
    required super.appDatabase,
    required super.importBatchRepository,
    required super.contactRepository,
  });

  int importCalls = 0;
  final Completer<void> gate = Completer<void>();

  @override
  Future<ImportSummary> importContacts({
    required Uint8List bytes,
    required String fileName,
    required ImportFileType fileType,
    required ImportColumnMapping mapping,
    int? nowMs,
  }) async {
    importCalls++;
    await gate.future;
    return const ImportSummary(
      batchId: 1,
      totalRows: 1,
      importedCount: 1,
      skippedCount: 0,
      updatedCount: 0,
      restoredCount: 0,
      invalidRows: [],
    );
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase appDb;

  setUp(() async {
    appDb = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await appDb.database;
  });

  tearDown(() async {
    await appDb.close();
  });

  ProviderContainer createContainer({
    required Future<PickedImportFile?> Function() onPick,
    ContactImportService? importServiceOverride,
  }) {
    return ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(appDb),
        contactFilePickerProvider.overrideWithValue(
          _FakeContactFilePicker(onPick),
        ),
        if (importServiceOverride != null)
          contactImportServiceProvider.overrideWithValue(importServiceOverride),
      ],
    );
  }

  test(
    'resolveImportFileType handles csv, xlsx, and rejects unsupported types',
    () {
      expect(resolveImportFileType('contacts.CSV'), ImportFileType.csv);
      expect(resolveImportFileType('sheet.xlsx'), ImportFileType.xlsx);
      expect(
        () => resolveImportFileType('notes.pdf'),
        throwsA(isA<AppImportException>()),
      );
    },
  );

  test(
    'handles picker cancel cleanly without leaving error or advancing',
    () async {
      final container = createContainer(onPick: () async => null);
      addTearDown(container.dispose);

      final controller = container.read(
        importWizardControllerProvider.notifier,
      );
      await controller.pickFile();

      final state = container.read(importWizardControllerProvider);
      expect(state.step, ImportWizardStep.pickFile);
      expect(state.isLoading, isFalse);
      expect(state.error, isNull);
    },
  );

  test(
    'handles empty, corrupt, and unsupported files with typed errors',
    () async {
      final emptyContainer = createContainer(
        onPick: () async => PickedImportFile(
          name: 'empty.csv',
          bytes: Uint8List(0),
          fileType: ImportFileType.csv,
        ),
      );
      addTearDown(emptyContainer.dispose);
      await emptyContainer
          .read(importWizardControllerProvider.notifier)
          .pickFile();
      expect(
        emptyContainer.read(importWizardControllerProvider).error?.code,
        'EMPTY_FILE',
      );

      final corruptContainer = createContainer(
        onPick: () async => PickedImportFile(
          name: 'bad.xlsx',
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          fileType: ImportFileType.xlsx,
        ),
      );
      addTearDown(corruptContainer.dispose);
      await corruptContainer
          .read(importWizardControllerProvider.notifier)
          .pickFile();
      expect(
        corruptContainer.read(importWizardControllerProvider).error?.code,
        'XLSX_DECODE_ERROR',
      );

      final unsupportedContainer = createContainer(
        onPick: () async => throw const AppImportException(
          'Unsupported',
          code: 'UNSUPPORTED_FILE_TYPE',
        ),
      );
      addTearDown(unsupportedContainer.dispose);
      await unsupportedContainer
          .read(importWizardControllerProvider.notifier)
          .pickFile();
      expect(
        unsupportedContainer.read(importWizardControllerProvider).error?.code,
        'UNSUPPORTED_FILE_TYPE',
      );
    },
  );

  test('validates column mappings and toggles header preview', () async {
    final csvBytes = Uint8List.fromList(
      utf8.encode('Phone,Name,Tag\n0911223344,Abebe,VIP\n'),
    );
    final container = createContainer(
      onPick: () async => PickedImportFile(
        name: 'contacts.csv',
        bytes: csvBytes,
        fileType: ImportFileType.csv,
      ),
    );
    addTearDown(container.dispose);

    final controller = container.read(importWizardControllerProvider.notifier);
    await controller.pickFile();

    var state = container.read(importWizardControllerProvider);
    expect(state.step, ImportWizardStep.mapColumns);
    expect(state.preview?.headers, ['Phone', 'Name', 'Tag']);
    expect(state.preview?.rows, hasLength(1));

    // Missing phone column fails validation.
    await controller.startImport();
    state = container.read(importWizardControllerProvider);
    expect(state.step, ImportWizardStep.mapColumns);
    expect(state.error, isA<AppValidationException>());

    // Duplicate column mapping fails validation.
    controller.setPhoneColumn(0);
    controller.setNameColumn(0);
    expect(
      container.read(importWizardControllerProvider).mappingValidationError,
      isNotNull,
    );

    controller.setNameColumn(1);
    controller.setGroupTagColumn(1);
    expect(
      container.read(importWizardControllerProvider).mappingValidationError,
      isNotNull,
    );

    controller.setGroupTagColumn(2);
    expect(
      container.read(importWizardControllerProvider).mappingValidationError,
      isNull,
    );

    await controller.toggleHasHeader(false);
    state = container.read(importWizardControllerProvider);
    expect(state.hasHeader, isFalse);
    expect(state.preview?.rows, hasLength(2));
  });

  test('blocks double submission while import is in flight', () async {
    final slowService = _SlowImportService(
      appDatabase: appDb,
      importBatchRepository: ImportBatchRepository(appDb),
      contactRepository: ContactRepository(appDb),
    );
    final csvBytes = Uint8List.fromList(
      utf8.encode('Phone,Name\n0911223344,Abebe\n'),
    );

    final container = createContainer(
      onPick: () async => PickedImportFile(
        name: 'contacts.csv',
        bytes: csvBytes,
        fileType: ImportFileType.csv,
      ),
      importServiceOverride: slowService,
    );
    addTearDown(container.dispose);

    final controller = container.read(importWizardControllerProvider.notifier);
    await controller.pickFile();
    controller.setPhoneColumn(0);
    controller.setNameColumn(1);

    final firstCall = controller.startImport();
    final secondCall = controller.startImport();

    expect(
      container.read(importWizardControllerProvider).step,
      ImportWizardStep.importing,
    );
    slowService.gate.complete();
    await Future.wait([firstCall, secondCall]);

    expect(slowService.importCalls, 1);
    expect(
      container.read(importWizardControllerProvider).step,
      ImportWizardStep.summary,
    );
  });

  test(
    'executes full import round trip and produces invalid row details',
    () async {
      final csvBytes = Uint8List.fromList(
        utf8.encode(
          'Phone,Name\n'
          '0911223344,Abebe\n'
          '12345,Short\n',
        ),
      );

      final container = createContainer(
        onPick: () async => PickedImportFile(
          name: 'real.csv',
          bytes: csvBytes,
          fileType: ImportFileType.csv,
        ),
      );
      addTearDown(container.dispose);

      final controller = container.read(
        importWizardControllerProvider.notifier,
      );
      await controller.pickFile();
      controller.setPhoneColumn(0);
      controller.setNameColumn(1);
      await controller.startImport();

      final state = container.read(importWizardControllerProvider);
      expect(state.step, ImportWizardStep.summary);
      expect(state.summary?.totalRows, 2);
      expect(state.summary?.importedCount, 1);
      expect(state.summary?.invalidCount, 1);
      expect(state.summary?.invalidRows.first.rowNumber, 3);
    },
  );
}
