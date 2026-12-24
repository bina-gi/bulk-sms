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
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_controller.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ReportFakeClock implements QueueClock {
  _ReportFakeClock(this._now);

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

class _ReportFakePermissionGateway implements SmsPermissionGateway {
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

class _ReportFakeSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> _events =
      StreamController<SmsDispatchEvent>.broadcast();

  final List<SimInfo> sims = const [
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
  ];

  final List<({int logId, int subscriptionId})> sentCalls = [];
  bool autoComplete = true;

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
    sentCalls.add((logId: logId, subscriptionId: subscriptionId));
    if (autoComplete) {
      _events.add(
        SmsDispatchEvent(
          logId: logId,
          attemptId: attemptId,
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

Future<void> _waitUntil(Future<bool> Function() cond) async {
  for (var i = 0; i < 80; i++) {
    if (await cond()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late _ReportFakeSmsBridge bridge;
  late _ReportFakeClock clock;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    bridge = _ReportFakeSmsBridge();
    clock = _ReportFakeClock(DateTime(2026, 8, 1, 11, 0));
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
  });

  ProviderContainer createContainer() {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        smsBridgeProvider.overrideWithValue(bridge),
        smsPermissionServiceProvider.overrideWithValue(
          SmsPermissionService(_ReportFakePermissionGateway()),
        ),
        queueClockProvider.overrideWithValue(clock),
      ],
    );
    final sub = container.listen(
      campaignReportControllerProvider,
      (_, __) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return container;
  }

  test(
    'loads status tabs, requires duplicate confirmation for TIMEOUT/INTERRUPTED, switches SIM, and obeys daily limit',
    () async {
      final contactRepo = ContactRepository(db);
      final campaignRepo = CampaignRepository(db);
      final sendLogRepo = SendLogRepository(db);

      final c1 = await contactRepo.insert(
        const Contact(name: 'One', phoneNumber: '+251911000001', createdAt: 1),
      );
      final c2 = await contactRepo.insert(
        const Contact(name: 'Two', phoneNumber: '+251911000002', createdAt: 2),
      );
      final c3 = await contactRepo.insert(
        const Contact(
          name: 'Three',
          phoneNumber: '+251911000003',
          createdAt: 3,
        ),
      );

      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Retry Audit',
        contacts: [c1, c2, c3],
        messageBodies: const ['Hello {name}'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 0,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final campaignId = created.campaign.id!;
      final logs = await sendLogRepo.findByCampaign(campaignId);

      // c1 delivered, c2 failed RADIO_OFF, c3 failed TIMEOUT.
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
        status: SendLogStatus.failed,
        errorCode: SmsErrorCode.timeout,
        sentAt: 1200,
      );
      await campaignRepo.updateStatus(campaignId, CampaignStatus.completed);

      final container = createContainer();
      addTearDown(container.dispose);

      final ctrl = container.read(campaignReportControllerProvider.notifier);
      await ctrl.initialize(campaignId);

      var state = container.read(campaignReportControllerProvider);
      expect(state.successfulLogs.map((l) => l.id), [logs[0].id]);
      expect(state.failedLogs.map((l) => l.id), [logs[1].id, logs[2].id]);
      expect(state.pendingLogs, isEmpty);

      // Selecting TIMEOUT row requires duplicate-delivery confirmation.
      expect(state.requiresDuplicateConfirmation([logs[1].id!]), isFalse);
      expect(state.requiresDuplicateConfirmation([logs[2].id!]), isTrue);

      final rejected = await ctrl.retryLogs(
        logIds: [logs[2].id!],
        confirmedDuplicateRisk: false,
      );
      expect(rejected, isFalse);
      expect(
        container.read(campaignReportControllerProvider).errorMessage,
        contains('TIMEOUT or INTERRUPTED'),
      );
      expect(bridge.sentCalls, isEmpty);

      // Retry only c2 (RADIO_OFF) with SIM switch to SIM 2 -> no duplicate risk confirmation needed.
      final retriedOk = await ctrl.retryLogs(
        logIds: [logs[1].id!],
        switchToSim: bridge.sims[1],
      );
      expect(retriedOk, isTrue);

      await _waitUntil(
        () async =>
            (await campaignRepo.findById(campaignId))?.status ==
            CampaignStatus.completed,
      );
      expect(bridge.sentCalls, [(logId: logs[1].id!, subscriptionId: 2)]);

      // Seed attempts up to kDailySmsLimit (500) today -> retrying c3 (even confirmed) must pause at daily limit without sending.
      final attemptRepo = SendAttemptRepository(db);
      final currentToday = await container
          .read(queueEngineProvider)
          .getAttemptsTodayCount();
      for (var i = currentToday; i < kDailySmsLimit; i++) {
        await attemptRepo.insert(
          SendAttempt(
            logId: logs[0].id!,
            dispatchedAt: clock.now().millisecondsSinceEpoch + i + 10,
            subscriptionId: 1,
            finishedAt: clock.now().millisecondsSinceEpoch + i + 10,
            result: SendAttemptResult.sent,
          ),
        );
      }

      final blockedAtLimit = await ctrl.retryLogs(
        logIds: [logs[2].id!],
        confirmedDuplicateRisk: true,
      );
      expect(blockedAtLimit, isTrue);

      await _waitUntil(
        () async =>
            container.read(campaignReportControllerProvider).pauseReason ==
            QueuePauseReason.dailyLimitReached,
      );
      state = container.read(campaignReportControllerProvider);
      expect(state.campaign?.status, CampaignStatus.paused);
      expect(state.pauseReason, QueuePauseReason.dailyLimitReached);
      // Still only the 1 earlier retry sent; c3 did not send at daily cap 500.
      expect(bridge.sentCalls, hasLength(1));

      await container.read(queueEngineProvider).pause();
    },
  );
}
