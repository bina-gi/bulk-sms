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
import 'package:bulk_sms/features/campaigns/screens/campaign_report_screen.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _WidgetClock implements QueueClock {
  @override
  DateTime now() => DateTime(2026, 8, 1, 14, 0);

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

class _WidgetPermGateway implements SmsPermissionGateway {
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

class _WidgetBridge extends SmsBridge {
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

  final List<({int logId, int subscriptionId})> dispatched = [];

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
    dispatched.add((logId: logId, subscriptionId: subscriptionId));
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

Future<void> _pumpUntilLoaded(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump();
    if (finder.evaluate().isNotEmpty &&
        find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late _WidgetBridge bridge;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    bridge = _WidgetBridge();
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
  });

  testWidgets(
    'displays counts, SIM badge, tabs, duplicate warning for INTERRUPTED/TIMEOUT, SIM switch retry, and reopen consistency',
    (tester) async {
      late int campaignId;
      late List<SendLog> seededLogs;
      await tester.runAsync(() async {
        final cRepo = ContactRepository(db);
        final c1 = await cRepo.insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911000001',
            createdAt: 1,
          ),
        );
        final c2 = await cRepo.insert(
          const Contact(
            name: 'Hana',
            phoneNumber: '+251911000002',
            createdAt: 2,
          ),
        );
        final c3 = await cRepo.insert(
          const Contact(
            name: 'Dawit',
            phoneNumber: '+251911000003',
            createdAt: 3,
          ),
        );
        final created = await CampaignRepository(db).createCampaignWithQueue(
          title: 'July Promo',
          contacts: [c1, c2, c3],
          messageBodies: const ['Hi {name}'],
          simMode: SimMode.single,
          sims: [bridge.sims.first],
          delayMs: 0,
          createdAt: 100,
        );
        campaignId = created.campaign.id!;
        final logRepo = SendLogRepository(db);
        seededLogs = await logRepo.findByCampaign(campaignId);
        await logRepo.updateStatus(
          seededLogs[0].id!,
          status: SendLogStatus.sent,
          sentAt: 500,
        );
        await logRepo.updateStatus(
          seededLogs[1].id!,
          status: SendLogStatus.failed,
          errorCode: SmsErrorCode.interrupted,
          sentAt: 600,
        );
        await CampaignRepository(
          db,
        ).updateStatus(campaignId, CampaignStatus.paused);
      });

      Widget buildApp() => ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          smsBridgeProvider.overrideWithValue(bridge),
          smsPermissionServiceProvider.overrideWithValue(
            SmsPermissionService(_WidgetPermGateway()),
          ),
          queueClockProvider.overrideWithValue(_WidgetClock()),
        ],
        child: MaterialApp(home: CampaignReportScreen(campaignId: campaignId)),
      );

      await tester.pumpWidget(buildApp());
      await _pumpUntilLoaded(tester, find.text('July Promo'));

      expect(find.text('July Promo'), findsOneWidget);
      expect(find.text('SIM 1 (Ethio)'), findsOneWidget);
      expect(find.text('PAUSED'), findsOneWidget);
      expect(
        find.text('Sent: 1 • Failed: 1 • Pending: 1 (3 total)'),
        findsOneWidget,
      );
      expect(find.text('Successful (1)'), findsOneWidget);
      expect(find.text('Unsuccessful (1)'), findsOneWidget);
      expect(find.text('Pending (1)'), findsOneWidget);

      // Switch to Unsuccessful tab and inspect readable error text + duplicate confirmation gate.
      await tester.tap(find.text('Unsuccessful (1)'));
      await tester.pumpAndSettle();

      expect(find.text('Hana (+251911000002)'), findsOneWidget);
      expect(
        find.text(
          'Interrupted before carrier confirmation completed (INTERRUPTED).',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Retry All Failed (1)'));
      await tester.pumpAndSettle();

      // Warning box shown; Retry Now disabled until checkbox checked.
      expect(find.textContaining('TIMEOUT or INTERRUPTED'), findsOneWidget);
      var retryNowBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Retry Now'),
      );
      expect(retryNowBtn.onPressed, isNull);

      // Switch SIM to SIM 2 and check confirmation checkbox.
      await tester.tap(find.text('Keep original SIM'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SIM 2 (Safaricom)').last);
      await tester.pumpAndSettle();

      await tester.tap(
        find.text('I confirm the recipient may receive this message twice'),
      );
      await tester.pumpAndSettle();

      retryNowBtn = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Retry Now'),
      );
      expect(retryNowBtn.onPressed, isNotNull);

      await tester.tap(find.text('Retry Now'));
      for (var i = 0; i < 60; i++) {
        if (find.text('COMPLETED').evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('COMPLETED'), findsOneWidget);
      expect(find.text('Successful (3)'), findsOneWidget);
      expect(find.text('Unsuccessful (0)'), findsOneWidget);
      expect(find.text('Pending (0)'), findsOneWidget);

      // Retried row (seededLogs[1]) must have used SIM 2 (subscriptionId: 2).
      expect(
        bridge.dispatched.any(
          (call) => call.logId == seededLogs[1].id && call.subscriptionId == 2,
        ),
        isTrue,
      );

      // Unmount and reopen CampaignReportScreen cleanly from persisted SQLite truth.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(buildApp());
      await _pumpUntilLoaded(tester, find.text('COMPLETED'));

      expect(find.text('COMPLETED'), findsOneWidget);
      expect(find.text('Successful (3)'), findsOneWidget);
      expect(find.text('Unsuccessful (0)'), findsOneWidget);
      expect(find.text('Pending (0)'), findsOneWidget);
      // Completed campaign must not show Cancel button.
      expect(find.widgetWithText(TextButton, 'Cancel'), findsNothing);
    },
  );

  testWidgets(
    'cancels paused campaign from report screen after confirmation showing pending count',
    (tester) async {
      late int campaignId;
      await tester.runAsync(() async {
        final cRepo = ContactRepository(db);
        final c1 = await cRepo.insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911000021',
            createdAt: 1,
          ),
        );
        final c2 = await cRepo.insert(
          const Contact(
            name: 'Hana',
            phoneNumber: '+251911000022',
            createdAt: 2,
          ),
        );
        final c3 = await cRepo.insert(
          const Contact(
            name: 'Dawit',
            phoneNumber: '+251911000023',
            createdAt: 3,
          ),
        );
        final created = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Report Cancel Test',
          contacts: [c1, c2, c3],
          messageBodies: const ['Hi {name}'],
          simMode: SimMode.single,
          sims: [bridge.sims.first],
          delayMs: 0,
          createdAt: 100,
        );
        campaignId = created.campaign.id!;
        final logRepo = SendLogRepository(db);
        final logs = await logRepo.findByCampaign(campaignId);
        await logRepo.updateStatus(
          logs[0].id!,
          status: SendLogStatus.sent,
          sentAt: 500,
        );
        await CampaignRepository(
          db,
        ).updateStatus(campaignId, CampaignStatus.paused);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            smsBridgeProvider.overrideWithValue(bridge),
            smsPermissionServiceProvider.overrideWithValue(
              SmsPermissionService(_WidgetPermGateway()),
            ),
            queueClockProvider.overrideWithValue(_WidgetClock()),
          ],
          child: MaterialApp(
            home: CampaignReportScreen(campaignId: campaignId),
          ),
        ),
      );
      await _pumpUntilLoaded(tester, find.text('Report Cancel Test'));

      expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Cancel campaign?'), findsOneWidget);
      expect(find.textContaining('2 pending message(s)'), findsOneWidget);

      await tester.tap(find.text('Cancel Campaign'));
      await _pumpUntilLoaded(tester, find.text('CANCELLED'));

      expect(find.text('CANCELLED'), findsOneWidget);
      expect(find.text('Successful (1)'), findsOneWidget);
      expect(find.text('Pending (0)'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsNothing);
      expect(bridge.dispatched, isEmpty);
    },
  );
}
