import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump();
    if (finder.evaluate().isNotEmpty) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
  }
}

Future<void> _pumpUntilGone(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump();
    if (finder.evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase appDb;
  late ContactRepository contactRepo;
  late ImportBatchRepository batchRepo;

  setUp(() async {
    appDb = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await appDb.database;
    contactRepo = ContactRepository(appDb);
    batchRepo = ImportBatchRepository(appDb);
  });

  tearDown(() async {
    await appDb.close();
  });

  testWidgets(
    'displays selection action bar, navigates to Compose placeholder, and handles archive confirmation',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final batch = await batchRepo.insert(
          const ImportBatch(
            fileName: 'march.csv',
            fileType: ImportFileType.csv,
            importedCount: 2,
            createdAt: 100,
          ),
        );
        await contactRepo.insertBatch([
          Contact(
            importBatchId: batch.id,
            name: 'Abebe',
            phoneNumber: '+251911223344',
            groupTag: 'VIP',
            createdAt: 100,
          ),
          Contact(
            importBatchId: batch.id,
            name: 'Hana',
            phoneNumber: '+251922334455',
            groupTag: 'Staff',
            createdAt: 101,
          ),
        ]);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(appDb)],
          child: const MaterialApp(home: ContactsScreen()),
        ),
      );
      await _pumpUntilFound(tester, find.text('Abebe'));

      expect(find.text('Abebe'), findsOneWidget);
      expect(find.text('Hana'), findsOneWidget);
      expect(find.text('Compose'), findsNothing);

      // Select first contact -> bottom action bar appears.
      await tester.tap(find.text('Abebe'));
      await tester.pumpAndSettle();

      expect(find.text('1 Selected'), findsOneWidget);
      expect(find.text('Compose'), findsOneWidget);

      // Filter by VIP chip -> Hana hidden, selection count stays 1.
      await tester.tap(find.widgetWithText(FilterChip, 'VIP'));
      await _pumpUntilGone(tester, find.text('Hana'));
      expect(find.text('Hana'), findsNothing);
      expect(find.text('1 Selected'), findsOneWidget);

      // Tap Compose -> opens Compose placeholder route.
      await tester.tap(find.text('Compose'));
      await tester.pumpAndSettle();
      expect(find.text('Compose Campaign'), findsOneWidget);
      expect(find.text('1 Contacts Selected'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      // Filter by batch chip -> Delete entire batch with confirmation.
      await tester.ensureVisible(find.widgetWithText(FilterChip, 'march.csv'));
      await tester.tap(find.widgetWithText(FilterChip, 'march.csv'));
      await _pumpUntilFound(tester, find.text('Delete entire batch'));
      expect(find.text('Delete entire batch'), findsOneWidget);

      await tester.tap(find.text('Delete entire batch'));
      await tester.pumpAndSettle();
      expect(find.text('Delete entire batch?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Delete Batch'));
      await _pumpUntilFound(tester, find.text('No contacts yet'));

      expect(find.text('No contacts yet'), findsOneWidget);
      expect(find.text('Compose'), findsNothing);
    },
    timeout: const Timeout(Duration(seconds: 15)),
  );

  testWidgets(
    'add contact dialog validates phone numbers using PhoneNormalizer',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(appDb)],
          child: const MaterialApp(home: ContactsScreen()),
        ),
      );
      await _pumpUntilFound(tester, find.text('No contacts yet'));

      await tester.tap(find.byTooltip('Add contact'));
      await tester.pumpAndSettle();
      expect(find.text('Add Contact'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone Number *'),
        '+14155552671',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();

      expect(
        find.text('Only Ethiopian (+251) numbers are supported.'),
        findsOneWidget,
      );

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone Number *'),
        '0911223344',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Name (Optional)'),
        'Dawit',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await _pumpUntilFound(tester, find.text('+251911223344'));

      expect(find.text('Dawit'), findsOneWidget);
      expect(find.text('+251911223344'), findsOneWidget);
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  testWidgets(
    'displays per-contact and per-import-batch delivery stats including archived batch history',
    (WidgetTester tester) async {
      await tester.runAsync(() async {
        final activeBatch = await batchRepo.insert(
          const ImportBatch(
            fileName: 'active.csv',
            fileType: ImportFileType.csv,
            importedCount: 1,
            createdAt: 100,
          ),
        );
        final archivedBatch = await batchRepo.insert(
          const ImportBatch(
            fileName: 'old_archived.csv',
            fileType: ImportFileType.csv,
            importedCount: 1,
            createdAt: 200,
          ),
        );
        final c1 = await contactRepo.insert(
          Contact(
            importBatchId: activeBatch.id,
            name: 'Abebe',
            phoneNumber: '+251911000001',
            createdAt: 10,
          ),
        );
        final c2 = await contactRepo.insert(
          Contact(
            importBatchId: archivedBatch.id,
            name: 'Archived Contact',
            phoneNumber: '+251911000002',
            createdAt: 11,
          ),
        );

        final camp = await CampaignRepository(appDb).createWithMessages(
          const Campaign(
            title: 'Stats',
            simMode: SimMode.single,
            simSubscriptionId: 1,
            createdAt: 50,
          ),
          const [CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hi')],
        );
        final msgId = camp.messages.first.id!;
        await SendLogRepository(appDb).insertAll([
          SendLog(
            campaignId: camp.campaign.id!,
            contactId: c1.id!,
            messageId: msgId,
            phoneSnapshot: c1.phoneNumber,
            status: SendLogStatus.sent,
          ),
          SendLog(
            campaignId: camp.campaign.id!,
            contactId: c1.id!,
            messageId: msgId,
            phoneSnapshot: c1.phoneNumber,
            status: SendLogStatus.failed,
            errorCode: SmsErrorCode.noService,
          ),
          SendLog(
            campaignId: camp.campaign.id!,
            contactId: c2.id!,
            messageId: msgId,
            phoneSnapshot: c2.phoneNumber,
            status: SendLogStatus.delivered,
          ),
        ]);
        await contactRepo.archive(c2.id!, deletedAtMs: 500);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(appDb)],
          child: const MaterialApp(home: ContactsScreen()),
        ),
      );
      await _pumpUntilFound(tester, find.text('Abebe'));

      expect(find.textContaining('Sent: 2 • Successful: 1'), findsOneWidget);

      await tester.tap(find.byTooltip('Import batch statistics'));
      await tester.pumpAndSettle();

      expect(find.text('Import Batch Statistics'), findsOneWidget);
      expect(find.text('active.csv'), findsWidgets);
      expect(find.text('old_archived.csv'), findsOneWidget);
      expect(
        find.text('Imported: 1 (All archived) • Sent: 1 • Successful: 1'),
        findsOneWidget,
      );
      expect(
        find.text('Imported: 1 (1 active) • Sent: 2 • Successful: 1'),
        findsOneWidget,
      );
    },
  );
}
