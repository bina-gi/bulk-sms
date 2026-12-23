import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/migrations.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_attempt_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_attempt.dart';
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
  late ImportBatchRepository batchRepo;
  late ContactRepository contactRepo;
  late CampaignRepository campaignRepo;
  late SendLogRepository logRepo;
  late SendAttemptRepository attemptRepo;

  setUp(() async {
    appDb = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await appDb.database;
    batchRepo = ImportBatchRepository(appDb);
    contactRepo = ContactRepository(appDb);
    campaignRepo = CampaignRepository(appDb);
    logRepo = SendLogRepository(appDb);
    attemptRepo = SendAttemptRepository(appDb);
  });

  tearDown(() async {
    await appDb.close();
  });

  group('Schema & Migrations', () {
    test('enables foreign keys and creates all tables and indexes', () async {
      final db = await appDb.database;

      final fkRows = await db.rawQuery('PRAGMA foreign_keys');
      expect(fkRows.first.values.first, 1);

      final tableRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
      );
      final tables = tableRows.map((row) => row['name']! as String).toSet();
      expect(
        tables,
        containsAll([
          'import_batches',
          'contacts',
          'campaigns',
          'campaign_messages',
          'send_logs',
          'send_attempts',
          'settings',
        ]),
      );

      final contactCols = await db.rawQuery('PRAGMA table_info(contacts)');
      expect(
        contactCols.map((col) => col['name'] as String),
        contains('deleted_at'),
      );

      final attemptCols = await db.rawQuery('PRAGMA table_info(send_attempts)');
      expect(
        attemptCols.map((col) => col['name'] as String),
        containsAll([
          'id',
          'log_id',
          'dispatched_at',
          'subscription_id',
          'finished_at',
          'result',
          'error_code',
        ]),
      );

      final indexRows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name NOT LIKE 'sqlite_%'",
      );
      final indexes = indexRows.map((row) => row['name']! as String).toSet();
      expect(
        indexes,
        containsAll([
          'idx_contacts_group',
          'idx_contacts_batch',
          'idx_contacts_deleted_at',
          'idx_logs_campaign_status',
          'idx_logs_contact_id',
          'idx_attempts_dispatched_at',
          'idx_attempts_log_id',
        ]),
      );
    });

    test('runs versioned onUpgrade migrations sequentially', () async {
      final dbPath =
          '${inMemoryDatabasePath}_upgrade_${DateTime.now().microsecondsSinceEpoch}';
      final v1Db = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: dbPath,
        version: 1,
      );
      final openedV1 = await v1Db.database;
      expect(await openedV1.getVersion(), 1);
      await v1Db.close();

      var ranV2 = false;
      final v2Db = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: dbPath,
        version: 2,
        migrations: {
          ...defaultDbMigrations,
          2: (db) async {
            ranV2 = true;
            await db.execute(
              'CREATE TABLE migration_marker (id INTEGER PRIMARY KEY)',
            );
          },
        },
      );
      final openedV2 = await v2Db.database;
      expect(ranV2, isTrue);
      expect(await openedV2.getVersion(), 2);

      final marker = await openedV2.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'migration_marker'",
      );
      expect(marker, hasLength(1));
      await v2Db.close();
    });

    test(
      'upgrades v1 database to v2 adding settings table while keeping existing data',
      () async {
        final dbPath =
            '${inMemoryDatabasePath}_v1_to_v2_${DateTime.now().microsecondsSinceEpoch}';
        final v1Db = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          dbPath: dbPath,
          version: 1,
        );
        await ContactRepository(v1Db).insert(
          const Contact(
            name: 'Legacy Contact',
            phoneNumber: '+251911223344',
            createdAt: 100,
          ),
        );
        await v1Db.close();

        final upgradedDb = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          dbPath: dbPath,
        );
        final opened = await upgradedDb.database;
        expect(await opened.getVersion(), currentDbVersion);

        final contacts = await ContactRepository(upgradedDb).getAll();
        expect(contacts.map((c) => c.phoneNumber), ['+251911223344']);

        final settingsTable = await opened.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'settings'",
        );
        expect(settingsTable, hasLength(1));
        await upgradedDb.close();
      },
    );

    test(
      'upgrades v1 database to v2 adding settings table while keeping existing data',
      () async {
        final dbPath =
            '${inMemoryDatabasePath}_v1_to_v2_${DateTime.now().microsecondsSinceEpoch}';
        final v1Db = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          dbPath: dbPath,
          version: 1,
        );
        await ContactRepository(v1Db).insert(
          const Contact(
            name: 'Legacy Contact',
            phoneNumber: '+251911223344',
            createdAt: 100,
          ),
        );
        await v1Db.close();

        final upgradedDb = AppDatabase(
          databaseFactory: databaseFactoryFfi,
          dbPath: dbPath,
        );
        final opened = await upgradedDb.database;
        expect(await opened.getVersion(), currentDbVersion);

        final contacts = await ContactRepository(upgradedDb).getAll();
        expect(contacts.map((c) => c.phoneNumber), ['+251911223344']);

        final settingsTable = await opened.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'settings'",
        );
        expect(settingsTable, hasLength(1));
        await upgradedDb.close();
      },
    );
  });

  group('Constraints & Unique Phone', () {
    test('enforces unique phone_number across contacts', () async {
      await contactRepo.insert(
        const Contact(
          name: 'Abebe',
          phoneNumber: '+251911223344',
          createdAt: 1000,
        ),
      );

      await expectLater(
        contactRepo.insert(
          const Contact(
            name: 'Duplicate',
            phoneNumber: '+251911223344',
            createdAt: 2000,
          ),
        ),
        throwsA(isA<AppDatabaseException>()),
      );
    });

    test('enforces ON DELETE RESTRICT on send_logs.contact_id', () async {
      final contact = await contactRepo.insert(
        const Contact(
          name: 'Kebede',
          phoneNumber: '+251911000001',
          createdAt: 1000,
        ),
      );
      final created = await campaignRepo.createWithMessages(
        const Campaign(
          title: 'Test Campaign',
          simMode: SimMode.single,
          simSubscriptionId: 1,
          createdAt: 1000,
        ),
        const [CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hi')],
      );

      await logRepo.insert(
        SendLog(
          campaignId: created.campaign.id!,
          contactId: contact.id!,
          messageId: created.messages.first.id!,
          phoneSnapshot: contact.phoneNumber,
          nameSnapshot: contact.name,
        ),
      );

      final db = await appDb.database;
      await expectLater(
        guardDbCall(
          'attempt hard delete',
          () => db.delete('contacts', where: 'id = ?', whereArgs: [contact.id]),
        ),
        throwsA(isA<AppDatabaseException>()),
      );
    });

    test(
      'validates enum CHECK constraints including NULL_PDU and INTERRUPTED',
      () async {
        final db = await appDb.database;
        final contact = await contactRepo.insert(
          const Contact(
            name: 'Sara',
            phoneNumber: '+251711223344',
            createdAt: 1000,
          ),
        );
        final created = await campaignRepo.createWithMessages(
          const Campaign(
            title: 'Check Constraints',
            simMode: SimMode.alternate,
            createdAt: 1000,
          ),
          const [
            CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hello'),
          ],
        );

        final log1 = await logRepo.insert(
          SendLog(
            campaignId: created.campaign.id!,
            contactId: contact.id!,
            messageId: created.messages.first.id!,
            phoneSnapshot: contact.phoneNumber,
            status: SendLogStatus.failed,
            errorCode: SmsErrorCode.nullPdu,
          ),
        );
        final log2 = await logRepo.insert(
          SendLog(
            campaignId: created.campaign.id!,
            contactId: contact.id!,
            messageId: created.messages.first.id!,
            phoneSnapshot: contact.phoneNumber,
            status: SendLogStatus.failed,
            errorCode: SmsErrorCode.interrupted,
          ),
        );

        expect(
          (await logRepo.findById(log1.id!))?.errorCode,
          SmsErrorCode.nullPdu,
        );
        expect(
          (await logRepo.findById(log2.id!))?.errorCode,
          SmsErrorCode.interrupted,
        );

        await expectLater(
          db.insert('send_logs', {
            'campaign_id': created.campaign.id,
            'contact_id': contact.id,
            'message_id': created.messages.first.id,
            'phone_snapshot': contact.phoneNumber,
            'status': 'failed',
            'error_code': 'UNKNOWN_CODE',
          }),
          throwsA(isA<DatabaseException>()),
        );
      },
    );
  });

  group('Archive & Repository Round Trips', () {
    test(
      'archiving contacts hides them from active lists while keeping logs',
      () async {
        final batch = await batchRepo.insert(
          const ImportBatch(
            fileName: 'clients.csv',
            fileType: ImportFileType.csv,
            importedCount: 2,
            createdAt: 1000,
          ),
        );
        final c1 = await contactRepo.insert(
          Contact(
            importBatchId: batch.id,
            name: 'Hana',
            phoneNumber: '+251911111111',
            groupTag: 'vip',
            createdAt: 1001,
          ),
        );
        final c2 = await contactRepo.insert(
          Contact(
            importBatchId: batch.id,
            name: 'Dawit',
            phoneNumber: '+251911111112',
            groupTag: 'vip',
            createdAt: 1002,
          ),
        );

        final created = await campaignRepo.createWithMessages(
          const Campaign(
            title: 'Promo',
            simMode: SimMode.single,
            simSubscriptionId: 2,
            simLabel: 'SIM 1',
            createdAt: 2000,
          ),
          const [
            CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Sale!'),
          ],
        );

        await logRepo.insertAll([
          SendLog(
            campaignId: created.campaign.id!,
            contactId: c1.id!,
            messageId: created.messages.first.id!,
            phoneSnapshot: c1.phoneNumber,
            nameSnapshot: c1.name,
            status: SendLogStatus.sent,
            sentAt: 2100,
          ),
          SendLog(
            campaignId: created.campaign.id!,
            contactId: c1.id!,
            messageId: created.messages.first.id!,
            phoneSnapshot: c1.phoneNumber,
            nameSnapshot: c1.name,
            status: SendLogStatus.failed,
            errorCode: SmsErrorCode.noService,
            sentAt: 2200,
          ),
          SendLog(
            campaignId: created.campaign.id!,
            contactId: c2.id!,
            messageId: created.messages.first.id!,
            phoneSnapshot: c2.phoneNumber,
            nameSnapshot: c2.name,
            status: SendLogStatus.delivered,
            sentAt: 2300,
          ),
        ]);

        final archivedRows = await contactRepo.archive(
          c1.id!,
          deletedAtMs: 5000,
        );
        expect(archivedRows, 1);

        expect(await contactRepo.findById(c1.id!), isNull);
        final archivedC1 = await contactRepo.findById(
          c1.id!,
          includeDeleted: true,
        );
        expect(archivedC1?.deletedAt, 5000);
        expect(archivedC1?.isArchived, isTrue);

        final activeList = await contactRepo.getAll();
        expect(activeList.map((c) => c.id), [c2.id]);

        final allWithDeleted = await contactRepo.getAll(includeDeleted: true);
        expect(allWithDeleted.map((c) => c.id).toSet(), {c1.id, c2.id});

        final logsAfterArchive = await logRepo.findByCampaign(
          created.campaign.id!,
        );
        expect(logsAfterArchive, hasLength(3));

        final contactStats = await contactRepo.getDeliveryCounts(c1.id!);
        expect(
          contactStats,
          const DeliveryCounts(sentCount: 2, successfulCount: 1),
        );

        await contactRepo.archiveByBatch(batch.id!, deletedAtMs: 6000);
        expect(await contactRepo.getAll(), isEmpty);

        final batchStats = await batchRepo.getDeliveryCounts(batch.id!);
        expect(
          batchStats,
          const DeliveryCounts(sentCount: 3, successfulCount: 2),
        );

        await contactRepo.restore(c1.id!);
        expect((await contactRepo.findById(c1.id!))?.isArchived, isFalse);
      },
    );

    test('supports full round trips across all repositories', () async {
      final batch = await batchRepo.insert(
        const ImportBatch(
          fileName: 'march.xlsx',
          fileType: ImportFileType.xlsx,
          importedCount: 0,
          createdAt: 1000,
        ),
      );
      await batchRepo.updateImportedCount(batch.id!, 2);
      expect((await batchRepo.findById(batch.id!))?.importedCount, 2);
      expect(await batchRepo.getAll(), hasLength(1));

      await contactRepo.insertBatch([
        Contact(
          importBatchId: batch.id,
          name: 'Biniam',
          phoneNumber: '+251911223300',
          groupTag: 'staff',
          createdAt: 1010,
        ),
        Contact(
          importBatchId: batch.id,
          name: 'Mekdes',
          phoneNumber: '+251711223301',
          groupTag: 'clients',
          createdAt: 1020,
        ),
      ]);

      final staff = await contactRepo.getAll(groupTag: 'staff');
      expect(staff, hasLength(1));
      expect(staff.first.name, 'Biniam');

      final search = await contactRepo.getAll(searchQuery: '711223');
      expect(search, hasLength(1));
      expect(search.first.name, 'Mekdes');

      final byPhone = await contactRepo.findByPhoneNumber('+251911223300');
      expect(byPhone?.id, staff.first.id);
      await contactRepo.update(byPhone!.copyWith(name: 'Biniam G.'));
      expect((await contactRepo.findById(byPhone.id!))?.name, 'Biniam G.');

      final created = await campaignRepo.createWithMessages(
        const Campaign(
          title: 'Updates',
          simMode: SimMode.alternate,
          delayMs: 5000,
          status: CampaignStatus.running,
          createdAt: 2000,
        ),
        const [
          CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Msg 1'),
          CampaignMessage(campaignId: 0, sequenceOrder: 2, body: 'Msg 2'),
        ],
      );

      expect(
        await campaignRepo.findByStatus(CampaignStatus.running),
        hasLength(1),
      );
      expect(
        await campaignRepo.getMessages(created.campaign.id!),
        hasLength(2),
      );

      final logPending = await logRepo.insert(
        SendLog(
          campaignId: created.campaign.id!,
          contactId: byPhone.id!,
          messageId: created.messages.first.id!,
          phoneSnapshot: byPhone.phoneNumber,
          nameSnapshot: 'Biniam G.',
        ),
      );
      final logSending = await logRepo.insert(
        SendLog(
          campaignId: created.campaign.id!,
          contactId: search.first.id!,
          messageId: created.messages.last.id!,
          phoneSnapshot: search.first.phoneNumber,
          nameSnapshot: search.first.name,
          status: SendLogStatus.sending,
        ),
      );

      expect(
        (await logRepo.findNextPending(created.campaign.id!))?.id,
        logPending.id,
      );

      final attempt1 = await attemptRepo.insert(
        SendAttempt(
          logId: logPending.id!,
          dispatchedAt: 3000,
          subscriptionId: 1,
        ),
      );
      await attemptRepo.completeAttempt(
        attempt1.id!,
        finishedAt: 3500,
        result: SendAttemptResult.sent,
      );
      await attemptRepo.insert(
        SendAttempt(
          logId: logSending.id!,
          dispatchedAt: 4000,
          subscriptionId: 2,
          finishedAt: 4200,
          result: SendAttemptResult.failed,
          errorCode: SmsErrorCode.interrupted,
        ),
      );

      final attempts = await attemptRepo.findByLogId(logPending.id!);
      expect(attempts, hasLength(1));
      expect(attempts.first.result, SendAttemptResult.sent);
      expect(attempts.first.finishedAt, 3500);
      expect((await attemptRepo.findById(attempt1.id!))?.subscriptionId, 1);
      expect(await attemptRepo.countDispatchedBetween(3000, 4000), 1);
      expect(await attemptRepo.countDispatchedBetween(3000, 4001), 2);

      await logRepo.updateStatus(
        logPending.id!,
        status: SendLogStatus.delivered,
        sentAt: 3500,
        simSubscriptionId: 1,
        simSlotIndex: 0,
      );
      expect(await logRepo.markSendingAsInterrupted(created.campaign.id!), 1);

      final interrupted = await logRepo.findById(logSending.id!);
      expect(interrupted?.status, SendLogStatus.failed);
      expect(interrupted?.errorCode, SmsErrorCode.interrupted);

      final extraPending = await logRepo.insert(
        SendLog(
          campaignId: created.campaign.id!,
          contactId: byPhone.id!,
          messageId: created.messages.last.id!,
          phoneSnapshot: byPhone.phoneNumber,
        ),
      );
      expect(await logRepo.cancelRemainingPending(created.campaign.id!), 1);
      expect(
        (await logRepo.findById(extraPending.id!))?.status,
        SendLogStatus.cancelled,
      );

      await campaignRepo.updateStatus(
        created.campaign.id!,
        CampaignStatus.completed,
      );
      expect(
        (await campaignRepo.findById(created.campaign.id!))?.status,
        CampaignStatus.completed,
      );
      expect(
        await logRepo.getCampaignCounts(created.campaign.id!),
        const CampaignLogCounts(
          total: 3,
          pending: 0,
          sending: 0,
          successful: 1,
          failed: 1,
          cancelled: 1,
        ),
      );
    });
  });
}
