import 'dart:async';

import 'package:bulk_sms/core/native/debug_sms_test_screen.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePermissionGateway implements SmsPermissionGateway {
  SmsPermissionStatus status = const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    permanentlyDenied: false,
  );
  bool openedSettings = false;
  bool notificationRequested = false;

  @override
  Future<SmsPermissionStatus> checkStatus() async => status;

  @override
  Future<SmsPermissionStatus> requestPermissions() async => status;

  @override
  Future<bool> requestNotificationPermission() async {
    notificationRequested = true;
    return true;
  }

  @override
  Future<bool> openAppSettings() async {
    openedSettings = true;
    return true;
  }
}

class _FakeSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> eventController =
      StreamController<SmsDispatchEvent>.broadcast();

  final List<Map<String, Object?>> sendCalls = [];
  final List<String> foregroundActions = [];

  List<SimInfo> simsToReturn = const [
    SimInfo(
      subscriptionId: 1,
      slotIndex: 0,
      displayName: 'Ethio Telecom',
      carrierName: 'ethio telecom',
    ),
    SimInfo(
      subscriptionId: 2,
      slotIndex: 1,
      displayName: 'Safaricom ET',
      carrierName: 'Safaricom',
    ),
  ];

  @override
  Stream<SmsDispatchEvent> get events => eventController.stream;

  @override
  Future<List<SimInfo>> getAvailableSims() async => simsToReturn;

  @override
  Future<void> sendSms({
    required int logId,
    required int attemptId,
    required String phoneNumber,
    required String message,
    required int subscriptionId,
  }) async {
    sendCalls.add({
      'logId': logId,
      'attemptId': attemptId,
      'phoneNumber': phoneNumber,
      'message': message,
      'subscriptionId': subscriptionId,
    });
  }

  @override
  Future<void> startForegroundService({
    String title = 'Bulk SMS',
    String text = 'Sending SMS...',
    int? progress,
    int? max,
  }) async {
    foregroundActions.add('start:$title:$text');
  }

  @override
  Future<void> updateNotification({
    String title = 'Bulk SMS',
    required String text,
    int? progress,
    int? max,
  }) async {
    foregroundActions.add('update:$text');
  }

  @override
  Future<void> stopForegroundService() async {
    foregroundActions.add('stop');
  }

  Future<void> dispose() => eventController.close();
}

void main() {
  testWidgets('lists SIMs, never auto-sends, and sends one test SMS per SIM', (
    tester,
  ) async {
    final gateway = _FakePermissionGateway();
    final bridge = _FakeSmsBridge();
    addTearDown(bridge.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          smsPermissionServiceProvider.overrideWithValue(
            SmsPermissionService(gateway),
          ),
          smsBridgeProvider.overrideWithValue(bridge),
        ],
        child: const MaterialApp(home: DebugSmsTestScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Detected SIMs (2)'), findsOneWidget);
    expect(find.text('SIM 1 (Ethio Telecom)'), findsOneWidget);
    expect(find.text('SIM 2 (Safaricom ET)'), findsOneWidget);
    expect(bridge.sendCalls, isEmpty);

    await tester.tap(find.text('App Settings'));
    await tester.pump();
    expect(gateway.openedSettings, isTrue);

    await tester.enterText(
      find.widgetWithText(TextField, 'Recipient Phone (+251 / 09 / 07)'),
      '12345',
    );
    final listScrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    final sendButton = find.text('Send Test SMS');
    await tester.scrollUntilVisible(
      sendButton,
      200,
      scrollable: listScrollable,
    );
    await tester.tap(sendButton);
    await tester.pump();
    expect(bridge.sendCalls, isEmpty);

    final phoneField = find.widgetWithText(
      TextField,
      'Recipient Phone (+251 / 09 / 07)',
    );
    await tester.scrollUntilVisible(
      phoneField,
      -200,
      scrollable: listScrollable,
    );
    await tester.enterText(phoneField, '0911223344');
    await tester.scrollUntilVisible(
      sendButton,
      200,
      scrollable: listScrollable,
    );
    await tester.tap(sendButton);
    await tester.pump();

    expect(bridge.sendCalls, hasLength(1));
    expect(bridge.sendCalls.first['phoneNumber'], '+251911223344');
    expect(bridge.sendCalls.first['subscriptionId'], 1);

    final sim2 = find.text('SIM 2 (Safaricom ET)');
    await tester.scrollUntilVisible(sim2, -200, scrollable: listScrollable);
    await tester.tap(sim2);
    await tester.pump();
    await tester.scrollUntilVisible(
      sendButton,
      200,
      scrollable: listScrollable,
    );
    await tester.tap(sendButton);
    await tester.pump();

    expect(bridge.sendCalls, hasLength(2));
    expect(bridge.sendCalls.last['subscriptionId'], 2);

    bridge.eventController.add(
      const SmsDispatchEvent(
        logId: 101,
        attemptId: 202,
        status: SmsEventStatus.failed,
        errorCode: SmsErrorCode.noService,
      ),
    );
    await tester.pump();

    final eventTile = find.text('log=101 attempt=202: failed');
    await tester.scrollUntilVisible(eventTile, 200, scrollable: listScrollable);
    expect(eventTile, findsOneWidget);
    expect(find.text('NO_SERVICE'), findsOneWidget);
  });

  testWidgets('test ticker starts foreground service, updates, and stops', (
    tester,
  ) async {
    final gateway = _FakePermissionGateway();
    final bridge = _FakeSmsBridge();
    addTearDown(bridge.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          smsPermissionServiceProvider.overrideWithValue(
            SmsPermissionService(gateway),
          ),
          smsBridgeProvider.overrideWithValue(bridge),
        ],
        child: const MaterialApp(home: DebugSmsTestScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    final startButton = find.text('Start Test Ticker');
    await tester.ensureVisible(startButton);
    await tester.pumpAndSettle();
    await tester.tap(startButton);
    await tester.pump();

    expect(gateway.notificationRequested, isTrue);
    expect(
      bridge.foregroundActions.first,
      startsWith('start:Bulk SMS Ticker Test:Tick 0 / 120'),
    );

    await tester.pump(const Duration(seconds: 2));
    expect(
      bridge.foregroundActions.where((a) => a.startsWith('update:')).length,
      2,
    );

    final stopButton = find.text('Stop Test Ticker');
    await tester.ensureVisible(stopButton);
    await tester.pumpAndSettle();
    await tester.tap(stopButton);
    await tester.pump();
    expect(bridge.foregroundActions.last, 'stop');
  });
}
