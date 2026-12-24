import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/settings/data/settings_repository.dart';
import 'package:bulk_sms/features/settings/screens/settings_controller.dart';
import 'package:bulk_sms/features/settings/screens/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _WidgetClock implements QueueClock {
  @override
  DateTime now() => DateTime(2026, 9, 1, 12, 0);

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
  SmsPermissionStatus status = const SmsPermissionStatus(
    sendSmsGranted: false,
    phoneStateGranted: true,
    notificationGranted: true,
    permanentlyDenied: false,
  );
  bool openedSettings = false;

  @override
  Future<SmsPermissionStatus> checkStatus() async => status;

  @override
  Future<SmsPermissionStatus> requestPermissions() async {
    status = const SmsPermissionStatus(
      sendSmsGranted: true,
      phoneStateGranted: true,
      notificationGranted: true,
      permanentlyDenied: false,
    );
    return status;
  }

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> openAppSettings() async {
    openedSettings = true;
    return true;
  }
}

class _WidgetSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> _events =
      StreamController<SmsDispatchEvent>.broadcast();

  @override
  Stream<SmsDispatchEvent> get events => _events.stream;

  @override
  Future<List<SimInfo>> getAvailableSims() async => const [];

  @override
  Future<void> sendSms({
    required int logId,
    required int attemptId,
    required String phoneNumber,
    required String message,
    required int subscriptionId,
  }) async {}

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

class _WidgetBackupGateway implements BackupSaveGateway {
  @override
  Future<String?> saveBackup({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  }) async => '/downloads/$fileName';
}

Future<void> _pumpUntilLoaded(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump();
    if (finder.evaluate().isNotEmpty) {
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

  late Directory tempDir;
  late AppDatabase db;
  late _WidgetPermGateway permGateway;
  late _WidgetSmsBridge bridge;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bulk_sms_settings_ui_');
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: p.join(tempDir.path, 'ui.db'),
    );
    await db.database;
    permGateway = _WidgetPermGateway();
    bridge = _WidgetSmsBridge();
  });

  tearDown(() async {
    await bridge.dispose();
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget buildApp() => ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      smsPermissionServiceProvider.overrideWithValue(
        SmsPermissionService(permGateway),
      ),
      smsBridgeProvider.overrideWithValue(bridge),
      queueClockProvider.overrideWithValue(_WidgetClock()),
      backupSaveGatewayProvider.overrideWithValue(_WidgetBackupGateway()),
      appVersionProvider.overrideWithValue('1.1.0+2'),
    ],
    child: const MaterialApp(home: SettingsScreen()),
  );

  testWidgets(
    'displays delay, daily quota, permissions fix actions, SMS prompt tip, version, no restore/country setting, and typed clear confirmation',
    (tester) async {
      await tester.runAsync(() async {
        await ContactRepository(db).insert(
          const Contact(
            name: 'Abebe',
            phoneNumber: '+251911223344',
            createdAt: 100,
          ),
        );
      });

      await tester.pumpWidget(buildApp());
      await _pumpUntilLoaded(tester, find.text('Denied'));

      expect(find.text('Default Send Delay'), findsOneWidget);
      expect(find.text("Today's usage: 0 / 500"), findsOneWidget);
      expect(find.text('Denied'), findsOneWidget);
      expect(find.text('Granted'), findsNWidgets(2));

      // No restore or country-code setting exists.
      expect(find.textContaining('Restore'), findsNothing);
      expect(find.textContaining('Country code'), findsNothing);

      // Permission fix action grants SEND_SMS.
      final grantBtn = find.text('Grant Permissions');
      await tester.ensureVisible(grantBtn);
      await tester.tap(grantBtn);
      await _pumpUntilLoaded(tester, find.text('Granted'));
      expect(find.text('Granted'), findsNWidgets(3));

      // Android SMS confirmation tip & App Version visible on scroll.
      final tipFinder = find.text('Android SMS Confirmation Tip');
      await tester.drag(find.byType(ListView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(tipFinder, findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -450));
      await tester.pumpAndSettle();
      expect(find.text('1.1.0+2'), findsOneWidget);

      await tester.ensureVisible(find.text('Made by Biniyam'));
      await tester.pumpAndSettle();
      expect(find.text('Made by Biniyam'), findsOneWidget);
      expect(find.text('https://github.com/bina-gi'), findsOneWidget);

      // Clear All Data opens typed confirmation dialog requiring 'DELETE'.
      final clearBtn = find.text('Clear All Data');
      await tester.ensureVisible(clearBtn);
      await tester.tap(clearBtn);
      await tester.pumpAndSettle();

      expect(find.text('Clear all app data?'), findsOneWidget);
      expect(find.text('Type "DELETE" to confirm:'), findsOneWidget);

      var confirmWidget = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Clear Data'),
      );
      expect(confirmWidget.onPressed, isNull);

      await tester.enterText(find.byType(TextField).last, 'DELETE');
      await tester.pump();
      confirmWidget = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Clear Data'),
      );
      expect(confirmWidget.onPressed, isNotNull);

      await tester.tap(find.widgetWithText(FilledButton, 'Clear Data'));
      var isCleared = false;
      for (var i = 0; i < 60; i++) {
        final empty = await tester.runAsync(
          () async => (await ContactRepository(db).getAll()).isEmpty,
        );
        if (empty == true) {
          isCleared = true;
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(isCleared, isTrue);
    },
  );

  testWidgets(
    'disables Clear All Data and Backup while a campaign is running',
    (tester) async {
      await tester.runAsync(() async {
        final c = await ContactRepository(db).insert(
          const Contact(
            name: 'Selam',
            phoneNumber: '+251911000001',
            createdAt: 100,
          ),
        );
        final camp = await CampaignRepository(db).createWithMessages(
          const Campaign(
            title: 'Active',
            simMode: SimMode.single,
            simSubscriptionId: 1,
            status: CampaignStatus.running,
            createdAt: 100,
          ),
          const [CampaignMessage(campaignId: 0, sequenceOrder: 1, body: 'Hi')],
        );
        expect(c.id, isNotNull);
        expect(camp.campaign.status, CampaignStatus.running);
      });

      await tester.pumpWidget(buildApp());
      await _pumpUntilLoaded(
        tester,
        find.textContaining('Sending is currently active'),
      );

      await tester.drag(find.byType(ListView), const Offset(0, -500));
      await tester.pumpAndSettle();

      final backupBtn = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Export Database Backup'),
          matching: find.byWidgetPredicate((w) => w is FilledButton),
        ),
      );
      final clearBtn = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Clear All Data'),
          matching: find.byWidgetPredicate((w) => w is FilledButton),
        ),
      );
      expect(backupBtn.onPressed, isNull);
      expect(clearBtn.onPressed, isNull);
    },
  );
}
