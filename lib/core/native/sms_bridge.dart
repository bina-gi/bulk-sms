import 'dart:async';

import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart' as ph;

/// Metadata for an active SIM card returned by Android `SubscriptionManager`.
final class SimInfo {
  /// Creates a [SimInfo].
  const SimInfo({
    required this.subscriptionId,
    required this.slotIndex,
    required this.carrierName,
    required this.displayName,
  });

  /// Android telephony `subscriptionId`.
  final int subscriptionId;

  /// Zero-based physical SIM slot index (`0` = SIM 1, `1` = SIM 2).
  final int slotIndex;

  /// Carrier name reported by the SIM.
  final String carrierName;

  /// User-facing SIM display name.
  final String displayName;

  /// Human-readable label, e.g. `SIM 1 (Ethio Telecom)`.
  String get label {
    final slotLabel = 'SIM ${slotIndex + 1}';
    final name = displayName.isNotEmpty ? displayName : carrierName;
    return name.isNotEmpty ? '$slotLabel ($name)' : slotLabel;
  }

  /// Reconstructs a [SimInfo] from a platform channel map.
  factory SimInfo.fromMap(Map<Object?, Object?> map) {
    return SimInfo(
      subscriptionId: map['subscriptionId']! as int,
      slotIndex: map['slotIndex']! as int,
      carrierName: (map['carrierName'] as String?) ?? '',
      displayName: (map['displayName'] as String?) ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SimInfo &&
          runtimeType == other.runtimeType &&
          subscriptionId == other.subscriptionId &&
          slotIndex == other.slotIndex &&
          carrierName == other.carrierName &&
          displayName == other.displayName;

  @override
  int get hashCode =>
      Object.hash(subscriptionId, slotIndex, carrierName, displayName);
}

/// Dispatch/delivery status emitted by native `BroadcastReceiver` handlers.
enum SmsEventStatus {
  sent('sent'),
  delivered('delivered'),
  failed('failed');

  const SmsEventStatus(this.channelValue);

  /// String value transmitted over the `EventChannel`.
  final String channelValue;

  /// Parses an [SmsEventStatus] from the native event payload.
  static SmsEventStatus fromChannelValue(String raw) {
    for (final value in SmsEventStatus.values) {
      if (value.channelValue == raw) {
        return value;
      }
    }
    throw AppSmsException(
      'Unsupported SMS event status "$raw".',
      code: 'INVALID_EVENT_STATUS',
    );
  }
}

/// Native SMS result event emitted on `com.bulksms.app/sms_events`.
final class SmsDispatchEvent {
  /// Creates an [SmsDispatchEvent].
  const SmsDispatchEvent({
    required this.logId,
    required this.attemptId,
    required this.status,
    this.errorCode,
  });

  /// Target `send_logs.id`.
  final int logId;

  /// Target `send_attempts.id`.
  final int attemptId;

  /// Outcome status (`sent`, `delivered`, or `failed`).
  final SmsEventStatus status;

  /// Error reason when [status] is [SmsEventStatus.failed].
  final SmsErrorCode? errorCode;

  /// Reconstructs an [SmsDispatchEvent] from a native event map.
  factory SmsDispatchEvent.fromMap(Map<Object?, Object?> map) {
    final rawError = map['errorCode'] as String?;
    return SmsDispatchEvent(
      logId: (map['logId']! as num).toInt(),
      attemptId: (map['attemptId']! as num).toInt(),
      status: SmsEventStatus.fromChannelValue(map['status']! as String),
      errorCode: rawError != null ? SmsErrorCode.fromDbValue(rawError) : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SmsDispatchEvent &&
          runtimeType == other.runtimeType &&
          logId == other.logId &&
          attemptId == other.attemptId &&
          status == other.status &&
          errorCode == other.errorCode;

  @override
  int get hashCode => Object.hash(logId, attemptId, status, errorCode);
}

/// Snapshot of runtime permissions required for SIM reading and SMS dispatch.
final class SmsPermissionStatus {
  /// Creates an [SmsPermissionStatus].
  const SmsPermissionStatus({
    required this.sendSmsGranted,
    required this.phoneStateGranted,
    required this.permanentlyDenied,
    this.notificationGranted = true,
  });

  /// Whether `SEND_SMS` is granted.
  final bool sendSmsGranted;

  /// Whether `READ_PHONE_STATE` is granted.
  final bool phoneStateGranted;

  /// Whether `POST_NOTIFICATIONS` is granted (always `true` below API 33).
  final bool notificationGranted;

  /// Whether either required permission is permanently denied (requires App Settings).
  final bool permanentlyDenied;

  /// Whether both `SEND_SMS` and `READ_PHONE_STATE` are granted.
  bool get allGranted => sendSmsGranted && phoneStateGranted;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SmsPermissionStatus &&
          runtimeType == other.runtimeType &&
          sendSmsGranted == other.sendSmsGranted &&
          phoneStateGranted == other.phoneStateGranted &&
          notificationGranted == other.notificationGranted &&
          permanentlyDenied == other.permanentlyDenied;

  @override
  int get hashCode => Object.hash(
    sendSmsGranted,
    phoneStateGranted,
    notificationGranted,
    permanentlyDenied,
  );
}

/// Abstraction over `permission_handler` for testing runtime SMS permissions.
abstract class SmsPermissionGateway {
  /// Checks the current status of `SEND_SMS`, `READ_PHONE_STATE`, and notifications.
  Future<SmsPermissionStatus> checkStatus();

  /// Requests `SEND_SMS`, `READ_PHONE_STATE`, and notification permissions.
  Future<SmsPermissionStatus> requestPermissions();

  /// Requests `POST_NOTIFICATIONS` on Android 13+ (API 33+); granted automatically below API 33.
  Future<bool> requestNotificationPermission();

  /// Opens the Android system App Settings page for this app.
  Future<bool> openAppSettings();
}

/// Default [SmsPermissionGateway] backed by `permission_handler`.
class PluginSmsPermissionGateway implements SmsPermissionGateway {
  /// Creates a [PluginSmsPermissionGateway].
  const PluginSmsPermissionGateway();

  @override
  Future<SmsPermissionStatus> checkStatus() async {
    final smsStatus = await ph.Permission.sms.status;
    final phoneStatus = await ph.Permission.phone.status;
    final notificationStatus = await ph.Permission.notification.status;
    return _mapStatuses(smsStatus, phoneStatus, notificationStatus);
  }

  @override
  Future<SmsPermissionStatus> requestPermissions() async {
    final statuses = await [
      ph.Permission.sms,
      ph.Permission.phone,
      ph.Permission.notification,
    ].request();
    final smsStatus =
        statuses[ph.Permission.sms] ?? await ph.Permission.sms.status;
    final phoneStatus =
        statuses[ph.Permission.phone] ?? await ph.Permission.phone.status;
    final notificationStatus =
        statuses[ph.Permission.notification] ??
        await ph.Permission.notification.status;
    return _mapStatuses(smsStatus, phoneStatus, notificationStatus);
  }

  @override
  Future<bool> requestNotificationPermission() async {
    final status = await ph.Permission.notification.request();
    return status.isGranted;
  }

  @override
  Future<bool> openAppSettings() => ph.openAppSettings();

  SmsPermissionStatus _mapStatuses(
    ph.PermissionStatus smsStatus,
    ph.PermissionStatus phoneStatus,
    ph.PermissionStatus notificationStatus,
  ) {
    return SmsPermissionStatus(
      sendSmsGranted: smsStatus.isGranted,
      phoneStateGranted: phoneStatus.isGranted,
      notificationGranted: notificationStatus.isGranted,
      permanentlyDenied:
          smsStatus.isPermanentlyDenied || phoneStatus.isPermanentlyDenied,
    );
  }
}

/// Helper for checking/requesting `SEND_SMS`, `READ_PHONE_STATE`, and `POST_NOTIFICATIONS`,
/// and opening Android App Settings when needed.
class SmsPermissionService {
  /// Creates an [SmsPermissionService].
  const SmsPermissionService(this._gateway);

  final SmsPermissionGateway _gateway;

  /// Returns current `SEND_SMS`, `READ_PHONE_STATE`, and notification permission status.
  Future<SmsPermissionStatus> checkPermissions() => _gateway.checkStatus();

  /// Requests runtime SMS, phone state, and notification permissions.
  Future<SmsPermissionStatus> requestPermissions() =>
      _gateway.requestPermissions();

  /// Requests `POST_NOTIFICATIONS` on Android 13+ (API 33+).
  Future<bool> requestNotificationPermission() =>
      _gateway.requestNotificationPermission();

  /// Opens the system App Settings page so the user can grant revoked permissions.
  Future<bool> openAppSettings() => _gateway.openAppSettings();
}

/// Typed Dart wrapper over the native Android SMS `MethodChannel` and `EventChannel`.
class SmsBridge {
  /// Creates an [SmsBridge] bound to the default or overridden channels.
  SmsBridge({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _methodChannel = methodChannel ?? defaultMethodChannel,
      _eventChannel = eventChannel ?? defaultEventChannel;

  /// Method channel name (`SPEC 5.1`).
  static const MethodChannel defaultMethodChannel = MethodChannel(
    'com.bulksms.app/sms_methods',
  );

  /// Event channel name (`SPEC 5.1`).
  static const EventChannel defaultEventChannel = EventChannel(
    'com.bulksms.app/sms_events',
  );

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  Stream<SmsDispatchEvent>? _cachedEventStream;

  /// Queries Android `SubscriptionManager` for all active SIM cards.
  Future<List<SimInfo>> getAvailableSims() async {
    try {
      final raw = await _methodChannel.invokeMethod<List<Object?>>(
        'getAvailableSims',
      );
      if (raw == null) {
        return const [];
      }
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(SimInfo.fromMap)
          .toList(growable: false);
    } on PlatformException catch (error, stackTrace) {
      throw _mapPlatformException(error, stackTrace, 'discover active SIMs');
    }
  }

  /// Dispatches a single SMS attempt natively using `SmsManager`.
  Future<void> sendSms({
    required int logId,
    required int attemptId,
    required String phoneNumber,
    required String message,
    required int subscriptionId,
  }) async {
    try {
      await _methodChannel.invokeMethod<void>('sendSms', {
        'logId': logId,
        'attemptId': attemptId,
        'phoneNumber': phoneNumber,
        'message': message,
        'subscriptionId': subscriptionId,
      });
    } on PlatformException catch (error, stackTrace) {
      throw _mapPlatformException(error, stackTrace, 'send SMS');
    }
  }

  /// Starts [SmsForegroundService] with an ongoing progress notification and
  /// partial `WakeLock`.
  Future<void> startForegroundService({
    String title = 'Bulk SMS',
    String text = 'Sending SMS...',
    int? progress,
    int? max,
  }) async {
    try {
      await _methodChannel.invokeMethod<void>('startForegroundService', {
        'title': title,
        'text': text,
        if (progress != null) 'progress': progress,
        if (max != null) 'max': max,
      });
    } on PlatformException catch (error, stackTrace) {
      throw _mapPlatformException(
        error,
        stackTrace,
        'start foreground service',
      );
    }
  }

  /// Updates the active foreground service notification text/progress.
  Future<void> updateNotification({
    String title = 'Bulk SMS',
    required String text,
    int? progress,
    int? max,
  }) async {
    try {
      await _methodChannel.invokeMethod<void>('updateNotification', {
        'title': title,
        'text': text,
        if (progress != null) 'progress': progress,
        if (max != null) 'max': max,
      });
    } on PlatformException catch (error, stackTrace) {
      throw _mapPlatformException(error, stackTrace, 'update notification');
    }
  }

  /// Stops [SmsForegroundService] and releases its partial `WakeLock`.
  Future<void> stopForegroundService() async {
    try {
      await _methodChannel.invokeMethod<void>('stopForegroundService');
    } on PlatformException catch (error, stackTrace) {
      throw _mapPlatformException(error, stackTrace, 'stop foreground service');
    }
  }

  /// Broadcast stream of native sent/delivered/failed events from Android.
  Stream<SmsDispatchEvent> get events {
    return _cachedEventStream ??= _eventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map<Object?, Object?>)
        .map(
          (event) => SmsDispatchEvent.fromMap(event as Map<Object?, Object?>),
        )
        .asBroadcastStream();
  }

  AppException _mapPlatformException(
    PlatformException error,
    StackTrace stackTrace,
    String action,
  ) {
    if (error.code == 'PERMISSION_DENIED') {
      return AppPermissionException(
        error.message ?? 'Required Android SMS/phone permission was denied.',
        code: error.code,
        cause: error,
        stackTrace: stackTrace,
      );
    }
    return AppSmsException(
      error.message ?? 'Failed to $action.',
      code: error.code,
      cause: error,
      stackTrace: stackTrace,
    );
  }
}

/// Riverpod provider for [SmsPermissionService].
final smsPermissionServiceProvider = Provider<SmsPermissionService>(
  (ref) => const SmsPermissionService(PluginSmsPermissionGateway()),
);

/// Riverpod provider for [SmsBridge].
final smsBridgeProvider = Provider<SmsBridge>((ref) => SmsBridge());

/// Riverpod provider streaming [SmsDispatchEvent] updates from Android.
final smsEventsProvider = StreamProvider<SmsDispatchEvent>(
  (ref) => ref.watch(smsBridgeProvider).events,
);
