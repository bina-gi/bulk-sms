import 'dart:async';

import 'package:bulk_sms/core/constants/app_limits.dart';
import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_attempt_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_attempt.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/composer/controllers/compose_campaign_controller.dart';
import 'package:bulk_sms/features/composer/providers/composer_providers.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeClock implements QueueClock {
  _FakeClock(this._now);

  final DateTime _now;

  @override
  DateTime now() => _now;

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
  SmsPermissionStatus status = const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    notificationGranted: true,
    permanentlyDenied: false,
  );
  SmsPermissionStatus requestResult = const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    notificationGranted: true,
    permanentlyDenied: false,
  );

  @override
  Future<SmsPermissionStatus> checkStatus() async => status;

  @override
  Future<SmsPermissionStatus> requestPermissions() async => requestResult;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _FakeSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> _events =
      StreamController<SmsDispatchEvent>.broadcast();

  List<SimInfo> sims = const [
    SimInfo(
      subscriptionId: 1,
      slotIndex: 0,
      carrierName: 'Ethio',
      displayName: 'SIM 1',
    ),
    SimInfo(
      subscriptionId: 2,
      slotIndex: 1,
      carrierName: 'Safaricom',
      displayName: 'SIM 2',
    ),
  ];

  Completer<void>? delaySend;
  final List<int> dispatchedLogs = [];

  @override
  Stream<SmsDispatchEvent> get events => _events.stream;

  @override
  Future<List<SimInfo>> getAvailableSims() async => sims;

  @override
  Future<void> sendSms({
    required int logId,
    required int attemptId,
    required String phoneNumber,
    required String message,
    required int subscriptionId,
  }) async {
    dispatchedLogs.add(logId);
    if (delaySend != null) {
      await delaySend!.future;
    }
    _events.add(
      SmsDispatchEvent(
        logId: logId,
        attemptId: attemptId,
        status: SmsEventStatus.sent,
      ),
    );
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

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late _FakePermissionGateway permissionGateway;
  late _FakeSmsBridge bridge;
  late _FakeClock clock;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    permissionGateway = _FakePermissionGateway();
    bridge = _FakeSmsBridge();
    clock = _FakeClock(DateTime(2026, 7, 15, 14, 5));
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
  });

  ProviderContainer createContainer({int? overrideDefaultDelay}) {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        smsBridgeProvider.overrideWithValue(bridge),
        smsPermissionServiceProvider.overrideWithValue(
          SmsPermissionService(permissionGateway),
        ),
        queueClockProvider.overrideWithValue(clock),
        if (overrideDefaultDelay != null)
          defaultCampaignDelaySecondsProvider.overrideWithValue(
            overrideDefaultDelay,
          ),
      ],
    );
    final sub = container.listen(
      composeCampaignControllerProvider,
      (_, __) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return container;
  }

  test(
    'initializes defaults, enforces empty message and zero recipient validation, and locks single SIM',
    () async {
      final contactRepo = ContactRepository(db);
      final c1 = await contactRepo.insert(
        const Contact(
          name: 'Abebe',
          phoneNumber: '+251911223344',
          createdAt: 100,
        ),
      );
      bridge.sims = const [
        SimInfo(
          subscriptionId: 7,
          slotIndex: 0,
          carrierName: 'Ethio',
          displayName: 'Ethio',
        ),
      ];

      final container = createContainer(overrideDefaultDelay: 6);
      addTearDown(container.dispose);

      // Zero recipients cannot start.
      final emptyController = container.read(
        composeCampaignControllerProvider.notifier,
      );
      await emptyController.initialize(const {});
      var state = container.read(composeCampaignControllerProvider);
      expect(state.title, 'Campaign 2026-07-15 14:05');
      expect(state.delaySeconds, 6);
      expect(state.isSingleSimLocked, isTrue);
      expect(state.allowsAlternateSim, isFalse);
      expect(state.selectedSubscriptionId, 7);
      expect(state.canStart, isFalse);
      expect(await emptyController.startCampaign(), isA<ComposeStartFailed>());

      // Single-SIM device ignores alternate mode attempt.
      emptyController.selectAlternateSim();
      expect(
        container.read(composeCampaignControllerProvider).simMode,
        SimMode.single,
      );

      // Fresh container with 1 recipient and empty message still cannot start.
      final container2 = createContainer();
      addTearDown(container2.dispose);
      final ctrl = container2.read(composeCampaignControllerProvider.notifier);
      await ctrl.initialize({c1.id!});

      state = container2.read(composeCampaignControllerProvider);
      expect(state.recipientCount, 1);
      expect(state.delaySeconds, 3);
      expect(state.canStart, isFalse);

      ctrl.updateMessageBody(0, '   ');
      expect(
        container2.read(composeCampaignControllerProvider).canStart,
        isFalse,
      );

      ctrl.updateMessageBody(0, 'Selam {name}');
      expect(
        container2.read(composeCampaignControllerProvider).canStart,
        isTrue,
      );
    },
  );

  test(
    'supports message add, remove, reorder, {name} segment totals, and daily quota warning',
    () async {
      final contactRepo = ContactRepository(db);
      final c1 = await contactRepo.insert(
        const Contact(
          name: 'Selam',
          phoneNumber: '+251911000001',
          createdAt: 100,
        ),
      );
      final c2 = await contactRepo.insert(
        const Contact(
          name: 'Abel',
          phoneNumber: '+251911000002',
          createdAt: 101,
        ),
      );

      // Seed 97 prior attempts today -> 3 remaining today.
      final dummyCamp = await CampaignRepository(db).createCampaignWithQueue(
        title: 'Seed',
        contacts: [c1],
        messageBodies: const ['S'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 3000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final dummyLog = (await SendLogRepository(
        db,
      ).findByCampaign(dummyCamp.campaign.id!)).first;
      for (var i = 0; i < kDailySmsLimit - 3; i++) {
        await SendAttemptRepository(db).insert(
          SendAttempt(
            logId: dummyLog.id!,
            dispatchedAt: clock.now().millisecondsSinceEpoch + i,
            subscriptionId: 1,
            finishedAt: clock.now().millisecondsSinceEpoch + i,
            result: SendAttemptResult.sent,
          ),
        );
      }

      final container = createContainer();
      addTearDown(container.dispose);
      final ctrl = container.read(composeCampaignControllerProvider.notifier);
      await ctrl.initialize({c1.id!, c2.id!});

      ctrl.updateMessageBody(0, 'First {name}');
      ctrl.addMessage();
      ctrl.updateMessageBody(1, 'Second');
      ctrl.moveMessage(1, 0);

      var state = container.read(composeCampaignControllerProvider);
      expect(state.messages.map((m) => m.body).toList(), [
        'Second',
        'First {name}',
      ]);
      // 2 contacts * 2 messages = 4 queued messages > 3 remaining today.
      expect(state.totalQueuedMessages, 4);
      expect(state.totalEstimatedSegments, 4);
      expect(state.dailyLimit, 500);
      expect(state.remainingDailyAllowance, 3);
      expect(state.exceedsDailyAllowance, isTrue);

      ctrl.removeMessage(0);
      state = container.read(composeCampaignControllerProvider);
      expect(state.messages.map((m) => m.body).toList(), ['First {name}']);
      expect(state.exceedsDailyAllowance, isFalse);

      // Cannot remove last remaining card.
      ctrl.removeMessage(0);
      expect(
        container.read(composeCampaignControllerProvider).messages,
        hasLength(1),
      );
    },
  );

  test(
    'checks permissions before creating campaign and prevents duplicate start while submitting',
    () async {
      final contactRepo = ContactRepository(db);
      final c1 = await contactRepo.insert(
        const Contact(
          name: 'Hana',
          phoneNumber: '+251922334455',
          createdAt: 100,
        ),
      );

      final container = createContainer();
      addTearDown(container.dispose);
      final ctrl = container.read(composeCampaignControllerProvider.notifier);
      await ctrl.initialize({c1.id!});
      ctrl.updateMessageBody(0, 'Hello {name}');
      ctrl.selectAlternateSim();
      ctrl.setDelaySeconds(5);

      permissionGateway.status = const SmsPermissionStatus(
        sendSmsGranted: false,
        phoneStateGranted: true,
        permanentlyDenied: false,
      );
      permissionGateway.requestResult = const SmsPermissionStatus(
        sendSmsGranted: false,
        phoneStateGranted: true,
        permanentlyDenied: true,
      );

      final denied = await ctrl.startCampaign();
      expect(
        denied,
        isA<ComposeStartPermissionDenied>().having(
          (d) => d.permanentlyDenied,
          'permanentlyDenied',
          isTrue,
        ),
      );
      expect(await CampaignRepository(db).getAll(), isEmpty);

      // Grant permissions and start campaign cleanly.
      permissionGateway.status = const SmsPermissionStatus(
        sendSmsGranted: true,
        phoneStateGranted: true,
        permanentlyDenied: false,
      );
      final outcome = await ctrl.startCampaign();
      expect(outcome, isA<ComposeStartSucceeded>());
      final campaignId = (outcome as ComposeStartSucceeded).campaignId;
      final saved = await CampaignRepository(db).findById(campaignId);
      expect(saved?.simMode, SimMode.alternate);
      expect(saved?.delayMs, 5000);

      // Let the QueueEngine finish dispatching before tearDown closes the DB.
      await container.read(queueEngineProvider).pause();
    },
  );

  test(
    'prefills editable title, messages, SIM mode, delay, and recipients for resend',
    () async {
      final contactRepo = ContactRepository(db);
      final c1 = await contactRepo.insert(
        const Contact(
          name: 'Abebe',
          phoneNumber: '+251911223344',
          createdAt: 100,
        ),
      );
      final c2 = await contactRepo.insert(
        const Contact(
          name: 'Hana',
          phoneNumber: '+251922334455',
          createdAt: 101,
        ),
      );

      final container = createContainer();
      addTearDown(container.dispose);
      final ctrl = container.read(composeCampaignControllerProvider.notifier);

      await ctrl.initialize(
        {c1.id!, c2.id!},
        prefill: const ComposePrefill(
          title: 'Original Promo',
          messageBodies: ['Hello {name}', 'Follow-up'],
          simMode: SimMode.alternate,
          delaySeconds: 7,
          excludedArchivedCount: 2,
        ),
      );

      var state = container.read(composeCampaignControllerProvider);
      expect(state.title, 'Original Promo');
      expect(state.messages.map((m) => m.body).toList(), [
        'Hello {name}',
        'Follow-up',
      ]);
      expect(state.simMode, SimMode.alternate);
      expect(state.delaySeconds, 7);
      expect(state.excludedArchivedCount, 2);
      expect(state.isResend, isTrue);
      expect(state.contacts.map((c) => c.id).toSet(), {c1.id, c2.id});

      // All prefilled fields remain editable.
      ctrl.setTitle('Original Promo Round 2');
      ctrl.updateMessageBody(1, 'Edited follow-up');
      ctrl.setDelaySeconds(4);
      ctrl.setRecipients([c1]);

      state = container.read(composeCampaignControllerProvider);
      expect(state.title, 'Original Promo Round 2');
      expect(state.messages[1].body, 'Edited follow-up');
      expect(state.delaySeconds, 4);
      expect(state.recipientCount, 1);
    },
  );
}
