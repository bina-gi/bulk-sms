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

      expect(find.text('July Promo'), findsWidgets);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('Resend'), findsNothing);
      expect(find.textContaining('Single SIM (SIM 1 (Ethio))'), findsOneWidget);
      expect(find.textContaining('0s delay'), findsOneWidget);
      expect(find.text('Hi {name}'), findsOneWidget);
      expect(find.text('Tot 3 · OK 1 · Fail 1'), findsOneWidget);
      expect(find.text('Pending: 1 · Cancelled: 0'), findsOneWidget);
      expect(find.text('All (3)'), findsOneWidget);
      expect(find.text('Successful (1)'), findsOneWidget);
      expect(find.text('Unsuccessful (1)'), findsOneWidget);
      expect(find.text('Pending (1)'), findsOneWidget);
      expect(find.text('Cancelled (0)'), findsOneWidget);

      // Filter to Unsuccessful chip and inspect readable error text + duplicate confirmation gate.
      await tester.tap(find.text('Unsuccessful (1)'));
      await _pumpUntilLoaded(tester, find.text('Hana (+251911000002)'));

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
        if (find.text('Completed').evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('Completed'), findsOneWidget);
      expect(find.text('Tot 3 · OK 3 · Fail 0'), findsOneWidget);
      expect(find.text('Pending: 0 · Cancelled: 0'), findsOneWidget);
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
      await _pumpUntilLoaded(tester, find.text('Completed'));

      expect(find.text('Completed'), findsOneWidget);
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
      await _pumpUntilLoaded(tester, find.text('Cancelled'));

      expect(find.text('Cancelled'), findsOneWidget);
      expect(find.text('Successful (1)'), findsOneWidget);
      expect(find.text('Pending (0)'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsNothing);
      expect(find.text('Resend'), findsOneWidget);
      expect(bridge.dispatched, isEmpty);
    },
  );

  testWidgets(
    'shows ordered messages, archived contacts, search, all status filters, and handles 1,000 rows lazily',
    (tester) async {
      late int multiMsgCampaignId;
      late int largeCampaignId;
      await tester.runAsync(() async {
        final cRepo = ContactRepository(db);
        final c1 = await cRepo.insert(
          const Contact(
            name: 'Selam',
            phoneNumber: '+251911000031',
            createdAt: 1,
          ),
        );
        final c2 = await cRepo.insert(
          const Contact(
            name: 'Biruk',
            phoneNumber: '+251911000032',
            createdAt: 2,
          ),
        );
        final created = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Multi Detail',
          contacts: [c1, c2],
          messageBodies: const ['First hello {name}', 'Second follow-up'],
          simMode: SimMode.alternate,
          sims: bridge.sims,
          delayMs: 5000,
          createdAt: DateTime(2026, 9, 1, 10, 30).millisecondsSinceEpoch,
        );
        multiMsgCampaignId = created.campaign.id!;

        // Archive c1 AFTER queuing -> detail view must still show c1's saved phone/name.
        await cRepo.archive(c1.id!, deletedAtMs: 50);

        final logRepo = SendLogRepository(db);
        final logs = await logRepo.findByCampaign(multiMsgCampaignId);
        await logRepo.updateStatus(
          logs[0].id!,
          status: SendLogStatus.sent,
          sentAt: DateTime(2026, 9, 1, 10, 31).millisecondsSinceEpoch,
        );
        await logRepo.updateStatus(
          logs[1].id!,
          status: SendLogStatus.failed,
          errorCode: SmsErrorCode.noService,
          sentAt: DateTime(2026, 9, 1, 10, 32).millisecondsSinceEpoch,
        );
        await logRepo.updateStatus(
          logs[2].id!,
          status: SendLogStatus.cancelled,
        );
        await CampaignRepository(
          db,
        ).updateStatus(multiMsgCampaignId, CampaignStatus.paused);

        // Seed 1,000-row campaign for lazy rendering check.
        final contacts1k = <Contact>[];
        for (var i = 0; i < 1000; i++) {
          final suffix = (10000000 + i).toString();
          contacts1k.add(
            await cRepo.insert(
              Contact(
                name: 'User $i',
                phoneNumber: '+2519$suffix',
                createdAt: 100 + i,
              ),
            ),
          );
        }
        final large = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Large 1k Campaign',
          contacts: contacts1k,
          messageBodies: const ['Bulk notice'],
          simMode: SimMode.single,
          sims: [bridge.sims.first],
          delayMs: 3000,
          createdAt: DateTime(2026, 9, 2, 8, 0).millisecondsSinceEpoch,
        );
        largeCampaignId = large.campaign.id!;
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
            home: CampaignReportScreen(campaignId: multiMsgCampaignId),
          ),
        ),
      );
      await _pumpUntilLoaded(tester, find.text('Messages (2)'));

      // Header metadata + ordered messages + counts.
      expect(find.textContaining('Alternate SIMs'), findsOneWidget);
      expect(find.textContaining('5s delay'), findsOneWidget);
      expect(find.text('Tot 4 · OK 1 · Fail 1'), findsOneWidget);
      expect(find.text('Pending: 1 · Cancelled: 1'), findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('First hello {name}'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('Second follow-up'), findsOneWidget);

      // Scroll down so both Selam rows in the lazy SliverList are visible.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -250));
      await tester.pumpAndSettle();

      // Archived contact still appears using saved phone snapshot & message order.
      expect(find.text('Selam (+251911000031)'), findsNWidgets(2));
      expect(find.textContaining('Msg #1 · Sent · SIM 1'), findsOneWidget);
      expect(find.textContaining('Msg #2 · Failed · SIM 1'), findsOneWidget);

      // Scroll back to filter chips before tapping filters.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 250));
      await tester.pumpAndSettle();

      // Filter by Cancelled -> only cancelled log shown.
      await tester.ensureVisible(find.text('Cancelled (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancelled (1)'));
      for (var i = 0; i < 60; i++) {
        await tester.pump();
        if (find.text('Selam (+251911000031)').evaluate().isEmpty &&
            find.text('Biruk (+251911000032)').evaluate().length == 1) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('Biruk (+251911000032)'), findsOneWidget);
      expect(find.text('Selam (+251911000031)'), findsNothing);

      // Filter back to All and search by saved number of archived contact.
      await tester.ensureVisible(find.text('All (4)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('All (4)'));
      await _pumpUntilLoaded(tester, find.text('Selam (+251911000031)'));
      await tester.enterText(find.byType(TextField), '000031');
      for (var i = 0; i < 60; i++) {
        await tester.pump();
        if (find.text('Biruk (+251911000032)').evaluate().isEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pumpAndSettle();
      expect(find.text('Biruk (+251911000032)'), findsNothing);

      // Verify 1,000-row campaign opens cleanly and renders lazily via SliverList.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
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
            home: CampaignReportScreen(campaignId: largeCampaignId),
          ),
        ),
      );
      await _pumpUntilLoaded(tester, find.text('All (1000)'));
      expect(find.text('Tot 1000 · OK 0 · Fail 0'), findsOneWidget);
      expect(
        find.byType(ListTile).evaluate().length,
        lessThan(30),
        reason: '1,000 rows must build lazily rather than eagerly',
      );
    },
  );

  testWidgets(
    'shows Resend on completed/cancelled campaigns, warns and excludes archived, prefills composer, and leaves original unchanged',
    (tester) async {
      late int originalCampaignId;
      await tester.runAsync(() async {
        final cRepo = ContactRepository(db);
        final c1Sent = await cRepo.insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911000101',
            createdAt: 1,
          ),
        );
        final c2Failed = await cRepo.insert(
          const Contact(
            name: 'Hana',
            phoneNumber: '+251911000102',
            createdAt: 2,
          ),
        );
        final c3ArchivedFailed = await cRepo.insert(
          const Contact(
            name: 'Archived',
            phoneNumber: '+251911000103',
            createdAt: 3,
          ),
        );
        final created = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Resend Source',
          contacts: [c1Sent, c2Failed, c3ArchivedFailed],
          messageBodies: const ['Hello {name}'],
          simMode: SimMode.alternate,
          sims: bridge.sims,
          delayMs: 6000,
          createdAt: 100,
        );
        originalCampaignId = created.campaign.id!;
        await cRepo.archive(c3ArchivedFailed.id!, deletedAtMs: 500);

        final logRepo = SendLogRepository(db);
        final logs = await logRepo.findByCampaign(originalCampaignId);
        await logRepo.updateStatus(
          logs[0].id!,
          status: SendLogStatus.sent,
          sentAt: 1000,
        );
        await logRepo.updateStatus(
          logs[1].id!,
          status: SendLogStatus.failed,
          errorCode: SmsErrorCode.radioOff,
          sentAt: 1100,
        );
        await logRepo.updateStatus(
          logs[2].id!,
          status: SendLogStatus.failed,
          errorCode: SmsErrorCode.noService,
          sentAt: 1200,
        );
        await CampaignRepository(
          db,
        ).updateStatus(originalCampaignId, CampaignStatus.completed);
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
            home: CampaignReportScreen(campaignId: originalCampaignId),
          ),
        ),
      );
      await _pumpUntilLoaded(tester, find.text('Resend'));

      await tester.tap(find.text('Resend'));
      await _pumpUntilLoaded(tester, find.text('Resend Campaign'));

      expect(find.text('Resend Campaign'), findsOneWidget);
      expect(find.text('Remaining daily allowance: 500 / 500'), findsOneWidget);
      expect(find.text('All recipients (2)'), findsOneWidget);
      expect(find.text('Unsuccessful or cancelled (1)'), findsOneWidget);
      expect(find.text('1 archived contact(s) excluded.'), findsOneWidget);
      expect(
        find.textContaining('Recipients may receive these messages again.'),
        findsOneWidget,
      );

      // Choose unsuccessful/cancelled subset and open Composer (must NOT start sending yet).
      await tester.tap(find.text('Unsuccessful or cancelled (1)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open Composer'));
      await _pumpUntilLoaded(tester, find.text('SIM 1 (Ethio)'));

      expect(bridge.dispatched, isEmpty);
      expect(find.text('1 Contacts Selected'), findsOneWidget);
      expect(find.text('Resend Source'), findsOneWidget);
      expect(find.text('Hello {name}'), findsOneWidget);
      expect(
        find.textContaining('1 archived contact(s) excluded.'),
        findsOneWidget,
      );

      // Edit title and scroll down to verify daily allowance and start the new campaign.
      await tester.enterText(
        find.widgetWithText(TextField, 'Resend Source'),
        'Resend Source Round 2',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      final listScrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      final startBtn = find.text('Start Sending');
      await tester.scrollUntilVisible(
        startBtn,
        200,
        scrollable: listScrollable,
      );
      await tester.pump();
      expect(find.text('Remaining today: 500 / 500'), findsOneWidget);
      await tester.ensureVisible(startBtn);
      await tester.pump();
      await tester.tap(startBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Start campaign?'), findsOneWidget);
      expect(
        find.textContaining('recipients may receive these messages again'),
        findsOneWidget,
      );

      await tester.tap(find.text('Start Sending').last);
      for (var i = 0; i < 60; i++) {
        if (find.text('Resend Source Round 2').evaluate().isNotEmpty &&
            find.text('Completed').evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      // A new campaign exists with its own 1 log; original campaign remains unchanged (3 logs: 1 ok, 2 failed).
      late List<Campaign> allCampaigns;
      late List<SendLog> originalLogs;
      late CampaignLogCounts originalCounts;
      await tester.runAsync(() async {
        allCampaigns = await CampaignRepository(db).getAll();
        originalLogs = await SendLogRepository(
          db,
        ).findByCampaign(originalCampaignId);
        originalCounts = await SendLogRepository(
          db,
        ).getCampaignCounts(originalCampaignId);
      });
      expect(allCampaigns, hasLength(2));
      expect(originalLogs, hasLength(3));
      expect(originalCounts.total, 3);
      expect(originalCounts.successful, 1);
      expect(originalCounts.failed, 2);
      expect(bridge.dispatched, hasLength(1));
    },
  );
}
