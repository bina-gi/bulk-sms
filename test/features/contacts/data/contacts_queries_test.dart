import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late AppDatabase appDb;
  late ContactRepository contactRepo;
  late ImportBatchRepository batchRepo;
  late CampaignRepository campaignRepo;
  late SendLogRepository logRepo;

  setUp(() async {
    appDb = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await appDb.database;
    contactRepo = ContactRepository(appDb);
    batchRepo = ImportBatchRepository(appDb);
    campaignRepo = CampaignRepository(appDb);
    logRepo = SendLogRepository(appDb);
  });

  tearDown(() async {
    await appDb.close();
  });

  test(
    'queries distinct tags, active batches, search, and delivery counts',
    () async {
      final batch1 = await batchRepo.insert(
        const ImportBatch(
          fileName: 'vip.csv',
          fileType: ImportFileType.csv,
          importedCount: 2,
          createdAt: 100,
        ),
      );
      final batch2 = await batchRepo.insert(
        const ImportBatch(
          fileName: 'empty_after_archive.csv',
          fileType: ImportFileType.csv,
          importedCount: 1,
          createdAt: 200,
        ),
      );

      final c1 = await contactRepo.insert(
        Contact(
          importBatchId: batch1.id,
          name: 'Abebe',
          phoneNumber: '+251911111111',
          groupTag: 'VIP',
          createdAt: 100,
        ),
      );
      await contactRepo.insert(
        Contact(
          importBatchId: batch1.id,
          name: 'Sara',
          phoneNumber: '+251722222222',
          groupTag: 'Staff',
          createdAt: 101,
        ),
      );
      final c3 = await contactRepo.insert(
        Contact(
          importBatchId: batch2.id,
          name: 'Archived Only',
          phoneNumber: '+251933333333',
          groupTag: 'Old',
          createdAt: 102,
        ),
      );
      await contactRepo.archive(c3.id!, deletedAtMs: 500);

      expect(await contactRepo.getDistinctGroupTags(), ['Staff', 'VIP']);
      final activeBatches = await batchRepo.getActiveBatches();
      expect(activeBatches.map((b) => b.id), [batch1.id]);

      expect(
        (await contactRepo.getAll(searchQuery: '7222')).map((c) => c.name),
        ['Sara'],
      );
      expect((await contactRepo.getAll(groupTag: 'VIP')).map((c) => c.name), [
        'Abebe',
      ]);

      final created = await campaignRepo.createWithMessages(
        const Campaign(
          title: 'Counts',
          simMode: SimMode.single,
          createdAt: 300,
        ),
        const [CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hi')],
      );
      await logRepo.insertAll([
        SendLog(
          campaignId: created.campaign.id!,
          contactId: c1.id!,
          messageId: created.messages.first.id!,
          phoneSnapshot: c1.phoneNumber,
          status: SendLogStatus.sent,
        ),
        SendLog(
          campaignId: created.campaign.id!,
          contactId: c1.id!,
          messageId: created.messages.first.id!,
          phoneSnapshot: c1.phoneNumber,
          status: SendLogStatus.failed,
          errorCode: SmsErrorCode.noService,
        ),
        SendLog(
          campaignId: created.campaign.id!,
          contactId: c3.id!,
          messageId: created.messages.first.id!,
          phoneSnapshot: c3.phoneNumber,
          status: SendLogStatus.delivered,
        ),
      ]);

      final contactCounts = await contactRepo.getDeliveryCountsByContact();
      expect(
        contactCounts[c1.id],
        const DeliveryCounts(sentCount: 2, successfulCount: 1),
      );

      final batchCounts = await batchRepo.getDeliveryCountsByBatch();
      expect(
        batchCounts[batch1.id],
        const DeliveryCounts(sentCount: 2, successfulCount: 1),
      );
      expect(
        batchCounts[batch2.id],
        const DeliveryCounts(sentCount: 1, successfulCount: 1),
      );
    },
  );

  test(
    'addOrRestore validates numbers and restores archived matches',
    () async {
      await expectLater(
        contactRepo.addOrRestore(rawPhone: '+14155552671', name: 'Bad'),
        throwsA(isA<AppValidationException>()),
      );

      final created = await contactRepo.addOrRestore(
        rawPhone: '0911223344',
        name: 'Hana',
        groupTag: 'VIP',
        nowMs: 1000,
      );
      expect(created.phoneNumber, '+251911223344');

      await expectLater(
        contactRepo.addOrRestore(rawPhone: '911223344', name: 'Dup'),
        throwsA(isA<AppValidationException>()),
      );

      await contactRepo.archive(created.id!, deletedAtMs: 2000);
      expect(await contactRepo.findById(created.id!), isNull);

      final restored = await contactRepo.addOrRestore(
        rawPhone: '+251911223344',
        name: 'Hana Restored',
        groupTag: 'Updated',
        nowMs: 3000,
      );
      expect(restored.id, created.id);
      expect(restored.isArchived, isFalse);
      expect(restored.name, 'Hana Restored');
      expect(restored.groupTag, 'Updated');
    },
  );

  test('updateValidated enforces phone normalization and uniqueness', () async {
    final c1 = await contactRepo.addOrRestore(
      rawPhone: '0911000001',
      name: 'One',
      nowMs: 1000,
    );
    await contactRepo.addOrRestore(
      rawPhone: '0911000002',
      name: 'Two',
      nowMs: 1000,
    );

    await expectLater(
      contactRepo.updateValidated(
        existing: c1,
        rawPhone: '0911000002',
        name: 'Conflict',
        groupTag: '',
      ),
      throwsA(isA<AppValidationException>()),
    );

    final updated = await contactRepo.updateValidated(
      existing: c1,
      rawPhone: '0711000001',
      name: 'One Updated',
      groupTag: 'Team',
    );
    expect(updated.phoneNumber, '+251711000001');
    expect(updated.name, 'One Updated');
    expect(updated.groupTag, 'Team');
  });

  test(
    'getAllBatchStatistics queries sent and successful counts including fully archived batches',
    () async {
      final batch = await batchRepo.insert(
        const ImportBatch(
          fileName: 'archived_promo.csv',
          fileType: ImportFileType.csv,
          importedCount: 2,
          createdAt: 100,
        ),
      );
      final c1 = await contactRepo.insert(
        Contact(
          importBatchId: batch.id,
          name: 'A',
          phoneNumber: '+251911000010',
          createdAt: 10,
        ),
      );
      final c2 = await contactRepo.insert(
        Contact(
          importBatchId: batch.id,
          name: 'B',
          phoneNumber: '+251911000011',
          createdAt: 11,
        ),
      );

      final camp = await campaignRepo.createWithMessages(
        const Campaign(
          title: 'Batch Check',
          simMode: SimMode.single,
          simSubscriptionId: 1,
          createdAt: 200,
        ),
        const [CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hi')],
      );
      final msgId = camp.messages.first.id!;
      await logRepo.insertAll([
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
        SendLog(
          campaignId: camp.campaign.id!,
          contactId: c2.id!,
          messageId: msgId,
          phoneSnapshot: c2.phoneNumber,
          status: SendLogStatus.cancelled,
        ),
      ]);

      // Archive BOTH contacts in the batch.
      await contactRepo.archive(c1.id!, deletedAtMs: 500);
      await contactRepo.archive(c2.id!, deletedAtMs: 501);

      final summaries = await batchRepo.getAllBatchStatistics();
      expect(summaries, hasLength(1));
      expect(summaries.single.batch.fileName, 'archived_promo.csv');
      expect(summaries.single.activeContactCount, 0);
      // 3 attempted (sent + failed + delivered), cancelled excluded; 2 successful (sent + delivered).
      expect(summaries.single.sentCount, 3);
      expect(summaries.single.successfulCount, 2);

      // Per-contact queries still reflect archived contact's logs too.
      final c1Counts = await contactRepo.getDeliveryCounts(c1.id!);
      expect(c1Counts.sentCount, 2);
      expect(c1Counts.successfulCount, 1);
    },
  );
}
