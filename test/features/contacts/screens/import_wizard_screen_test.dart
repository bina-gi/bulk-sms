import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/screens/import_wizard_controller.dart';
import 'package:bulk_sms/features/contacts/screens/import_wizard_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StubContactFilePicker implements ContactFilePicker {
  _StubContactFilePicker(this.file);

  final PickedImportFile? file;

  @override
  Future<PickedImportFile?> pickContactFile() async => file;
}

Future<void> _pumpPastIsolateLoading(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 100; i++) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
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

  testWidgets(
    'wizard validates mapping and displays summary with invalid rows',
    (WidgetTester tester) async {
      final csvBytes = Uint8List.fromList(
        utf8.encode(
          'Phone,Name,Tag\n'
          '0911223344,Abebe,VIP\n'
          '999,InvalidShort,VIP\n',
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(appDb),
            contactFilePickerProvider.overrideWithValue(
              _StubContactFilePicker(
                PickedImportFile(
                  name: 'sample.csv',
                  bytes: csvBytes,
                  fileType: ImportFileType.csv,
                ),
              ),
            ),
          ],
          child: const MaterialApp(home: ImportWizardScreen()),
        ),
      );

      // Step 1: Pick file
      expect(find.text('Choose CSV or Excel File'), findsOneWidget);
      await tester.tap(find.text('Choose CSV or Excel File'));
      await _pumpPastIsolateLoading(tester);

      // Step 2: Preview & mapping validation
      expect(find.text('sample.csv'), findsOneWidget);
      expect(find.byType(DataTable), findsOneWidget);
      expect(
        find.text('Please select the Phone Number column.'),
        findsOneWidget,
      );

      final importButton = find.widgetWithText(FilledButton, 'Import Contacts');
      await tester.ensureVisible(importButton);
      await tester.tap(importButton);
      await tester.pumpAndSettle();
      // Still on mapping step because phone column is not selected.
      expect(find.text('Please select the Phone Number column.'), findsWidgets);

      // Select Phone column (1: Phone).
      await tester.ensureVisible(find.text('Select phone column'));
      await tester.tap(find.text('Select phone column'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1: Phone').last);
      await tester.pumpAndSettle();

      // Start import.
      await tester.ensureVisible(importButton);
      await tester.tap(importButton);
      await _pumpPastIsolateLoading(tester);

      // Step 3: Summary & expandable invalid rows
      expect(find.text('Import Complete'), findsOneWidget);
      expect(find.text('Total Rows'), findsOneWidget);
      expect(find.text('Imported'), findsOneWidget);
      expect(find.text('View Invalid Rows (1)'), findsOneWidget);

      await tester.tap(find.text('View Invalid Rows (1)'));
      await tester.pumpAndSettle();

      expect(find.text('Row 3: 999'), findsOneWidget);
    },
  );
}
