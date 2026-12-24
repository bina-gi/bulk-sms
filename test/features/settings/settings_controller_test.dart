import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/database/migrations.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_attempt_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_attempt.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/composer/controllers/compose_campaign_controller.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/settings/data/settings_repository.dart';
import 'package:bulk_sms/features/settings/screens/settings_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeClock implements QueueClock {
  @override
  DateTime now() => DateTime(2026, 9, 1, 10, 0);

  @override
  Future<void> delay(Duration duration) async {}

  @override
  QueueTimer startTimer(Duration duration, void Function() onFire) =>
      _NoOpTimer();
}

class _NoOpTimer implements QueueTimer {
  @override
  bool get isActive => false;

  @override
  void cancel() {}
}

class _FakePermissionGateway implements SmsPermissionGateway {
  @override
  Future<SmsPermissionStatus> checkStatus() async => const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    notificationGranted: true,
    permanentlyDenied: false,
  );

  @override
  Future<SmsPermissionStatus> requestPermissions() => checkStatus();

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> _events =
      StreamController<SmsDispatchEvent>.broadcast();

  @override
  Stream<SmsDispatchEvent> get events => _events.stream;

  @override
  Future<List<SimInfo>> getAvailableSims() async => const [
    SimInfo(
      subscriptionId: 1,
      slotIndex: 0,
      carrierName: 'Ethio',
      displayName: 'Ethio',
    ),
  ];

  Completer<void>? onSendEntered;
  ({int logId, int attemptId})? lastCall;

  @override
  Future<void> sendSms({
    required int logId,
    required int attemptId,
    required String phoneNumber,
    required String message,
    required int subscriptionId,
  }) async {
    lastCall = (logId: logId, attemptId: attemptId);
    if (onSendEntered != null && !onSendEntered!.isCompleted) {
      onSendEntered!.complete();
    }
    // Keep sending in-flight for busy-guard test until completed explicitly.
  }

  void completeLastCall() {
    final call = lastCall;
    if (call != null) {
      _events.add(
        SmsDispatchEvent(
          logId: call.logId,
          attemptId: call.attemptId,
          status: SmsEventStatus.sent,
        ),
      );
    }
  }

  @override
  Future<void> startForegroundService({
    String title = 'Bulk SMS',
    String text = 'Sending SMS...',
    int? progress,
    int? max,
  }) async {}

  @override
  Future<void> updateNotification({
    String title = 'Bulk SMS',
    required String text,
    int? progress,
    int? max,
  }) async {}

  @override
  Future<void> stopForegroundService() async {}

  Future<void> dispose() => _events.close();
}

class _FakeBackupSaveGateway implements BackupSaveGateway {
  String? savedFileName;
  Uint8List? savedBytes;
  String? pathToReturn = '/downloads/backup.db';

  @override
  Future<String?> saveBackup({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  }) async {
    savedFileName = fileName;
    savedBytes = bytes;
    return pathToReturn;
  }
}

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late AppDatabase db;
  late _FakeSmsBridge bridge;
  late _FakeBackupSaveGateway backupGateway;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bulk_sms_settings_test_');
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: p.join(tempDir.path, 'app.db'),
    );
    await db.database;
    bridge = _FakeSmsBridge();
    backupGateway = _FakeBackupSaveGateway();
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        smsBridgeProvider.overrideWithValue(bridge),
        smsPermissionServiceProvider.overrideWithValue(
          SmsPermissionService(_FakePermissionGateway()),
        ),
        queueClockProvider.overrideWithValue(_FakeClock()),
        backupSaveGatewayProvider.overrideWithValue(backupGateway),
      ],
    );
    final sub = container.listen(
      settingsControllerProvider,
      (_, __) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return container;
  }

  test(
    'persists default delay for composer, exports valid SQLite backup, and wipes all tables cleanly',
    () async {
      final batch = await ImportBatchRepository(db).insert(
        const ImportBatch(
          fileName: 'team.csv',
          fileType: ImportFileType.csv,
          importedCount: 1,
          createdAt: 100,
        ),
      );
      final contact = await ContactRepository(db).insert(
        Contact(
          importBatchId: batch.id,
          name: 'Abebe',
          phoneNumber: '+251911223344',
          createdAt: 101,
        ),
      );
      final created = await CampaignRepository(db).createCampaignWithQueue(
        title: 'Promo',
        contacts: [contact],
        messageBodies: const ['Hi {name}'],
        simMode: SimMode.single,
        sims: [
          const SimInfo(
            subscriptionId: 1,
            slotIndex: 0,
            carrierName: 'Ethio',
            displayName: 'Ethio',
          ),
        ],
        delayMs: 3000,
        createdAt: 102,
      );
      final log = (await SendLogRepository(
        db,
      ).findByCampaign(created.campaign.id!)).first;
      await SendAttemptRepository(db).insert(
        SendAttempt(
          logId: log.id!,
          dispatchedAt: DateTime(2026, 9, 1, 9, 0).millisecondsSinceEpoch,
          subscriptionId: 1,
          finishedAt: DateTime(2026, 9, 1, 9, 1).millisecondsSinceEpoch,
          result: SendAttemptResult.sent,
        ),
      );

      final container = createContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(settingsControllerProvider.notifier);
      await ctrl.refresh();

      var state = container.read(settingsControllerProvider);
      expect(state.defaultDelaySeconds, 3);
      expect(state.usedToday, 1);
      expect(state.dailyLimit, 500);

      // Persist custom delay -> Composer picks it up.
      await ctrl.updateDefaultDelay(12);
      expect(
        container.read(settingsControllerProvider).defaultDelaySeconds,
        12,
      );

      final composeSub = container.listen(
        composeCampaignControllerProvider,
        (_, __) {},
        fireImmediately: true,
      );
      addTearDown(composeSub.close);
      await container
          .read(composeCampaignControllerProvider.notifier)
          .initialize({contact.id!});
      expect(
        container.read(composeCampaignControllerProvider).delaySeconds,
        12,
      );

      // Export backup and verify it opens cleanly as a valid SQLite database.
      final backupOutcome = await ctrl.exportDatabaseBackup();
      expect(backupOutcome, isA<DatabaseBackupSaved>());
      expect(backupGateway.savedFileName, 'bulk_sms_backup_20260901_1000.db');

      final backupFile = File(p.join(tempDir.path, 'restored_check.db'));
      await backupFile.writeAsBytes(backupGateway.savedBytes!, flush: true);

      final reopenedBackup = AppDatabase(
        databaseFactory: databaseFactoryFfi,
        dbPath: backupFile.path,
      );
      final backupDb = await reopenedBackup.database;
      final integrity = await backupDb.rawQuery('PRAGMA integrity_check');
      expect(integrity.first.values.first, 'ok');
      expect(await backupDb.getVersion(), currentDbVersion);
      expect(await ContactRepository(reopenedBackup).getAll(), hasLength(1));
      expect(
        await SettingsRepository(reopenedBackup).getDefaultDelaySeconds(),
        12,
      );
      await reopenedBackup.close();

      // Clear Data removes every row safely despite ON DELETE RESTRICT.
      await ctrl.clearAllData();
      state = container.read(settingsControllerProvider);
      expect(state.defaultDelaySeconds, 3);
      expect(state.usedToday, 0);
      expect(await ContactRepository(db).getAll(includeDeleted: true), isEmpty);
      expect(await CampaignRepository(db).getAll(), isEmpty);
      expect(await ImportBatchRepository(db).getAll(), isEmpty);
      expect(await SettingsRepository(db).getDefaultDelaySeconds(), isNull);
    },
  );

  test(
    'blocks Clear Data and Backup while a campaign is actively sending',
    () async {
      final contact = await ContactRepository(db).insert(
        const Contact(
          name: 'Hana',
          phoneNumber: '+251922334455',
          createdAt: 100,
        ),
      );
      final created = await CampaignRepository(db).createCampaignWithQueue(
        title: 'Live',
        contacts: [contact],
        messageBodies: const ['Wait'],
        simMode: SimMode.single,
        sims: [
          const SimInfo(
            subscriptionId: 1,
            slotIndex: 0,
            carrierName: 'Ethio',
            displayName: 'Ethio',
          ),
        ],
        delayMs: 3000,
        createdAt: 100,
      );

      final container = createContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(settingsControllerProvider.notifier);
      await ctrl.refresh();

      final engine = container.read(queueEngineProvider);
      final enteredSend = Completer<void>();
      bridge.onSendEntered = enteredSend;
      await engine.startCampaign(created.campaign.id!);
      await enteredSend.future;
      for (var i = 0; i < 200; i++) {
        if (container.read(settingsControllerProvider).isSending) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(container.read(settingsControllerProvider).isSending, isTrue);

      await expectLater(
        () => ctrl.clearAllData(),
        throwsA(isA<AppValidationException>()),
      );
      await expectLater(
        () => ctrl.exportDatabaseBackup(),
        throwsA(isA<AppValidationException>()),
      );

      bridge.completeLastCall();
      await engine.pause();
      await engine.dispose();
    },
  );
}
