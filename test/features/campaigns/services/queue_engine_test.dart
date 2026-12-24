import 'dart:async';

import 'package:bulk_sms/core/constants/app_limits.dart';
import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_attempt_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_attempt.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ScheduledTimer implements QueueTimer {
  _ScheduledTimer(this.fireAt, this.onFire);

  final DateTime fireAt;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;

  @override
  bool get isActive => !cancelled && !fired;

  @override
  void cancel() {
    cancelled = true;
  }
}

class _DelayWaiter {
  _DelayWaiter(this.completeAt, this.completer);

  final DateTime completeAt;
  final Completer<void> completer;
}

class _FakeClock implements CancellableDelayClock {
  _FakeClock(this._now);

  DateTime _now;
  final List<_ScheduledTimer> _timers = [];
  final List<_ScheduledTimer> delayTimers = [];
  final List<_DelayWaiter> _delays = [];
  final List<Duration> recordedDelays = [];

  @override
  DateTime now() => _now;

  void setNow(DateTime next) {
    _now = next;
  }

  Future<void> advance(Duration duration) async {
    _now = _now.add(duration);
    for (final timer in List.of(_timers)) {
      if (!timer.cancelled && !timer.fired && !timer.fireAt.isAfter(_now)) {
        timer.fired = true;
        timer.onFire();
      }
    }
    for (final timer in List.of(delayTimers)) {
      if (!timer.cancelled && !timer.fired && !timer.fireAt.isAfter(_now)) {
        timer.fired = true;
        timer.onFire();
      }
    }
    for (final waiter in List.of(_delays)) {
      if (!waiter.completer.isCompleted && !waiter.completeAt.isAfter(_now)) {
        waiter.completer.complete();
      }
    }
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  QueueTimer startTimer(Duration duration, void Function() onFire) {
    final timer = _ScheduledTimer(_now.add(duration), onFire);
    _timers.add(timer);
    return timer;
  }

  @override
  QueueTimer startDelayTimer(Duration duration, void Function() onComplete) {
    recordedDelays.add(duration);
    final timer = _ScheduledTimer(_now.add(duration), onComplete);
    delayTimers.add(timer);
    return timer;
  }

  @override
  Future<void> delay(Duration duration) {
    recordedDelays.add(duration);
    final completer = Completer<void>();
    _delays.add(_DelayWaiter(_now.add(duration), completer));
    return completer.future;
  }
}

class _FakePermissionGateway implements SmsPermissionGateway {
  SmsPermissionStatus current = const SmsPermissionStatus(
    sendSmsGranted: true,
    phoneStateGranted: true,
    notificationGranted: true,
    permanentlyDenied: false,
  );

  @override
  Future<SmsPermissionStatus> checkStatus() async => current;

  @override
  Future<SmsPermissionStatus> requestPermissions() async => current;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<bool> openAppSettings() async => true;
}

class _DispatchedSmsCall {
  const _DispatchedSmsCall({
    required this.logId,
    required this.attemptId,
    required this.phoneNumber,
    required this.message,
    required this.subscriptionId,
  });

  final int logId;
  final int attemptId;
  final String phoneNumber;
  final String message;
  final int subscriptionId;
}

class _FakeSmsBridge extends SmsBridge {
  final StreamController<SmsDispatchEvent> eventController =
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

  final List<_DispatchedSmsCall> calls = [];
  final List<String> foregroundEvents = [];
  Future<void> Function(_DispatchedSmsCall call)? onSend;

  @override
  Stream<SmsDispatchEvent> get events => eventController.stream;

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
    final call = _DispatchedSmsCall(
      logId: logId,
      attemptId: attemptId,
      phoneNumber: phoneNumber,
      message: message,
      subscriptionId: subscriptionId,
    );
    calls.add(call);
    if (onSend != null) {
      await onSend!(call);
    }
  }

  @override
  Future<void> startForegroundService({
    String title = 'Bulk SMS',
    String text = 'Sending SMS...',
    int? progress,
    int? max,
  }) async {
    foregroundEvents.add('start');
  }

  @override
  Future<void> updateNotification({
    String title = 'Bulk SMS',
    required String text,
    int? progress,
    int? max,
  }) async {
    foregroundEvents.add('update:$text');
  }

  @override
  Future<void> stopForegroundService() async {
    foregroundEvents.add('stop');
  }

  void emitEvent(SmsDispatchEvent event) {
    eventController.add(event);
  }

  Future<void> dispose() => eventController.close();
}

Future<void> _waitUntil(
  FutureOr<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for async queue condition.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  sqfliteFfiInit();

  late AppDatabase db;
  late ContactRepository contactRepo;
  late CampaignRepository campaignRepo;
  late SendLogRepository sendLogRepo;
  late SendAttemptRepository sendAttemptRepo;
  late _FakeClock clock;
  late _FakePermissionGateway permissionGateway;
  late _FakeSmsBridge bridge;
  late QueueEngine engine;

  setUp(() async {
    db = AppDatabase(
      databaseFactory: databaseFactoryFfi,
      dbPath: inMemoryDatabasePath,
    );
    await db.database;
    contactRepo = ContactRepository(db);
    campaignRepo = CampaignRepository(db);
    sendLogRepo = SendLogRepository(db);
    sendAttemptRepo = SendAttemptRepository(db);
    clock = _FakeClock(DateTime(2026, 6, 1, 9, 0));
    permissionGateway = _FakePermissionGateway();
    bridge = _FakeSmsBridge();
    engine = QueueEngine(
      campaignRepository: campaignRepo,
      sendLogRepository: sendLogRepo,
      sendAttemptRepository: sendAttemptRepo,
      bridge: bridge,
      permissionService: SmsPermissionService(permissionGateway),
      clock: clock,
    );
  });

  tearDown(() async {
    await engine.dispose();
    await bridge.dispose();
    await db.close();
  });

  Future<List<Contact>> seedContacts(int count, {int startIndex = 0}) async {
    final saved = <Contact>[];
    for (var i = 0; i < count; i++) {
      final index = startIndex + i;
      final numSuffix = (1000000 + index).toString().padLeft(8, '0');
      saved.add(
        await contactRepo.insert(
          Contact(
            name: 'User $index',
            phoneNumber: '+2519$numSuffix',
            createdAt: 1000 + index,
          ),
        ),
      );
    }
    return saved;
  }

  test(
    'createCampaignWithQueue orders per-contact sequentially and splits alternate SIMs by recipient index',
    () async {
      final contacts = await seedContacts(3);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Launch',
        contacts: contacts,
        messageBodies: const ['Hello {name}', 'Follow up {name}'],
        simMode: SimMode.alternate,
        sims: bridge.sims,
        delayMs: 3000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      final logs = await sendLogRepo.findByCampaign(created.campaign.id!);
      expect(logs, hasLength(6));

      // Per-contact sequential: (C0, M0), (C0, M1), (C1, M0), (C1, M1), (C2, M0), (C2, M1)
      expect(logs.map((l) => l.contactId).toList(), [
        contacts[0].id,
        contacts[0].id,
        contacts[1].id,
        contacts[1].id,
        contacts[2].id,
        contacts[2].id,
      ]);
      expect(logs.map((l) => l.simSubscriptionId).toList(), [1, 1, 2, 2, 1, 1]);
      expect(logs.map((l) => l.simSlotIndex).toList(), [0, 0, 1, 1, 0, 0]);
    },
  );

  test(
    'persists sending + attempt before native call, throttles by max(delay, 2.5s * segments), and expands {name}',
    () async {
      final contacts = await seedContacts(2);
      final longTwoSegmentBody = '${'a' * 165} {name}'; // 2 GSM-7 segments
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Throttle Test',
        contacts: contacts,
        messageBodies: [longTwoSegmentBody],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 1000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      var persistedBeforeNative = false;
      bridge.onSend = (call) async {
        final storedLog = await sendLogRepo.findById(call.logId);
        final storedAttempt = await sendAttemptRepo.findById(call.attemptId);
        persistedBeforeNative =
            storedLog?.status == SendLogStatus.sending &&
            storedAttempt?.result == SendAttemptResult.pending;
        bridge.emitEvent(
          SmsDispatchEvent(
            logId: call.logId,
            attemptId: call.attemptId,
            status: SmsEventStatus.sent,
          ),
        );
      };

      await engine.startCampaign(created.campaign.id!);
      await _waitUntil(() => bridge.calls.length == 1);
      await _waitUntil(() => clock.recordedDelays.isNotEmpty);

      expect(bridge.calls, hasLength(1));
      expect(persistedBeforeNative, isTrue);
      expect(bridge.calls.first.message, endsWith(' User 0'));

      // Throttle should wait max(1000ms, 2500ms * 2 segments) = 5000ms before #2.
      expect(clock.recordedDelays, [const Duration(milliseconds: 5000)]);

      await clock.advance(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(bridge.calls, hasLength(1));

      await clock.advance(const Duration(seconds: 1));
      await _waitUntil(() async {
        final c = await campaignRepo.findById(created.campaign.id!);
        return c?.status == CampaignStatus.completed;
      });
      expect(bridge.calls, hasLength(2));

      final finalCampaign = await campaignRepo.findById(created.campaign.id!);
      expect(finalCampaign?.status, CampaignStatus.completed);
      expect(bridge.foregroundEvents.first, 'start');
      expect(bridge.foregroundEvents.last, 'stop');
    },
  );

  test(
    '30s timeout sets failed/TIMEOUT, late sent corrects to sent, delivered upgrades, duplicates ignored',
    () async {
      final contacts = await seedContacts(2);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Timeout & Late',
        contacts: contacts,
        messageBodies: const ['Hi {name}'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 1000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      bridge.onSend = (call) async {
        // First message silently drops broadcast to trigger 30s timeout; second sends immediately.
        if (call.logId == 2) {
          bridge.emitEvent(
            SmsDispatchEvent(
              logId: call.logId,
              attemptId: call.attemptId,
              status: SmsEventStatus.sent,
            ),
          );
        }
      };

      await engine.startCampaign(created.campaign.id!);
      await _waitUntil(() => bridge.calls.length == 1);
      expect(bridge.calls, hasLength(1));

      await clock.advance(const Duration(seconds: 30));
      await _waitUntil(() async {
        final log = await sendLogRepo.findById(bridge.calls.first.logId);
        return log?.status == SendLogStatus.failed;
      });

      final timedOutLog = await sendLogRepo.findById(bridge.calls.first.logId);
      final timedOutAttempt = await sendAttemptRepo.findById(
        bridge.calls.first.attemptId,
      );
      expect(timedOutLog?.status, SendLogStatus.failed);
      expect(timedOutLog?.errorCode, SmsErrorCode.timeout);
      expect(timedOutAttempt?.result, SendAttemptResult.failed);
      expect(timedOutAttempt?.errorCode, SmsErrorCode.timeout);

      // Advance throttle so second message dispatches.
      await _waitUntil(() => clock.recordedDelays.isNotEmpty);
      await clock.advance(const Duration(milliseconds: 2500));
      await _waitUntil(() => bridge.calls.length == 2);
      expect(bridge.calls, hasLength(2));

      // Late `sent` event arrives for first attempt -> upgrades TIMEOUT to sent.
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.first.logId,
          attemptId: bridge.calls.first.attemptId,
          status: SmsEventStatus.sent,
        ),
      );
      await _waitUntil(() async {
        final log = await sendLogRepo.findById(bridge.calls.first.logId);
        return log?.status == SendLogStatus.sent;
      });

      final correctedLog = await sendLogRepo.findById(bridge.calls.first.logId);
      expect(correctedLog?.status, SendLogStatus.sent);
      expect(correctedLog?.errorCode, isNull);

      // `delivered` upgrades `sent` -> `delivered`, and duplicate/stale `failed` is ignored.
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.first.logId,
          attemptId: bridge.calls.first.attemptId,
          status: SmsEventStatus.delivered,
        ),
      );
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.first.logId,
          attemptId: bridge.calls.first.attemptId,
          status: SmsEventStatus.failed,
          errorCode: SmsErrorCode.genericFailure,
        ),
      );
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.first.logId,
          attemptId: bridge.calls.first.attemptId,
          status: SmsEventStatus.sent,
        ),
      );
      await _waitUntil(() async {
        final log = await sendLogRepo.findById(bridge.calls.first.logId);
        return log?.status == SendLogStatus.delivered;
      });

      final deliveredLog = await sendLogRepo.findById(bridge.calls.first.logId);
      expect(deliveredLog?.status, SendLogStatus.delivered);
      expect(bridge.calls, hasLength(2));
    },
  );

  test(
    'pause waits for in-flight SMS, resume sends remaining without duplicates, cancel marks pending cancelled',
    () async {
      final contacts = await seedContacts(3);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Pause & Cancel',
        contacts: contacts,
        messageBodies: const ['Hello {name}'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 3000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      final firstInFlight = Completer<void>();
      bridge.onSend = (call) async {
        if (call.logId == 1) {
          firstInFlight.complete();
        } else {
          bridge.emitEvent(
            SmsDispatchEvent(
              logId: call.logId,
              attemptId: call.attemptId,
              status: SmsEventStatus.sent,
            ),
          );
        }
      };

      await engine.startCampaign(created.campaign.id!);
      await firstInFlight.future;

      final pauseFuture = engine.pause();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Pause must wait for in-flight log 1.
      var campaignWhileInFlight = await campaignRepo.findById(
        created.campaign.id!,
      );
      expect(campaignWhileInFlight?.status, CampaignStatus.running);

      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.first.logId,
          attemptId: bridge.calls.first.attemptId,
          status: SmsEventStatus.sent,
        ),
      );
      await pauseFuture;

      expect(bridge.calls, hasLength(1));
      final pausedCampaign = await campaignRepo.findById(created.campaign.id!);
      expect(pausedCampaign?.status, CampaignStatus.paused);

      // Resume sends log 2, then cancel stops during throttle before log 3.
      await engine.resumeCampaign(created.campaign.id!);
      await _waitUntil(() => bridge.calls.length == 2);
      await _waitUntil(() async {
        final log2 = await sendLogRepo.findById(bridge.calls[1].logId);
        return log2?.status == SendLogStatus.sent;
      });

      await engine.cancelCampaign(created.campaign.id!);
      final cancelledCampaign = await campaignRepo.findById(
        created.campaign.id!,
      );
      expect(cancelledCampaign?.status, CampaignStatus.cancelled);

      final logs = await sendLogRepo.findByCampaign(created.campaign.id!);
      expect(logs[0].status, SendLogStatus.sent);
      expect(logs[1].status, SendLogStatus.sent);
      expect(logs[2].status, SendLogStatus.cancelled);
      expect(bridge.calls.map((c) => c.logId).toList(), [1, 2]);
    },
  );

  test(
    'enforces single running campaign and pauses cleanly when permissions revoked or SIM removed',
    () async {
      final contacts = await seedContacts(2);
      final c1 = await campaignRepo.createCampaignWithQueue(
        title: 'First',
        contacts: contacts,
        messageBodies: const ['Msg'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 1000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final c2 = await campaignRepo.createCampaignWithQueue(
        title: 'Second',
        contacts: contacts,
        messageBodies: const ['Msg'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 1000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      await engine.startCampaign(c1.campaign.id!);
      await _waitUntil(() => bridge.calls.length == 1);

      await expectLater(
        () => engine.startCampaign(c2.campaign.id!),
        throwsA(isA<AppValidationException>()),
      );

      // Complete log 1 and remove SIM before log 2 dispatches.
      bridge.sims = const [];
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.first.logId,
          attemptId: bridge.calls.first.attemptId,
          status: SmsEventStatus.sent,
        ),
      );
      await _waitUntil(() => clock.recordedDelays.isNotEmpty);
      await clock.advance(const Duration(milliseconds: 2500));
      await _waitUntil(
        () =>
            engine.state.status == CampaignStatus.paused &&
            engine.state.pauseReason == QueuePauseReason.simUnavailable,
      );

      expect(engine.state.status, CampaignStatus.paused);
      expect(engine.state.pauseReason, QueuePauseReason.simUnavailable);
      expect(bridge.calls, hasLength(1));

      // Restore SIM, revoke permission, and try resuming.
      bridge.sims = const [
        SimInfo(
          subscriptionId: 1,
          slotIndex: 0,
          carrierName: 'Ethio',
          displayName: 'SIM 1',
        ),
      ];
      permissionGateway.current = const SmsPermissionStatus(
        sendSmsGranted: false,
        phoneStateGranted: true,
        permanentlyDenied: false,
      );

      await engine.resumeCampaign(c1.campaign.id!);
      await _waitUntil(
        () =>
            engine.state.status == CampaignStatus.paused &&
            engine.state.pauseReason == QueuePauseReason.permissionRevoked,
      );

      expect(engine.state.status, CampaignStatus.paused);
      expect(engine.state.pauseReason, QueuePauseReason.permissionRevoked);
      expect(bridge.calls, hasLength(1));
    },
  );

  test(
    'enforces 500 attempts per local day (retries included) across 499/500/501 boundaries and resets at local midnight',
    () async {
      final seedLogContact = await seedContacts(1);
      final dummyCampaign = await campaignRepo.createCampaignWithQueue(
        title: 'Earlier Today',
        contacts: seedLogContact,
        messageBodies: const ['Setup'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 0,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final dummyLog = (await sendLogRepo.findByCampaign(
        dummyCampaign.campaign.id!,
      )).first;

      // Record 498 attempts today (including failed retries) so the next 2 sends are 499 and 500,
      // and the 3rd queued message hits the 501 boundary and pauses.
      await sendLogRepo.updateStatus(
        dummyLog.id!,
        status: SendLogStatus.failed,
        errorCode: SmsErrorCode.noService,
        sentAt: clock.now().millisecondsSinceEpoch,
      );
      final todayAt10 = DateTime(2026, 6, 1, 10, 0);
      clock.setNow(todayAt10);
      for (var i = 0; i < 498; i++) {
        await sendAttemptRepo.insert(
          SendAttempt(
            logId: dummyLog.id!,
            dispatchedAt: todayAt10
                .add(Duration(seconds: i))
                .millisecondsSinceEpoch,
            subscriptionId: 1,
            finishedAt: todayAt10
                .add(Duration(seconds: i))
                .millisecondsSinceEpoch,
            result: i.isEven
                ? SendAttemptResult.sent
                : SendAttemptResult.failed,
            errorCode: i.isEven ? null : SmsErrorCode.noService,
          ),
        );
      }
      expect(await engine.getAttemptsTodayCount(), 498);

      // Queue 3 more contacts -> #1 (499th) and #2 (500th) send; #3 (501st) pauses at daily limit.
      final targetContacts = await seedContacts(3, startIndex: 1);
      final campaign = await campaignRepo.createCampaignWithQueue(
        title: 'Daily Cap Campaign',
        contacts: targetContacts,
        messageBodies: const ['Quota check'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 0,
        createdAt: clock.now().millisecondsSinceEpoch,
      );

      bridge.onSend = (call) async {
        bridge.emitEvent(
          SmsDispatchEvent(
            logId: call.logId,
            attemptId: call.attemptId,
            status: SmsEventStatus.sent,
          ),
        );
      };

      await engine.startCampaign(campaign.campaign.id!);
      await _waitUntil(() => bridge.calls.length == 1);
      expect(await engine.getAttemptsTodayCount(), 499);

      await _waitUntil(() => clock.recordedDelays.isNotEmpty);
      await clock.advance(const Duration(milliseconds: 2500));
      await _waitUntil(() => bridge.calls.length == 2);
      expect(await engine.getAttemptsTodayCount(), kDailySmsLimit);

      await _waitUntil(() => clock.recordedDelays.length == 2);
      await clock.advance(const Duration(milliseconds: 2500));
      await _waitUntil(
        () =>
            engine.state.status == CampaignStatus.paused &&
            engine.state.pauseReason == QueuePauseReason.dailyLimitReached,
      );

      expect(bridge.calls, hasLength(2));
      expect(await engine.getAttemptsTodayCount(), 500);
      expect(
        engine.state.pauseMessage,
        contains('Daily limit of 500 SMS attempts'),
      );

      final beforeMidnightLogs = await sendLogRepo.findByCampaign(
        campaign.campaign.id!,
      );
      expect(beforeMidnightLogs[0].status, SendLogStatus.sent);
      expect(beforeMidnightLogs[1].status, SendLogStatus.sent);
      expect(beforeMidnightLogs[2].status, SendLogStatus.pending);

      // Advance across local midnight -> daily count resets to 0 and remaining row (#3) dispatches.
      clock.setNow(DateTime(2026, 6, 2, 0, 1));
      expect(await engine.getAttemptsTodayCount(), 0);

      await engine.resumeCampaign(campaign.campaign.id!);
      await _waitUntil(() => engine.state.status == CampaignStatus.completed);

      expect(bridge.calls, hasLength(3));
      final afterMidnightLogs = await sendLogRepo.findByCampaign(
        campaign.campaign.id!,
      );
      expect(afterMidnightLogs[0].status, SendLogStatus.sent);
      expect(afterMidnightLogs[1].status, SendLogStatus.sent);
      expect(afterMidnightLogs[2].status, SendLogStatus.sent);
    },
  );

  test(
    'campaigns paused at an older limit stay paused until explicit resume',
    () async {
      final contacts = await seedContacts(2);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Previously Paused at Old Cap',
        contacts: contacts,
        messageBodies: const ['Hello'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 0,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final campaignId = created.campaign.id!;
      final logs = await sendLogRepo.findByCampaign(campaignId);

      await sendLogRepo.updateStatus(
        logs[0].id!,
        status: SendLogStatus.sent,
        sentAt: clock.now().millisecondsSinceEpoch,
      );
      for (var i = 0; i < 100; i++) {
        await sendAttemptRepo.insert(
          SendAttempt(
            logId: logs[0].id!,
            dispatchedAt: clock.now().millisecondsSinceEpoch + i,
            subscriptionId: 1,
            finishedAt: clock.now().millisecondsSinceEpoch + i,
            result: SendAttemptResult.sent,
          ),
        );
      }
      await campaignRepo.updateStatus(campaignId, CampaignStatus.paused);

      // Launch recovery must not auto-start already paused campaigns.
      final recovered = await engine.recoverOnLaunch();
      expect(recovered, isEmpty);
      expect(
        (await campaignRepo.findById(campaignId))?.status,
        CampaignStatus.paused,
      );
      expect(bridge.calls, isEmpty);

      // Explicit Resume sends remaining pending message under the new 500 cap.
      bridge.onSend = (call) async {
        bridge.emitEvent(
          SmsDispatchEvent(
            logId: call.logId,
            attemptId: call.attemptId,
            status: SmsEventStatus.sent,
          ),
        );
      };
      await engine.resumeCampaign(campaignId);
      await _waitUntil(() => engine.state.status == CampaignStatus.completed);
      expect(bridge.calls, hasLength(1));
      expect(bridge.calls.single.logId, logs[1].id!);
    },
  );

  test(
    'recoverOnLaunch marks sending as INTERRUPTED, pauses running campaigns, and prevents resend on resume',
    () async {
      final contacts = await seedContacts(3);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Interrupted Batch',
        contacts: contacts,
        messageBodies: const ['Hello {name}'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 0,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final campaignId = created.campaign.id!;
      final logs = await sendLogRepo.findByCampaign(campaignId);

      // Simulate row 0 already sent, row 1 interrupted mid-send, row 2 still pending.
      await sendLogRepo.updateStatus(
        logs[0].id!,
        status: SendLogStatus.sent,
        sentAt: clock.now().millisecondsSinceEpoch,
      );
      final interruptedAttempt = await sendLogRepo.claimPendingForSending(
        logs[1].id!,
        simSubscriptionId: 1,
        simSlotIndex: 0,
        dispatchedAt: clock.now().millisecondsSinceEpoch,
      );
      await campaignRepo.updateStatus(campaignId, CampaignStatus.running);

      final recovered = await engine.recoverOnLaunch();
      expect(recovered, hasLength(1));
      expect(recovered.first.campaign.id, campaignId);
      expect(recovered.first.campaign.status, CampaignStatus.paused);
      expect(recovered.first.interruptedCount, 1);
      expect(recovered.first.pendingCount, 1);

      final recoveredLogs = await sendLogRepo.findByCampaign(campaignId);
      expect(recoveredLogs[0].status, SendLogStatus.sent);
      expect(recoveredLogs[1].status, SendLogStatus.failed);
      expect(recoveredLogs[1].errorCode, SmsErrorCode.interrupted);
      expect(recoveredLogs[2].status, SendLogStatus.pending);

      final recoveredAttempt = await sendAttemptRepo.findById(
        interruptedAttempt!.id!,
      );
      expect(recoveredAttempt?.result, SendAttemptResult.failed);
      expect(recoveredAttempt?.errorCode, SmsErrorCode.interrupted);

      // Second launch check is a no-op.
      expect(await engine.recoverOnLaunch(), isEmpty);

      // Resuming after recovery dispatches ONLY row 2 (never resends row 0 or INTERRUPTED row 1).
      bridge.onSend = (call) async {
        bridge.emitEvent(
          SmsDispatchEvent(
            logId: call.logId,
            attemptId: call.attemptId,
            status: SmsEventStatus.sent,
          ),
        );
      };
      await engine.resumeCampaign(campaignId);
      await _waitUntil(() => engine.state.status == CampaignStatus.completed);

      expect(bridge.calls, hasLength(1));
      expect(bridge.calls.single.logId, logs[2].id);

      final finalLogs = await sendLogRepo.findByCampaign(campaignId);
      expect(finalLogs[0].status, SendLogStatus.sent);
      expect(finalLogs[1].status, SendLogStatus.failed);
      expect(finalLogs[1].errorCode, SmsErrorCode.interrupted);
      expect(finalLogs[2].status, SendLogStatus.sent);
    },
  );

  test(
    'cancel while running stops service, keeps in-flight row open for late real callback, and survives restart',
    () async {
      final contacts = await seedContacts(3);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Cancel Running',
        contacts: contacts,
        messageBodies: const ['Hello {name}'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 3000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final campaignId = created.campaign.id!;

      final firstInFlight = Completer<void>();
      bridge.onSend = (call) async {
        if (!firstInFlight.isCompleted) {
          firstInFlight.complete();
        }
      };

      await engine.startCampaign(campaignId);
      await firstInFlight.future;

      await engine.cancelCampaign(campaignId);

      // Service stopped immediately; pending rows cancelled; #1 still sending; #2/#3 never sent.
      expect(bridge.calls, hasLength(1));
      expect(bridge.foregroundEvents.last, 'stop');
      expect(
        (await campaignRepo.findById(campaignId))?.status,
        CampaignStatus.cancelled,
      );

      var logs = await sendLogRepo.findByCampaign(campaignId);
      expect(logs[0].status, SendLogStatus.sending);
      expect(logs[1].status, SendLogStatus.cancelled);
      expect(logs[2].status, SendLogStatus.cancelled);

      // Late real callbacks for #1 record its real sent/delivered result without reopening campaign.
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.single.logId,
          attemptId: bridge.calls.single.attemptId,
          status: SmsEventStatus.sent,
        ),
      );
      await _waitUntil(() async {
        final updated = await sendLogRepo.findById(bridge.calls.single.logId);
        return updated?.status == SendLogStatus.sent;
      });
      bridge.emitEvent(
        SmsDispatchEvent(
          logId: bridge.calls.single.logId,
          attemptId: bridge.calls.single.attemptId,
          status: SmsEventStatus.delivered,
        ),
      );
      await _waitUntil(() async {
        final updated = await sendLogRepo.findById(bridge.calls.single.logId);
        return updated?.status == SendLogStatus.delivered;
      });

      expect(bridge.calls, hasLength(1));
      expect(
        (await campaignRepo.findById(campaignId))?.status,
        CampaignStatus.cancelled,
      );

      // Survives app restart cleanly without prompting recovery.
      expect(await engine.recoverOnLaunch(), isEmpty);
      logs = await sendLogRepo.findByCampaign(campaignId);
      expect(logs[0].status, SendLogStatus.delivered);
      expect(logs[1].status, SendLogStatus.cancelled);
      expect(logs[2].status, SendLogStatus.cancelled);
    },
  );

  test(
    'cancel during delay cancels active wait timer and stops service without sending next SMS',
    () async {
      final contacts = await seedContacts(2);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Cancel During Delay',
        contacts: contacts,
        messageBodies: const ['Msg'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 5000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final campaignId = created.campaign.id!;

      bridge.onSend = (call) async {
        bridge.emitEvent(
          SmsDispatchEvent(
            logId: call.logId,
            attemptId: call.attemptId,
            status: SmsEventStatus.sent,
          ),
        );
      };

      await engine.startCampaign(campaignId);
      await _waitUntil(() => clock.delayTimers.isNotEmpty);
      final delayTimer = clock.delayTimers.single;
      expect(delayTimer.isActive, isTrue);

      await engine.cancelCampaign(campaignId);

      expect(delayTimer.cancelled, isTrue);
      expect(delayTimer.isActive, isFalse);
      expect(bridge.foregroundEvents.last, 'stop');

      // Advancing past delay must never trigger SMS #2.
      await clock.advance(const Duration(seconds: 10));
      expect(bridge.calls, hasLength(1));
      expect(
        (await campaignRepo.findById(campaignId))?.status,
        CampaignStatus.cancelled,
      );
      final logs = await sendLogRepo.findByCampaign(campaignId);
      expect(logs[0].status, SendLogStatus.sent);
      expect(logs[1].status, SendLogStatus.cancelled);
    },
  );

  test(
    'cancel while paused and double-tap cancel are idempotent and preserve sent history',
    () async {
      final contacts = await seedContacts(3);
      final created = await campaignRepo.createCampaignWithQueue(
        title: 'Cancel Paused',
        contacts: contacts,
        messageBodies: const ['Msg'],
        simMode: SimMode.single,
        sims: [bridge.sims.first],
        delayMs: 3000,
        createdAt: clock.now().millisecondsSinceEpoch,
      );
      final campaignId = created.campaign.id!;

      bridge.onSend = (call) async {
        bridge.emitEvent(
          SmsDispatchEvent(
            logId: call.logId,
            attemptId: call.attemptId,
            status: SmsEventStatus.sent,
          ),
        );
      };

      await engine.startCampaign(campaignId);
      await _waitUntil(() => bridge.calls.length == 1);
      await _waitUntil(() async {
        final first = await sendLogRepo.findById(bridge.calls.single.logId);
        return first?.status == SendLogStatus.sent;
      });
      await engine.pause();
      expect(
        (await campaignRepo.findById(campaignId))?.status,
        CampaignStatus.paused,
      );

      // Double-tap cancel concurrently and sequentially.
      await Future.wait([
        engine.cancelCampaign(campaignId),
        engine.cancelCampaign(campaignId),
      ]);
      await engine.cancelCampaign(campaignId);

      expect(bridge.calls, hasLength(1));
      expect(bridge.foregroundEvents.last, 'stop');
      expect(
        (await campaignRepo.findById(campaignId))?.status,
        CampaignStatus.cancelled,
      );
      final logs = await sendLogRepo.findByCampaign(campaignId);
      expect(logs[0].status, SendLogStatus.sent);
      expect(logs[1].status, SendLogStatus.cancelled);
      expect(logs[2].status, SendLogStatus.cancelled);
    },
  );
}
