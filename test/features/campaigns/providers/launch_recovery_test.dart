import 'dart:async';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPermissionGateway implements SmsPermissionGateway {
  @override
  Future<SmsPermissionStatus> checkStatus() async => const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    notificationGranted: true,
    permanentlyDenied: false,
  );

  @override
  Future<bool> openAppSettings() async => true;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<SmsPermissionStatus> requestPermissions() => checkStatus();
}

class _TestSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> _events =
      StreamController<SmsDispatchEvent>.broadcast();
  final List<int> dispatchedLogIds = [];

  @override
  Stream<SmsDispatchEvent> get events => _events.stream;

  @override
  Future<List<SimInfo>> getAvailableSims() async => const [
    SimInfo(
      subscriptionId: 1,
      slotIndex: 0,
      carrierName: 'Ethio',
      displayName: 'SIM 1',
    ),
  ];

  @override
  Future<void> sendSms({
    required int logId,
    required int attemptId,
    required String phoneNumber,
    required String message,
    required int subscriptionId,
  }) async {
    dispatchedLogIds.add(logId);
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

class _InstantClock implements QueueClock {
  @override
  DateTime now() => DateTime(2026, 6, 1, 12, 0);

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

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late _TestSmsBridge bridge;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    bridge = _TestSmsBridge();
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
  });

  Future<int> seedRunningCampaign({required String title}) async {
    final contactRepo = ContactRepository(db);
    final campaignRepo = CampaignRepository(db);
    final sendLogRepo = SendLogRepository(db);

    final c1 = await contactRepo.insert(
      const Contact(name: 'One', phoneNumber: '+251911000001', createdAt: 100),
    );
    final c2 = await contactRepo.insert(
      const Contact(name: 'Two', phoneNumber: '+251911000002', createdAt: 101),
    );
    final created = await campaignRepo.createCampaignWithQueue(
      title: title,
      contacts: [c1, c2],
      messageBodies: const ['Msg'],
      simMode: SimMode.single,
      sims: const [
        SimInfo(
          subscriptionId: 1,
          slotIndex: 0,
          carrierName: 'Ethio',
          displayName: 'SIM 1',
        ),
      ],
      delayMs: 0,
      createdAt: 200,
    );
    final logs = await sendLogRepo.findByCampaign(created.campaign.id!);
    await sendLogRepo.claimPendingForSending(
      logs[0].id!,
      simSubscriptionId: 1,
      simSlotIndex: 0,
      dispatchedAt: 210,
    );
    await campaignRepo.updateStatus(
      created.campaign.id!,
      CampaignStatus.running,
    );
    return created.campaign.id!;
  }

  testWidgets(
    'AppShell prompts Resume/Cancel on launch when an interrupted running campaign is recovered',
    (tester) async {
      late int campaignId;
      await tester.runAsync(() async {
        campaignId = await seedRunningCampaign(title: 'Morning Promo');
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            smsBridgeProvider.overrideWithValue(bridge),
            smsPermissionServiceProvider.overrideWithValue(
              SmsPermissionService(_TestPermissionGateway()),
            ),
            queueClockProvider.overrideWithValue(_InstantClock()),
          ],
          child: const BulkSmsApp(),
        ),
      );

      for (var i = 0; i < 60; i++) {
        if (find.text('Interrupted Campaign Found').evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('Interrupted Campaign Found'), findsOneWidget);
      expect(find.textContaining('Morning Promo'), findsOneWidget);
      expect(find.text('Cancel Campaign'), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);

      await tester.tap(find.text('Cancel Campaign'));
      for (var i = 0; i < 40; i++) {
        final c = await tester.runAsync(
          () => CampaignRepository(db).findById(campaignId),
        );
        if (c?.status == CampaignStatus.cancelled) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      final savedCampaign = await tester.runAsync(
        () => CampaignRepository(db).findById(campaignId),
      );
      final savedLogs = await tester.runAsync(
        () => SendLogRepository(db).findByCampaign(campaignId),
      );

      expect(savedCampaign?.status, CampaignStatus.cancelled);
      expect(savedLogs![0].status, SendLogStatus.failed);
      expect(savedLogs[0].errorCode, SmsErrorCode.interrupted);
      expect(savedLogs[1].status, SendLogStatus.cancelled);
      expect(bridge.dispatchedLogIds, isEmpty);
    },
  );

  testWidgets(
    'AppShell Resume button resumes only remaining pending logs after recovery',
    (tester) async {
      late int campaignId;
      await tester.runAsync(() async {
        campaignId = await seedRunningCampaign(title: 'Resume Promo');
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            smsBridgeProvider.overrideWithValue(bridge),
            smsPermissionServiceProvider.overrideWithValue(
              SmsPermissionService(_TestPermissionGateway()),
            ),
            queueClockProvider.overrideWithValue(_InstantClock()),
          ],
          child: const BulkSmsApp(),
        ),
      );

      for (var i = 0; i < 60; i++) {
        if (find.text('Interrupted Campaign Found').evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      await tester.tap(find.text('Resume'));
      for (var i = 0; i < 60; i++) {
        final c = await tester.runAsync(
          () => CampaignRepository(db).findById(campaignId),
        );
        if (c?.status == CampaignStatus.completed) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      final savedCampaign = await tester.runAsync(
        () => CampaignRepository(db).findById(campaignId),
      );
      final savedLogs = await tester.runAsync(
        () => SendLogRepository(db).findByCampaign(campaignId),
      );

      expect(savedCampaign?.status, CampaignStatus.completed);
      expect(savedLogs![0].status, SendLogStatus.failed);
      expect(savedLogs[0].errorCode, SmsErrorCode.interrupted);
      expect(savedLogs[1].status, SendLogStatus.sent);
      expect(bridge.dispatchedLogIds, [savedLogs[1].id]);
    },
  );
}
