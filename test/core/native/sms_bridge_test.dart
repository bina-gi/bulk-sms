import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePermissionGateway implements SmsPermissionGateway {
  SmsPermissionStatus statusToReturn = const SmsPermissionStatus(
    sendSmsGranted: false,
    phoneStateGranted: false,
    permanentlyDenied: false,
  );
  SmsPermissionStatus requestResult = const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    permanentlyDenied: false,
  );
  bool openedSettings = false;

  @override
  Future<SmsPermissionStatus> checkStatus() async => statusToReturn;

  @override
  Future<SmsPermissionStatus> requestPermissions() async => requestResult;

  @override
  Future<bool> openAppSettings() async {
    openedSettings = true;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('com.bulksms.app/sms_methods');
  const eventChannelName = 'com.bulksms.app/sms_events';

  late SmsBridge bridge;

  setUp(() {
    bridge = SmsBridge(
      methodChannel: methodChannel,
      eventChannel: const EventChannel(eventChannelName),
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(const EventChannel(eventChannelName), null);
  });

  group('SmsBridge.getAvailableSims', () {
    test('decodes active SIM cards from MethodChannel', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (call) async {
            expect(call.method, 'getAvailableSims');
            return [
              {
                'subscriptionId': 2,
                'slotIndex': 0,
                'carrierName': 'Ethio Telecom',
                'displayName': 'SIM 1',
              },
              {
                'subscriptionId': 5,
                'slotIndex': 1,
                'carrierName': 'Safaricom ET',
                'displayName': '',
              },
            ];
          });

      final sims = await bridge.getAvailableSims();
      expect(sims, [
        const SimInfo(
          subscriptionId: 2,
          slotIndex: 0,
          carrierName: 'Ethio Telecom',
          displayName: 'SIM 1',
        ),
        const SimInfo(
          subscriptionId: 5,
          slotIndex: 1,
          carrierName: 'Safaricom ET',
          displayName: '',
        ),
      ]);
      expect(sims.first.label, 'SIM 1 (SIM 1)');
      expect(sims.last.label, 'SIM 2 (Safaricom ET)');
    });

    test('maps PERMISSION_DENIED to AppPermissionException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (_) async {
            throw PlatformException(
              code: 'PERMISSION_DENIED',
              message: 'READ_PHONE_STATE required',
            );
          });

      await expectLater(
        bridge.getAvailableSims(),
        throwsA(isA<AppPermissionException>()),
      );
    });
  });

  group('SmsBridge.sendSms', () {
    test(
      'forwards logId, attemptId, phoneNumber, message, subscriptionId',
      () async {
        MethodCall? capturedCall;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(methodChannel, (call) async {
              capturedCall = call;
              return null;
            });

        await bridge.sendSms(
          logId: 42,
          attemptId: 7,
          phoneNumber: '+251911223344',
          message: 'Hello Bulk SMS',
          subscriptionId: 2,
        );

        expect(capturedCall?.method, 'sendSms');
        expect(capturedCall?.arguments, {
          'logId': 42,
          'attemptId': 7,
          'phoneNumber': '+251911223344',
          'message': 'Hello Bulk SMS',
          'subscriptionId': 2,
        });
      },
    );

    test('maps dispatch errors to AppSmsException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(methodChannel, (_) async {
            throw PlatformException(
              code: 'SEND_FAILED',
              message: 'SmsManager unavailable',
            );
          });

      await expectLater(
        bridge.sendSms(
          logId: 1,
          attemptId: 1,
          phoneNumber: '+251911223344',
          message: 'Hi',
          subscriptionId: 1,
        ),
        throwsA(isA<AppSmsException>()),
      );
    });
  });

  group('SmsBridge.events', () {
    test(
      'decodes sent, delivered, and failed events with logId and attemptId',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(
              const EventChannel(eventChannelName),
              MockStreamHandler.inline(
                onListen: (arguments, events) {
                  events.success({
                    'logId': 10,
                    'attemptId': 100,
                    'status': 'sent',
                    'errorCode': null,
                  });
                  events.success({
                    'logId': 10,
                    'attemptId': 100,
                    'status': 'delivered',
                  });
                  events.success({
                    'logId': 11,
                    'attemptId': 101,
                    'status': 'failed',
                    'errorCode': 'NULL_PDU',
                  });
                },
              ),
            );

        final received = await bridge.events.take(3).toList();
        expect(received, const [
          SmsDispatchEvent(
            logId: 10,
            attemptId: 100,
            status: SmsEventStatus.sent,
          ),
          SmsDispatchEvent(
            logId: 10,
            attemptId: 100,
            status: SmsEventStatus.delivered,
          ),
          SmsDispatchEvent(
            logId: 11,
            attemptId: 101,
            status: SmsEventStatus.failed,
            errorCode: SmsErrorCode.nullPdu,
          ),
        ]);
      },
    );
  });

  group('SmsPermissionService', () {
    test('checks, requests, and opens app settings via gateway', () async {
      final gateway = _FakePermissionGateway();
      final service = SmsPermissionService(gateway);

      final initial = await service.checkPermissions();
      expect(initial.allGranted, isFalse);

      final requested = await service.requestPermissions();
      expect(requested.allGranted, isTrue);

      expect(await service.openAppSettings(), isTrue);
      expect(gateway.openedSettings, isTrue);
    });
  });
}
