import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:csv/csv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeSaveGateway implements CsvSaveGateway {
  String? dialogTitle;
  String? fileName;
  Uint8List? bytes;
  String? pathToReturn = '/storage/emulated/0/Download/report.csv';

  @override
  Future<String?> saveCsv({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  }) async {
    this.dialogTitle = dialogTitle;
    this.fileName = fileName;
    this.bytes = bytes;
    return pathToReturn;
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late ContactRepository contactRepo;
  late CampaignRepository campaignRepo;
  late SendLogRepository sendLogRepo;
  late _FakeSaveGateway saveGateway;
  late CampaignCsvExporter exporter;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    contactRepo = ContactRepository(db);
    campaignRepo = CampaignRepository(db);
    sendLogRepo = SendLogRepository(db);
    saveGateway = _FakeSaveGateway();
    exporter = CampaignCsvExporter(
      campaignRepository: campaignRepo,
      sendLogRepository: sendLogRepo,
      saveGateway: saveGateway,
    );
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'sanitizeCell neutralizes = + - @ formula prefixes while keeping valid Ethiopian phones intact',
    () {
      expect(
        CampaignCsvExporter.sanitizeCell('+251911223344'),
        '+251911223344',
      );
      expect(
        CampaignCsvExporter.sanitizeCell('+251711223344'),
        '+251711223344',
      );
      expect(CampaignCsvExporter.sanitizeCell('=SUM(A1:A2)'), "'=SUM(A1:A2)");
      expect(CampaignCsvExporter.sanitizeCell('+1+1'), "'+1+1");
      expect(CampaignCsvExporter.sanitizeCell('-cmd'), "'-cmd");
      expect(CampaignCsvExporter.sanitizeCell('@IMPORT()'), "'@IMPORT()");
      expect(CampaignCsvExporter.sanitizeCell('  =1+1'), "'  =1+1");
      expect(CampaignCsvExporter.sanitizeCell('ሰላም'), 'ሰላም');
    },
  );

  test(
    'exports Full and Unsuccessful UTF-8 BOM CSV with Amharic text and includes archived contact history',
    () async {
      final c1 = await contactRepo.insert(
        const Contact(
          name: '=Abebe',
          phoneNumber: '+251911223344',
          createdAt: 10,
        ),
      );
      final c2 = await contactRepo.insert(
        const Contact(
          name: 'ሰላም ታደሰ',
          phoneNumber: '+251711223344',
          createdAt: 11,
        ),
      );

      final created = await campaignRepo.createCampaignWithQueue(
        title: 'የሰላምታ ዘመቻ Greeting',
        contacts: [c1, c2],
        messageBodies: const ['ሰላም {name}፣ እንኳን ደህና መጡ'],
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
        createdAt: 500,
      );
      final campaignId = created.campaign.id!;
      final logs = await sendLogRepo.findByCampaign(campaignId);

      await sendLogRepo.updateStatus(
        logs[0].id!,
        status: SendLogStatus.sent,
        sentAt: 1000,
      );
      await sendLogRepo.updateStatus(
        logs[1].id!,
        status: SendLogStatus.failed,
        errorCode: SmsErrorCode.noService,
        sentAt: 1100,
      );
      await campaignRepo.updateStatus(campaignId, CampaignStatus.completed);

      // Archive c2 after sending; history and export must still retain c2's log.
      await contactRepo.archive(c2.id!, deletedAtMs: 2000);

      final history = await campaignRepo.getHistorySummaries();
      expect(history, hasLength(1));
      expect(history.single.totalCount, 2);
      expect(history.single.successfulCount, 1);
      expect(history.single.unsuccessfulCount, 1);

      // Full export.
      final fullOutcome = await exporter.exportCampaign(
        campaignId: campaignId,
        scope: CampaignCsvExportScope.full,
      );
      expect(
        fullOutcome,
        isA<CsvExportSaved>().having((e) => e.rowCount, 'rowCount', 2),
      );
      final fullBytes = saveGateway.bytes!;
      expect(fullBytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      final fullText = utf8.decode(fullBytes.sublist(3));
      final fullRows = const CsvToListConverter(
        shouldParseNumbers: false,
      ).convert(fullText);
      expect(fullRows, hasLength(3)); // Header + 2 rows.
      expect(fullRows[1][3], "'=Abebe");
      expect(fullRows[1][4], '+251911223344');
      expect(fullRows[2][2], 'ሰላም {name}፣ እንኳን ደህና መጡ');
      expect(fullRows[2][3], 'ሰላም ታደሰ');
      expect(fullRows[2][4], '+251711223344');
      expect(fullRows[2][7], 'NO_SERVICE');

      // Unsuccessful-only export.
      final failedOutcome = await exporter.exportCampaign(
        campaignId: campaignId,
        scope: CampaignCsvExportScope.unsuccessful,
      );
      expect(
        failedOutcome,
        isA<CsvExportSaved>().having((e) => e.rowCount, 'rowCount', 1),
      );
      final failedText = utf8.decode(saveGateway.bytes!.sublist(3));
      final failedRows = const CsvToListConverter(
        shouldParseNumbers: false,
      ).convert(failedText);
      expect(failedRows, hasLength(2)); // Header + 1 failed row.
      expect(failedRows[1][3], 'ሰላም ታደሰ');

      // Cancelled dialog returns CsvExportCancelled cleanly.
      saveGateway.pathToReturn = null;
      final cancelledOutcome = await exporter.exportCampaign(
        campaignId: campaignId,
        scope: CampaignCsvExportScope.full,
      );
      expect(cancelledOutcome, isA<CsvExportCancelled>());
    },
  );
}
