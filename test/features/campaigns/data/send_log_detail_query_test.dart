import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late ContactRepository contactRepo;
  late CampaignRepository campaignRepo;
  late SendLogRepository sendLogRepo;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    contactRepo = ContactRepository(db);
    campaignRepo = CampaignRepository(db);
    sendLogRepo = SendLogRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'queryCampaignDetailLogs filters all buckets, searches safely, preserves archived snapshots, and orders messages',
    () async {
      final c1 = await contactRepo.insert(
        const Contact(
          name: 'Abebe_One',
          phoneNumber: '+251911000001',
          createdAt: 1,
        ),
      );
      final c2 = await contactRepo.insert(
        const Contact(name: 'Hana', phoneNumber: '+251911000002', createdAt: 2),
      );

      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Filter Test',
        contacts: [c1, c2],
        messageBodies: const ['Msg One', 'Msg Two'],
        simMode: SimMode.alternate,
        sims: const [
          SimInfo(
            subscriptionId: 1,
            slotIndex: 0,
            carrierName: 'Ethio',
            displayName: 'Ethio',
          ),
          SimInfo(
            subscriptionId: 2,
            slotIndex: 1,
            carrierName: 'Safaricom',
            displayName: 'Safaricom',
          ),
        ],
        delayMs: 3000,
        createdAt: 100,
      );
      final campaignId = created.campaign.id!;

      // Archive c1; send_logs must still retain Abebe_One & +251911000001.
      await contactRepo.archive(c1.id!, deletedAtMs: 200);

      final logs = await sendLogRepo.findByCampaign(campaignId);
      // logs[0]: c1 Msg#1 -> sent; logs[1]: c1 Msg#2 -> failed;
      // logs[2]: c2 Msg#1 -> sending (Pending bucket); logs[3]: c2 Msg#2 -> cancelled.
      await sendLogRepo.updateStatus(
        logs[0].id!,
        status: SendLogStatus.delivered,
        sentAt: 1000,
      );
      await sendLogRepo.updateStatus(
        logs[1].id!,
        status: SendLogStatus.failed,
        errorCode: SmsErrorCode.radioOff,
        sentAt: 1100,
      );
      await sendLogRepo.updateStatus(
        logs[2].id!,
        status: SendLogStatus.sending,
      );
      await sendLogRepo.updateStatus(
        logs[3].id!,
        status: SendLogStatus.cancelled,
      );

      final all = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
      );
      expect(all, hasLength(4));
      expect(all.map((d) => d.messageOrder).toList(), [1, 2, 1, 2]);
      expect(all[0].log.phoneSnapshot, '+251911000001');

      final successful = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        filter: CampaignLogFilter.successful,
      );
      expect(successful.map((d) => d.log.id), [logs[0].id]);

      final unsuccessful = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        filter: CampaignLogFilter.unsuccessful,
      );
      expect(unsuccessful.map((d) => d.log.id), [logs[1].id]);

      final pending = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        filter: CampaignLogFilter.pending,
      );
      expect(pending.map((d) => d.log.id), [logs[2].id]);

      final cancelled = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        filter: CampaignLogFilter.cancelled,
      );
      expect(cancelled.map((d) => d.log.id), [logs[3].id]);

      // Search with SQL wildcard '_' treated literally and case-insensitively.
      final underscoreSearch = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        searchQuery: 'abebe_one',
      );
      expect(underscoreSearch, hasLength(2));
      expect(underscoreSearch.map((d) => d.messageOrder), [1, 2]);

      final percentSearch = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        searchQuery: '%',
      );
      expect(percentSearch, isEmpty);
    },
  );
}
