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
import 'package:bulk_sms/features/campaigns/screens/campaign_report_screen.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/composer/screens/compose_campaign_screen.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _WidgetFakeClock implements QueueClock {
  @override
  DateTime now() => DateTime(2026, 7, 15, 10, 30);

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

class _WidgetFakePermissionGateway implements SmsPermissionGateway {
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

class _WidgetFakeSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> _events =
      StreamController<SmsDispatchEvent>.broadcast();

  List<SimInfo> sims = const [];
  final List<int> dispatchedLogIds = [];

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

Future<void> _waitForUi(WidgetTester tester, Finder finder) async {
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
  late _WidgetFakeSmsBridge bridge;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    bridge = _WidgetFakeSmsBridge();
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
  });

  testWidgets('single-SIM device locks selection and hides alternate option', (
    tester,
  ) async {
    bridge.sims = const [
      SimInfo(
        subscriptionId: 11,
        slotIndex: 0,
        carrierName: 'Ethio Telecom',
        displayName: 'Ethio Telecom',
      ),
    ];

    late Contact contact;
    await tester.runAsync(() async {
      contact = await ContactRepository(db).insert(
        const Contact(
          name: 'Dawit',
          phoneNumber: '+251911223344',
          createdAt: 100,
        ),
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          smsBridgeProvider.overrideWithValue(bridge),
          smsPermissionServiceProvider.overrideWithValue(
            SmsPermissionService(_WidgetFakePermissionGateway()),
          ),
          queueClockProvider.overrideWithValue(_WidgetFakeClock()),
        ],
        child: MaterialApp(
          home: ComposeCampaignScreen(selectedContactIds: {contact.id!}),
        ),
      ),
    );
    await _waitForUi(tester, find.text('Single SIM detected (locked)'));

    expect(find.text('1 Contacts Selected'), findsOneWidget);
    expect(find.text('SIM 1 (Ethio Telecom)'), findsOneWidget);
    expect(find.text('Single SIM detected (locked)'), findsOneWidget);
    expect(find.text('Alternate SIMs (Split evenly)'), findsNothing);

    // Start Sending disabled when message is empty.
    final listScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    final startText = find.text('Start Sending');
    await tester.scrollUntilVisible(startText, 200, scrollable: listScrollable);
    await tester.ensureVisible(startText);
    await tester.pumpAndSettle();
    final startBtn = tester.widget<FilledButton>(
      find.ancestor(
        of: startText,
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );
    expect(startBtn.onPressed, isNull);
  });

  testWidgets(
    'dual-SIM variant supports alternate mode, {name} chip, live counter, quota warning, and opens progress',
    (tester) async {
      bridge.sims = const [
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

      late Contact c1;
      late Contact c2;
      await tester.runAsync(() async {
        final repo = ContactRepository(db);
        c1 = await repo.insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911000001',
            createdAt: 100,
          ),
        );
        c2 = await repo.insert(
          const Contact(
            name: 'Hana',
            phoneNumber: '+251911000002',
            createdAt: 101,
          ),
        );
        // 99 prior attempts -> 1 left today -> 2 messages warns user.
        final seedCamp = await CampaignRepository(db).createCampaignWithQueue(
          title: 'Seed',
          contacts: [c1],
          messageBodies: const ['S'],
          simMode: SimMode.single,
          sims: [bridge.sims.first],
          delayMs: 3000,
          createdAt: 100,
        );
        final seedLog = (await SendLogRepository(
          db,
        ).findByCampaign(seedCamp.campaign.id!)).first;
        for (var i = 0; i < kDailySmsLimit - 1; i++) {
          await SendAttemptRepository(db).insert(
            SendAttempt(
              logId: seedLog.id!,
              dispatchedAt:
                  DateTime(2026, 7, 15, 8, 0).millisecondsSinceEpoch + i,
              subscriptionId: 1,
              finishedAt:
                  DateTime(2026, 7, 15, 8, 0).millisecondsSinceEpoch + i,
              result: SendAttemptResult.sent,
            ),
          );
        }
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            smsBridgeProvider.overrideWithValue(bridge),
            smsPermissionServiceProvider.overrideWithValue(
              SmsPermissionService(_WidgetFakePermissionGateway()),
            ),
            queueClockProvider.overrideWithValue(_WidgetFakeClock()),
          ],
          child: MaterialApp(
            home: ComposeCampaignScreen(selectedContactIds: {c1.id!, c2.id!}),
          ),
        ),
      );
      await _waitForUi(tester, find.text('Alternate SIMs (Split evenly)'));

      expect(find.text('2 Contacts Selected'), findsOneWidget);
      expect(find.text('SIM 1 (Ethio)'), findsOneWidget);
      expect(find.text('SIM 2 (Safaricom)'), findsOneWidget);
      expect(find.text('Alternate SIMs (Split evenly)'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Write SMS message...').first,
        'Hello ',
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(ActionChip, '{name}'));
      await tester.pump();

      // GSM-7 extension chars '{' and '}' each count as 2 septets: 6 + 2 + 4 + 2 = 14.
      expect(
        find.text('Chars: 14 | Encoding: GSM-7 | Segments: 1'),
        findsOneWidget,
      );

      final listScrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      final altOption = find.text('Alternate SIMs (Split evenly)');
      await tester.scrollUntilVisible(
        altOption,
        200,
        scrollable: listScrollable,
      );
      await tester.ensureVisible(altOption);
      await tester.pumpAndSettle();
      await tester.tap(altOption);
      await tester.pumpAndSettle();

      final startFinder = find.text('Start Sending');
      await tester.scrollUntilVisible(
        startFinder,
        200,
        scrollable: listScrollable,
      );
      await tester.ensureVisible(startFinder);
      await tester.pumpAndSettle();

      expect(find.text('Remaining today: 1 / 500'), findsOneWidget);
      expect(find.textContaining('exceeds today'), findsOneWidget);

      await tester.tap(startFinder);
      await tester.pumpAndSettle();
      expect(find.text('Start campaign?'), findsOneWidget);

      await tester.tap(find.text('Start Sending').last);
      for (var i = 0; i < 60; i++) {
        if (find.byType(CampaignReportScreen).evaluate().isNotEmpty &&
            find.text('Paused').evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.byType(CampaignReportScreen), findsOneWidget);
      expect(find.text('Paused'), findsOneWidget);
      expect(find.text('Tot 2 · OK 1 · Fail 0'), findsOneWidget);
      expect(find.text('Pending: 1 · Cancelled: 0'), findsOneWidget);
    },
  );
}
