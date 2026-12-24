import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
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
    'getResendSummary computes recipient subsets, excludes archived contacts, and rejects ongoing campaigns',
    () async {
      final c1AllOk = await contactRepo.insert(
        const Contact(
          name: 'Ok Active',
          phoneNumber: '+251911000001',
          createdAt: 1,
        ),
      );
      final c2Mixed = await contactRepo.insert(
        const Contact(
          name: 'Failed Active',
          phoneNumber: '+251911000002',
          createdAt: 2,
        ),
      );
      final c3Cancelled = await contactRepo.insert(
        const Contact(
          name: 'Cancelled Active',
          phoneNumber: '+251911000003',
          createdAt: 3,
        ),
      );
      final c4ArchivedFailed = await contactRepo.insert(
        const Contact(
          name: 'Archived Fail',
          phoneNumber: '+251911000004',
          createdAt: 4,
        ),
      );

      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Multi Promo',
        contacts: [c1AllOk, c2Mixed, c3Cancelled, c4ArchivedFailed],
        messageBodies: const ['Msg 1', 'Msg 2'],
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
        delayMs: 5000,
        createdAt: 100,
      );
      final campaignId = created.campaign.id!;

      // Rejects non-finished campaigns.
      await expectLater(
        campaignRepo.getResendSummary(campaignId),
        throwsA(isA<AppValidationException>()),
      );

      // Archive c4 after queueing.
      await contactRepo.archive(c4ArchivedFailed.id!, deletedAtMs: 500);

      final logs = await sendLogRepo.findByCampaign(campaignId);
      // c1: both sent
      await sendLogRepo.updateStatus(logs[0].id!, status: SendLogStatus.sent);
      await sendLogRepo.updateStatus(
        logs[1].id!,
        status: SendLogStatus.delivered,
      );
      // c2: Msg1 sent, Msg2 failed
      await sendLogRepo.updateStatus(logs[2].id!, status: SendLogStatus.sent);
      await sendLogRepo.updateStatus(
        logs[3].id!,
        status: SendLogStatus.failed,
        errorCode: SmsErrorCode.noService,
      );
      // c3: Msg1 cancelled, Msg2 cancelled
      await sendLogRepo.updateStatus(
        logs[4].id!,
        status: SendLogStatus.cancelled,
      );
      await sendLogRepo.updateStatus(
        logs[5].id!,
        status: SendLogStatus.cancelled,
      );
      // c4 (archived): Msg1 failed, Msg2 cancelled
      await sendLogRepo.updateStatus(
        logs[6].id!,
        status: SendLogStatus.failed,
        errorCode: SmsErrorCode.radioOff,
      );
      await sendLogRepo.updateStatus(
        logs[7].id!,
        status: SendLogStatus.cancelled,
      );

      await campaignRepo.updateStatus(campaignId, CampaignStatus.cancelled);

      final summary = await campaignRepo.getResendSummary(campaignId);
      expect(summary.messageBodies, ['Msg 1', 'Msg 2']);
      expect(summary.allActiveContactIds, {
        c1AllOk.id,
        c2Mixed.id,
        c3Cancelled.id,
      });
      expect(summary.allExcludedArchivedCount, 1);

      expect(summary.unsuccessfulActiveContactIds, {
        c2Mixed.id,
        c3Cancelled.id,
      });
      expect(summary.unsuccessfulExcludedArchivedCount, 1);
    },
  );
}
