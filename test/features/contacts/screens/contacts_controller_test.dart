import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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

  ProviderContainer createContainer() {
    return ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(appDb)],
    );
  }

  test(
    'selection survives filtering and supports selectAllFiltered/deselectAll',
    () async {
      final c1 = await contactRepo.addOrRestore(
        rawPhone: '0911000001',
        name: 'Abebe',
        groupTag: 'VIP',
        nowMs: 100,
      );
      final c2 = await contactRepo.addOrRestore(
        rawPhone: '0911000002',
        name: 'Hana',
        groupTag: 'VIP',
        nowMs: 101,
      );
      final c3 = await contactRepo.addOrRestore(
        rawPhone: '0911000003',
        name: 'Dawit',
        groupTag: 'Staff',
        nowMs: 102,
      );

      final container = createContainer();
      addTearDown(container.dispose);

      final controller = container.read(contactsControllerProvider.notifier);
      await controller.refresh();

      controller.toggleSelection(c3.id!);
      expect(container.read(contactsControllerProvider).selectedIds, {c3.id});

      // Switch filter to VIP -> c3 is hidden from list, but remains selected.
      await controller.setFilter(const TagContactsFilter('VIP'));
      var state = container.read(contactsControllerProvider);
      expect(state.contacts.map((c) => c.id), [c1.id, c2.id]);
      expect(state.selectedIds, {c3.id});

      // Select all filtered (VIP) adds c1 and c2 while keeping c3.
      controller.selectAllFiltered();
      state = container.read(contactsControllerProvider);
      expect(state.selectedIds, {c1.id, c2.id, c3.id});
      expect(state.areAllFilteredSelected, isTrue);

      controller.deselectAll();
      expect(container.read(contactsControllerProvider).selectedIds, isEmpty);
    },
  );

  test(
    'addContact, editContact, and archive keep history and prune selection',
    () async {
      final batch = await batchRepo.insert(
        const ImportBatch(
          fileName: 'clients.csv',
          fileType: ImportFileType.csv,
          importedCount: 2,
          createdAt: 100,
        ),
      );
      final c1 = await contactRepo.insert(
        Contact(
          importBatchId: batch.id,
          name: 'One',
          phoneNumber: '+251911111111',
          groupTag: 'VIP',
          createdAt: 100,
        ),
      );
      final c2 = await contactRepo.insert(
        Contact(
          importBatchId: batch.id,
          name: 'Two',
          phoneNumber: '+251922222222',
          groupTag: 'VIP',
          createdAt: 101,
        ),
      );

      final created = await campaignRepo.createWithMessages(
        const Campaign(
          title: 'History',
          simMode: SimMode.single,
          createdAt: 200,
        ),
        const [CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hi')],
      );
      await logRepo.insert(
        SendLog(
          campaignId: created.campaign.id!,
          contactId: c1.id!,
          messageId: created.messages.first.id!,
          phoneSnapshot: c1.phoneNumber,
          status: SendLogStatus.sent,
        ),
      );

      final container = createContainer();
      addTearDown(container.dispose);

      final controller = container.read(contactsControllerProvider.notifier);
      await controller.refresh();

      // Invalid phone rejected.
      await expectLater(
        controller.addContact(rawPhone: '12345'),
        throwsA(isA<AppValidationException>()),
      );

      // Edit c2.
      await controller.editContact(
        existing: c2,
        rawPhone: '0722222222',
        name: 'Two Edited',
        groupTag: 'Staff',
      );
      expect(
        (await contactRepo.findById(c2.id!))?.phoneNumber,
        '+251722222222',
      );

      // Select both and archive c1 -> c1 hidden, unselected, and unselectable.
      controller.selectAllFiltered();
      expect(container.read(contactsControllerProvider).selectedCount, 2);

      await controller.archiveContact(c1.id!);
      var state = container.read(contactsControllerProvider);
      expect(state.selectedIds, {c2.id});
      expect(state.contacts.map((c) => c.id), [c2.id]);

      // Attempting to select archived c1 does nothing.
      controller.toggleSelection(c1.id!);
      expect(container.read(contactsControllerProvider).selectedIds, {c2.id});

      // Adding archived number restores c1.
      final restored = await controller.addContact(
        rawPhone: '0911111111',
        name: 'One Restored',
        groupTag: 'VIP',
      );
      expect(restored.id, c1.id);
      expect(restored.isArchived, isFalse);

      // Archive entire batch hides all batch contacts and clears selection.
      controller.selectAllFiltered();
      await controller.archiveBatch(batch.id!);
      state = container.read(contactsControllerProvider);
      expect(state.contacts, isEmpty);
      expect(state.selectedIds, isEmpty);

      // Send log history is still intact after archiving.
      final logs = await logRepo.findByCampaign(created.campaign.id!);
      expect(logs, hasLength(1));
    },
  );

  test('loads and searches 5,000 contacts efficiently', () async {
    final contacts = List<Contact>.generate(
      5000,
      (i) => Contact(
        name: 'User $i',
        phoneNumber: '+2519${i.toString().padLeft(8, '0')}',
        groupTag: i.isEven ? 'Even' : 'Odd',
        createdAt: 1000 + i,
      ),
      growable: false,
    );
    await contactRepo.insertBatch(contacts);

    final container = createContainer();
    addTearDown(container.dispose);

    final controller = container.read(contactsControllerProvider.notifier);
    await controller.refresh();

    expect(
      container.read(contactsControllerProvider).contacts,
      hasLength(5000),
    );

    await controller.setSearchQuery('004999');
    final filtered = container.read(contactsControllerProvider).contacts;
    expect(filtered, hasLength(1));
    expect(filtered.first.name, 'User 4999');
  });
}
