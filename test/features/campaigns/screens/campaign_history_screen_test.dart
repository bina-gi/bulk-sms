import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_history_screen.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_screen.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestCsvSaveGateway implements CsvSaveGateway {
  String? lastFileName;
  Uint8List? lastBytes;

  @override
  Future<String?> saveCsv({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  }) async {
    lastFileName = fileName;
    lastBytes = bytes;
    return '/downloads/$fileName';
  }
}

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump();
    if (finder.evaluate().isNotEmpty &&
        find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late _TestCsvSaveGateway saveGateway;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    saveGateway = _TestCsvSaveGateway();
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets(
    'displays query-computed history counts, opens report, and exports CSV',
    (tester) async {
      await tester.runAsync(() async {
        final contactRepo = ContactRepository(db);
        final c1 = await contactRepo.insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911000001',
            createdAt: 10,
          ),
        );
        final c2 = await contactRepo.insert(
          const Contact(
            name: 'Hana',
            phoneNumber: '+251911000002',
            createdAt: 11,
          ),
        );
        final created = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Eid Greeting',
          contacts: [c1, c2],
          messageBodies: const ['Baga geessan {name}'],
          simMode: SimMode.single,
          sims: const [
            SimInfo(
              subscriptionId: 1,
              slotIndex: 0,
              carrierName: 'Ethio',
              displayName: 'Ethio',
            ),
          ],
          delayMs: 3000,
          createdAt: DateTime(2026, 8, 10, 9, 15).millisecondsSinceEpoch,
        );
        final logRepo = SendLogRepository(db);
        final logs = await logRepo.findByCampaign(created.campaign.id!);
        await logRepo.updateStatus(
          logs[0].id!,
          status: SendLogStatus.delivered,
          sentAt: 1000,
        );
        await logRepo.updateStatus(
          logs[1].id!,
          status: SendLogStatus.failed,
          errorCode: SmsErrorCode.radioOff,
          sentAt: 1100,
        );
        await CampaignRepository(
          db,
        ).updateStatus(created.campaign.id!, CampaignStatus.completed);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            csvSaveGatewayProvider.overrideWithValue(saveGateway),
          ],
          child: const MaterialApp(home: CampaignHistoryScreen()),
        ),
      );
      await _pumpUntilFound(tester, find.text('Eid Greeting'));

      expect(find.text('Eid Greeting'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.text('Tot 2 · OK 1 · Fail 1'), findsOneWidget);
      expect(find.textContaining('SIM 1 (Ethio)'), findsOneWidget);

      // Export Unsuccessful CSV from menu.
      await tester.tap(find.byTooltip('Export CSV'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Export Unsuccessful CSV'));
      for (var i = 0; i < 40; i++) {
        if (saveGateway.lastFileName != null) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(saveGateway.lastFileName, 'eid_greeting_unsuccessful.csv');
      expect(saveGateway.lastBytes!.sublist(0, 3), [0xEF, 0xBB, 0xBF]);

      // Completed campaign must not show Cancel button on card.
      expect(find.widgetWithText(TextButton, 'Cancel'), findsNothing);

      // Tap card to open CampaignReportScreen.
      await tester.tap(find.text('Eid Greeting'));
      await _pumpUntilFound(tester, find.byType(CampaignReportScreen));
      expect(find.byType(CampaignReportScreen), findsOneWidget);
      expect(find.text('Successful (1)'), findsOneWidget);
      expect(find.text('Unsuccessful (1)'), findsOneWidget);
    },
  );

  testWidgets(
    'cancels paused campaign from card after confirmation showing pending count',
    (tester) async {
      late int campaignId;
      await tester.runAsync(() async {
        final contactRepo = ContactRepository(db);
        final c1 = await contactRepo.insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911000011',
            createdAt: 10,
          ),
        );
        final c2 = await contactRepo.insert(
          const Contact(
            name: 'Hana',
            phoneNumber: '+251911000012',
            createdAt: 11,
          ),
        );
        final c3 = await contactRepo.insert(
          const Contact(
            name: 'Dawit',
            phoneNumber: '+251911000013',
            createdAt: 12,
          ),
        );
        final created = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Paused Card Campaign',
          contacts: [c1, c2, c3],
          messageBodies: const ['Hello'],
          simMode: SimMode.single,
          sims: const [
            SimInfo(
              subscriptionId: 1,
              slotIndex: 0,
              carrierName: 'Ethio',
              displayName: 'Ethio',
            ),
          ],
          delayMs: 3000,
          createdAt: DateTime(2026, 8, 10, 9, 15).millisecondsSinceEpoch,
        );
        campaignId = created.campaign.id!;
        final logRepo = SendLogRepository(db);
        final logs = await logRepo.findByCampaign(campaignId);
        await logRepo.updateStatus(
          logs[0].id!,
          status: SendLogStatus.sent,
          sentAt: 1000,
        );
        await CampaignRepository(
          db,
        ).updateStatus(campaignId, CampaignStatus.paused);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            csvSaveGatewayProvider.overrideWithValue(saveGateway),
          ],
          child: const MaterialApp(home: CampaignHistoryScreen()),
        ),
      );
      await _pumpUntilFound(tester, find.text('Paused Card Campaign'));

      final cancelButton = find.widgetWithText(TextButton, 'Cancel');
      expect(cancelButton, findsOneWidget);

      await tester.tap(cancelButton);
      await tester.pumpAndSettle();

      expect(find.text('Cancel campaign?'), findsOneWidget);
      expect(find.textContaining('2 pending message(s)'), findsOneWidget);

      await tester.tap(find.text('Cancel Campaign'));
      await _pumpUntilFound(tester, find.text('Cancelled'));

      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text('Tot 3 · OK 1 · Fail 0'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsNothing);
    },
  );
}
