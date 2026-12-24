import 'dart:async';
import 'dart:math' as math;

import 'package:bulk_sms/core/constants/app_limits.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/core/utils/sms_segment_counter.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_attempt_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';

/// Handle for cancelling scheduled queue timers cleanly in production and tests.
abstract interface class QueueTimer {
  /// Whether this timer is still pending.
  bool get isActive;

  /// Cancels this timer before it fires.
  void cancel();
}

/// Injectable clock & timer source so throttling, timeouts, and calendar-day
/// transitions can be tested deterministically without real waits.
abstract interface class QueueClock {
  /// Returns the current local timestamp.
  DateTime now();

  /// Schedules [onFire] after [duration].
  QueueTimer startTimer(Duration duration, void Function() onFire);

  /// Asynchronously waits for [duration].
  Future<void> delay(Duration duration);
}

/// Optional [QueueClock] capability supporting cancellable delay timers.
abstract interface class CancellableDelayClock implements QueueClock {
  /// Starts a cancellable delay timer invoking [onComplete] after [duration].
  QueueTimer startDelayTimer(Duration duration, void Function() onComplete);
}

class _DartQueueTimer implements QueueTimer {
  _DartQueueTimer(this._timer);

  final Timer _timer;

  @override
  bool get isActive => _timer.isActive;

  @override
  void cancel() => _timer.cancel();
}

/// Default [QueueClock] backed by system wall time and `dart:async.Timer`.
class SystemQueueClock implements QueueClock, CancellableDelayClock {
  /// Creates a [SystemQueueClock].
  const SystemQueueClock();

  @override
  DateTime now() => DateTime.now();

  @override
  QueueTimer startTimer(Duration duration, void Function() onFire) =>
      _DartQueueTimer(Timer(duration, onFire));

  @override
  QueueTimer startDelayTimer(Duration duration, void Function() onComplete) =>
      startTimer(duration, onComplete);

  @override
  Future<void> delay(Duration duration) => Future<void>.delayed(duration);
}

/// Reason a campaign stopped automatically or manually into `paused`.
enum QueuePauseReason {
  /// User tapped Pause.
  userPaused,

  /// Local calendar daily limit ([kDailySmsLimit] attempts) was reached.
  dailyLimitReached,

  /// `SEND_SMS` or `READ_PHONE_STATE` permission was revoked.
  permissionRevoked,

  /// Target SIM subscription is missing or inactive.
  simUnavailable,

  /// Campaign was running when the app closed and was paused during launch recovery.
  recoveredInterrupted,
}

/// Observable execution state of [QueueEngine].
final class QueueEngineState {
  /// Creates a [QueueEngineState].
  const QueueEngineState({
    this.activeCampaignId,
    this.status,
    this.counts = const CampaignLogCounts(),
    this.pauseReason,
    this.pauseMessage,
    this.inFlightLogId,
    this.inFlightAttemptId,
  });

  /// Campaign currently running or most recently controlled by the engine.
  final int? activeCampaignId;

  /// Latest known campaign status, or `null` when idle.
  final CampaignStatus? status;

  /// Latest log status breakdown for [activeCampaignId].
  final CampaignLogCounts counts;

  /// Reason the campaign is paused, when [status] is [CampaignStatus.paused].
  final QueuePauseReason? pauseReason;

  /// Human-readable message describing [pauseReason].
  final String? pauseMessage;

  /// Log ID currently waiting for a native `sent`/timeout settlement, if any.
  final int? inFlightLogId;

  /// Attempt ID currently in flight, if any.
  final int? inFlightAttemptId;

  /// Whether a dispatch loop is actively processing a campaign.
  bool get isRunning => status == CampaignStatus.running;

  /// Returns a copy with updated fields.
  QueueEngineState copyWith({
    int? activeCampaignId,
    bool clearActiveCampaignId = false,
    CampaignStatus? status,
    bool clearStatus = false,
    CampaignLogCounts? counts,
    QueuePauseReason? pauseReason,
    bool clearPauseReason = false,
    String? pauseMessage,
    bool clearPauseMessage = false,
    int? inFlightLogId,
    bool clearInFlightLogId = false,
    int? inFlightAttemptId,
    bool clearInFlightAttemptId = false,
  }) {
    return QueueEngineState(
      activeCampaignId: clearActiveCampaignId
          ? null
          : (activeCampaignId ?? this.activeCampaignId),
      status: clearStatus ? null : (status ?? this.status),
      counts: counts ?? this.counts,
      pauseReason: clearPauseReason ? null : (pauseReason ?? this.pauseReason),
      pauseMessage: clearPauseMessage
          ? null
          : (pauseMessage ?? this.pauseMessage),
      inFlightLogId: clearInFlightLogId
          ? null
          : (inFlightLogId ?? this.inFlightLogId),
      inFlightAttemptId: clearInFlightAttemptId
          ? null
          : (inFlightAttemptId ?? this.inFlightAttemptId),
    );
  }
}

/// Sequential SMS dispatch engine enforcing single-campaign execution,
/// segment-aware throttling, persist-before-send, 30s timeouts, late event
/// reconciliation, and clean pause/resume/cancel lifecycle.
class QueueEngine {
  /// Creates a [QueueEngine].
  QueueEngine({
    required CampaignRepository campaignRepository,
    required SendLogRepository sendLogRepository,
    required SendAttemptRepository sendAttemptRepository,
    required SmsBridge bridge,
    required SmsPermissionService permissionService,
    QueueClock? clock,
    this.sendTimeout = const Duration(seconds: 30),
    this.minMsPerSegment = 2500,
    this.dailySendLimit = kDailySmsLimit,
  }) : _campaignRepo = campaignRepository,
       _sendLogRepo = sendLogRepository,
       _sendAttemptRepo = sendAttemptRepository,
       _bridge = bridge,
       _permissionService = permissionService,
       _clock = clock ?? const SystemQueueClock();

  /// Default timeout waiting for Android `sentIntent` (`SPEC 5.3`).
  final Duration sendTimeout;

  /// Minimum milliseconds per segment (`2500 ms` keeps throughput <= 24 seg/min).
  final int minMsPerSegment;

  /// Maximum SMS send attempts per local calendar day (`DECISIONS.md #2`).
  final int dailySendLimit;

  final CampaignRepository _campaignRepo;
  final SendLogRepository _sendLogRepo;
  final SendAttemptRepository _sendAttemptRepo;
  final SmsBridge _bridge;
  final SmsPermissionService _permissionService;
  final QueueClock _clock;

  final StreamController<QueueEngineState> _stateController =
      StreamController<QueueEngineState>.broadcast();
  QueueEngineState _state = const QueueEngineState();

  StreamSubscription<SmsDispatchEvent>? _eventSub;
  Future<void> _eventSerialChain = Future<void>.value();

  Completer<void>? _loopDone;
  Completer<void>? _delayInterrupt;
  QueueTimer? _delayTimer;
  final Map<int, QueueTimer> _attemptTimeoutTimers = {};
  final Map<int, Future<void>> _inFlightCancels = {};
  Completer<void>? _inFlightSettled;
  int? _waitingAttemptId;
  bool _pauseRequested = false;
  bool _cancelRequested = false;
  bool _disposed = false;

  /// Current immutable state snapshot.
  QueueEngineState get state => _state;

  /// Broadcast stream of state snapshots for UI/controller subscribers.
  Stream<QueueEngineState> get stateStream => _stateController.stream;

  /// Recovers any campaigns/logs interrupted by swipe-away or crash on launch.
  ///
  /// Any `sending` rows become `failed` (`INTERRUPTED`), and `running`
  /// campaigns become `paused` so the UI can prompt for Resume or Cancel.
  Future<List<RecoveredCampaign>> recoverOnLaunch() {
    _ensureNotDisposed();
    return _sendLogRepo.recoverInterruptedOnLaunch(
      recoveredAt: _clock.now().millisecondsSinceEpoch,
    );
  }

  /// Returns how many send attempts have been dispatched in the current local
  /// calendar day.
  Future<int> getAttemptsTodayCount() {
    final (startMs, endMs) = localDayWindowMs(_clock.now());
    return _sendAttemptRepo.countDispatchedBetween(startMs, endMs);
  }

  /// Computes `[startMs, endMs)` for the local calendar day of [reference].
  static (int startMs, int endMs) localDayWindowMs(DateTime reference) {
    final local = reference.toLocal();
    final dayStart = DateTime(local.year, local.month, local.day);
    final nextDayStart = DateTime(local.year, local.month, local.day + 1);
    return (
      dayStart.millisecondsSinceEpoch,
      nextDayStart.millisecondsSinceEpoch,
    );
  }

  /// Starts dispatching a `draft` (or `paused`) campaign sequentially.
  Future<void> startCampaign(int campaignId) async {
    _ensureNotDisposed();
    if (_loopDone != null) {
      throw const AppValidationException(
        'Another campaign is already running.',
      );
    }

    final campaign = await _campaignRepo.findById(campaignId);
    if (campaign == null) {
      throw AppValidationException('Campaign $campaignId was not found.');
    }
    if (campaign.status == CampaignStatus.completed ||
        campaign.status == CampaignStatus.cancelled) {
      throw AppValidationException(
        'Cannot start a campaign that is already ${campaign.status.dbValue}.',
      );
    }
    if (await _campaignRepo.hasRunningCampaign(excludeCampaignId: campaignId)) {
      throw const AppValidationException(
        'Another campaign is already running.',
      );
    }
    if (campaign.status == CampaignStatus.running) {
      throw const AppValidationException('Campaign is already running.');
    }

    final messages = await _campaignRepo.getMessages(campaignId);
    final messageBodies = {
      for (final message in messages) message.id!: message.body,
    };

    _ensureEventListener();

    _pauseRequested = false;
    _cancelRequested = false;
    final loopDone = Completer<void>();
    _loopDone = loopDone;

    unawaited(_runLoop(campaign, messageBodies, loopDone));
  }

  /// Resumes a `paused` campaign from its remaining `pending` rows.
  Future<void> resumeCampaign(int campaignId) => startCampaign(campaignId);

  /// Manually retries specific failed [logIds] in [campaignId] (optionally
  /// switching to [overrideSubscriptionId]/[overrideSlotIndex]), then starts
  /// the campaign through the standard queue loop (enforcing permissions, SIM
  /// checks, throttling, and the daily limit).
  Future<void> retryFailedLogs({
    required int campaignId,
    required List<int> logIds,
    int? overrideSubscriptionId,
    int? overrideSlotIndex,
  }) async {
    _ensureNotDisposed();
    if (_loopDone != null) {
      throw const AppValidationException(
        'Another campaign is already running.',
      );
    }
    if (logIds.isEmpty) {
      throw const AppValidationException(
        'Select at least one failed message to retry.',
      );
    }
    if (await _campaignRepo.hasRunningCampaign(excludeCampaignId: campaignId)) {
      throw const AppValidationException(
        'Another campaign is already running.',
      );
    }

    final requeued = await _sendLogRepo.requeueFailedLogsForRetry(
      campaignId: campaignId,
      logIds: logIds,
      overrideSubscriptionId: overrideSubscriptionId,
      overrideSlotIndex: overrideSlotIndex,
    );
    if (requeued == 0) {
      throw const AppValidationException(
        'No failed messages matched for retry.',
      );
    }

    await startCampaign(campaignId);
  }

  /// Requests pause after any current in-flight SMS finishes, then returns once
  /// the engine has stopped and released the foreground service.
  Future<void> pause() async {
    final activeLoop = _loopDone;
    if (activeLoop == null) {
      return;
    }
    _pauseRequested = true;
    _interruptDelay();
    await activeLoop.future;
  }

  /// Cancels [campaignId]: marks all remaining `pending` rows `cancelled`,
  /// stops any pending delay timer, foreground service and wake lock, and sets
  /// the campaign `cancelled`. Any SMS already handed to Android cannot be
  /// recalled; its eventual native result (or timeout) still updates that row.
  Future<void> cancelCampaign(int campaignId) {
    _ensureNotDisposed();
    final existing = _inFlightCancels[campaignId];
    if (existing != null) {
      return existing;
    }
    final future = _performCancelCampaign(campaignId).whenComplete(() {
      _inFlightCancels.remove(campaignId);
    });
    _inFlightCancels[campaignId] = future;
    return future;
  }

  Future<void> _performCancelCampaign(int campaignId) async {
    final campaign = await _campaignRepo.findById(campaignId);
    if (campaign == null) {
      return;
    }

    if (campaign.status == CampaignStatus.completed ||
        campaign.status == CampaignStatus.cancelled) {
      if (_state.activeCampaignId == campaignId && _loopDone != null) {
        await _loopDone!.future;
      }
      return;
    }

    if (_state.activeCampaignId == campaignId && _loopDone != null) {
      _cancelRequested = true;
      await _sendLogRepo.cancelCampaignAtomically(campaignId);
      _interruptDelay();
      final inFlight = _inFlightSettled;
      if (inFlight != null && !inFlight.isCompleted) {
        inFlight.complete();
      }
      await _loopDone!.future;
      return;
    }

    await _sendLogRepo.cancelCampaignAtomically(campaignId);
    if (_loopDone == null) {
      try {
        await _bridge.stopForegroundService();
      } catch (_) {
        // Service may already be inactive.
      }
      final counts = await _sendLogRepo.getCampaignCounts(campaignId);
      _emitState(
        QueueEngineState(
          activeCampaignId: campaignId,
          status: CampaignStatus.cancelled,
          counts: counts,
        ),
      );
    }
  }

  /// Releases stream listeners and timers.
  Future<void> dispose() async {
    _disposed = true;
    _pauseRequested = true;
    _interruptDelay();
    for (final timer in _attemptTimeoutTimers.values) {
      timer.cancel();
    }
    _attemptTimeoutTimers.clear();
    if (_inFlightSettled != null && !_inFlightSettled!.isCompleted) {
      _inFlightSettled!.complete();
    }
    final activeLoop = _loopDone;
    if (activeLoop != null) {
      await activeLoop.future;
    }
    await _eventSub?.cancel();
    await _eventSerialChain;
    await _stateController.close();
  }

  Future<void> _runLoop(
    Campaign initialCampaign,
    Map<int, String> messageBodies,
    Completer<void> loopDone,
  ) async {
    final campaignId = initialCampaign.id!;
    var foregroundStarted = false;

    try {
      await _campaignRepo.updateStatus(campaignId, CampaignStatus.running);
      var counts = await _sendLogRepo.getCampaignCounts(campaignId);
      _emitState(
        QueueEngineState(
          activeCampaignId: campaignId,
          status: CampaignStatus.running,
          counts: counts,
        ),
      );

      try {
        await _permissionService.requestNotificationPermission();
      } catch (_) {
        // Notification prompt failure must not block campaign execution.
      }
      await _bridge.startForegroundService(
        title: initialCampaign.title,
        text: _formatNotification(counts),
        progress: _completedCount(counts),
        max: counts.total,
      );
      foregroundStarted = true;

      int? previousSegments;

      while (!_disposed && !_pauseRequested && !_cancelRequested) {
        final nextLog = await _sendLogRepo.findNextPending(campaignId);
        if (nextLog == null) {
          break;
        }

        if (previousSegments != null) {
          final waitMs = computeThrottleDelayMs(
            campaignDelayMs: initialCampaign.delayMs,
            previousSegments: previousSegments,
            minMsPerSegment: minMsPerSegment,
          );
          if (waitMs > 0) {
            await _cancellableDelay(Duration(milliseconds: waitMs));
          }
          if (_disposed || _pauseRequested || _cancelRequested) {
            break;
          }
        }

        final preCheck = await _runPreSendChecks(initialCampaign, nextLog);
        if (_disposed || _cancelRequested || _pauseRequested) {
          break;
        }
        if (!preCheck.canProceed) {
          await _pauseWithReason(
            campaignId: campaignId,
            reason: preCheck.pauseReason!,
            message: preCheck.pauseMessage!,
          );
          return;
        }

        final bodyTemplate = messageBodies[nextLog.messageId];
        if (bodyTemplate == null) {
          throw AppDatabaseException(
            'Missing message template ${nextLog.messageId} for campaign $campaignId.',
          );
        }
        final resolvedBody = SmsSegmentCounter.applyPlaceholders(
          bodyTemplate,
          name: nextLog.nameSnapshot,
        );
        final segments = math.max(
          1,
          SmsSegmentCounter.analyze(resolvedBody).segmentCount,
        );

        final targetSim = preCheck.selectedSim!;
        final dispatchedAt = _clock.now().millisecondsSinceEpoch;
        final attempt = await _sendLogRepo.claimPendingForSending(
          nextLog.id!,
          simSubscriptionId: targetSim.subscriptionId,
          simSlotIndex: targetSim.slotIndex,
          dispatchedAt: dispatchedAt,
        );
        if (attempt == null) {
          // Row was already claimed/cancelled concurrently; never send twice.
          continue;
        }

        await _dispatchAttemptAndWait(
          log: nextLog,
          attemptId: attempt.id!,
          resolvedBody: resolvedBody,
          subscriptionId: targetSim.subscriptionId,
          campaignTitle: initialCampaign.title,
        );
        if (_disposed || _cancelRequested) {
          break;
        }

        previousSegments = segments;
        counts = await _sendLogRepo.getCampaignCounts(campaignId);
        if (foregroundStarted && !_cancelRequested && !_disposed) {
          await _bridge.updateNotification(
            title: initialCampaign.title,
            text: _formatNotification(counts),
            progress: _completedCount(counts),
            max: counts.total,
          );
        }
      }

      counts = await _sendLogRepo.getCampaignCounts(campaignId);
      if (_cancelRequested) {
        await _sendLogRepo.cancelCampaignAtomically(campaignId);
        counts = await _sendLogRepo.getCampaignCounts(campaignId);
        _emitState(
          QueueEngineState(
            activeCampaignId: campaignId,
            status: CampaignStatus.cancelled,
            counts: counts,
          ),
        );
      } else if (_pauseRequested || _disposed) {
        await _campaignRepo.updateStatus(campaignId, CampaignStatus.paused);
        _emitState(
          QueueEngineState(
            activeCampaignId: campaignId,
            status: CampaignStatus.paused,
            counts: counts,
            pauseReason: QueuePauseReason.userPaused,
            pauseMessage: 'Campaign paused.',
          ),
        );
      } else {
        await _campaignRepo.updateStatus(campaignId, CampaignStatus.completed);
        _emitState(
          QueueEngineState(
            activeCampaignId: campaignId,
            status: CampaignStatus.completed,
            counts: counts,
          ),
        );
      }
    } finally {
      _interruptDelay();
      _waitingAttemptId = null;
      _inFlightSettled = null;
      _loopDone = null;

      if (foregroundStarted) {
        try {
          await _bridge.stopForegroundService();
        } catch (_) {
          // Do not mask primary loop completion or error.
        }
      }

      if (!loopDone.isCompleted) {
        loopDone.complete();
      }
    }
  }

  Future<_PreSendCheckResult> _runPreSendChecks(
    Campaign campaign,
    SendLog log,
  ) async {
    final perms = await _permissionService.checkPermissions();
    if (!perms.allGranted) {
      return const _PreSendCheckResult.pause(
        QueuePauseReason.permissionRevoked,
        'SEND_SMS or READ_PHONE_STATE permission was revoked. Grant permissions to resume.',
      );
    }

    final sims = await _bridge.getAvailableSims();
    if (sims.isEmpty) {
      return const _PreSendCheckResult.pause(
        QueuePauseReason.simUnavailable,
        'No active SIM cards detected. Insert or enable a SIM to resume.',
      );
    }

    final desiredSubId = log.simSubscriptionId ?? campaign.simSubscriptionId;
    SimInfo? matchedSim;
    if (desiredSubId != null) {
      for (final sim in sims) {
        if (sim.subscriptionId == desiredSubId) {
          matchedSim = sim;
          break;
        }
      }
    } else if (campaign.simMode == SimMode.single) {
      matchedSim = sims.first;
    }

    if (matchedSim == null) {
      return const _PreSendCheckResult.pause(
        QueuePauseReason.simUnavailable,
        'Selected SIM card is currently unavailable. Check SIM status or retry with another SIM.',
      );
    }

    final attemptsToday = await getAttemptsTodayCount();
    if (attemptsToday >= dailySendLimit) {
      return _PreSendCheckResult.pause(
        QueuePauseReason.dailyLimitReached,
        'Daily limit of $dailySendLimit SMS attempts reached for today. Resume tomorrow or cancel.',
      );
    }

    return _PreSendCheckResult.proceed(matchedSim);
  }

  Future<void> _dispatchAttemptAndWait({
    required SendLog log,
    required int attemptId,
    required String resolvedBody,
    required int subscriptionId,
    required String campaignTitle,
  }) async {
    final logId = log.id!;
    final settled = Completer<void>();
    _waitingAttemptId = attemptId;
    _inFlightSettled = settled;

    final counts = await _sendLogRepo.getCampaignCounts(log.campaignId);
    _emitState(
      QueueEngineState(
        activeCampaignId: log.campaignId,
        status: CampaignStatus.running,
        counts: counts,
        inFlightLogId: logId,
        inFlightAttemptId: attemptId,
      ),
    );

    _attemptTimeoutTimers[attemptId] = _clock.startTimer(sendTimeout, () {
      _onAttemptTimeout(logId: logId, attemptId: attemptId);
    });

    try {
      await _bridge.sendSms(
        logId: logId,
        attemptId: attemptId,
        phoneNumber: log.phoneSnapshot,
        message: resolvedBody,
        subscriptionId: subscriptionId,
      );
    } catch (_) {
      _attemptTimeoutTimers.remove(attemptId)?.cancel();
      await _enqueueSerialEvent(() async {
        await _sendLogRepo.applyNativeEvent(
          logId: logId,
          attemptId: attemptId,
          status: SmsEventStatus.failed,
          errorCode: SmsErrorCode.genericFailure,
          finishedAt: _clock.now().millisecondsSinceEpoch,
        );
      });
      if (!settled.isCompleted) {
        settled.complete();
      }
    }

    await settled.future;
    _waitingAttemptId = null;
    _inFlightSettled = null;
  }

  void _onAttemptTimeout({required int logId, required int attemptId}) {
    _attemptTimeoutTimers.remove(attemptId);
    _enqueueSerialEvent(() async {
      if (_disposed) {
        return;
      }
      await _sendLogRepo.markAttemptTimedOutIfPending(
        logId: logId,
        attemptId: attemptId,
        finishedAt: _clock.now().millisecondsSinceEpoch,
      );
      if (_waitingAttemptId == attemptId &&
          _inFlightSettled != null &&
          !_inFlightSettled!.isCompleted) {
        _inFlightSettled!.complete();
      }
      final activeId = _state.activeCampaignId;
      if (activeId != null) {
        final log = await _sendLogRepo.findById(logId);
        if (log != null && log.campaignId == activeId) {
          final updatedCounts = await _sendLogRepo.getCampaignCounts(activeId);
          _emitState(_state.copyWith(counts: updatedCounts));
        }
      }
    });
  }

  void _onNativeEvent(SmsDispatchEvent event) {
    _enqueueSerialEvent(() async {
      if (_disposed) {
        return;
      }
      _attemptTimeoutTimers.remove(event.attemptId)?.cancel();
      await _sendLogRepo.applyNativeEvent(
        logId: event.logId,
        attemptId: event.attemptId,
        status: event.status,
        errorCode: event.errorCode,
        finishedAt: _clock.now().millisecondsSinceEpoch,
      );

      if (_waitingAttemptId == event.attemptId &&
          _inFlightSettled != null &&
          !_inFlightSettled!.isCompleted) {
        _inFlightSettled!.complete();
      }

      final activeId = _state.activeCampaignId;
      if (activeId != null) {
        final log = await _sendLogRepo.findById(event.logId);
        if (log != null && log.campaignId == activeId) {
          final updatedCounts = await _sendLogRepo.getCampaignCounts(activeId);
          _emitState(_state.copyWith(counts: updatedCounts));
        }
      }
    });
  }

  Future<void> _enqueueSerialEvent(Future<void> Function() task) {
    final next = _eventSerialChain.then((_) => task());
    _eventSerialChain = next.catchError((_) {});
    return next;
  }

  Future<void> _pauseWithReason({
    required int campaignId,
    required QueuePauseReason reason,
    required String message,
  }) async {
    await _campaignRepo.updateStatus(campaignId, CampaignStatus.paused);
    final counts = await _sendLogRepo.getCampaignCounts(campaignId);
    _emitState(
      QueueEngineState(
        activeCampaignId: campaignId,
        status: CampaignStatus.paused,
        counts: counts,
        pauseReason: reason,
        pauseMessage: message,
      ),
    );
  }

  Future<void> _cancellableDelay(Duration duration) async {
    if (_disposed || _pauseRequested || _cancelRequested) {
      return;
    }
    final interrupt = Completer<void>();
    _delayInterrupt = interrupt;
    final clock = _clock;
    if (clock is CancellableDelayClock) {
      final timer = clock.startDelayTimer(duration, () {
        if (!interrupt.isCompleted) {
          interrupt.complete();
        }
      });
      _delayTimer = timer;
      await interrupt.future;
      timer.cancel();
      if (identical(_delayTimer, timer)) {
        _delayTimer = null;
      }
    } else {
      await Future.any([clock.delay(duration), interrupt.future]);
    }
    if (identical(_delayInterrupt, interrupt)) {
      _delayInterrupt = null;
    }
  }

  void _interruptDelay() {
    _delayTimer?.cancel();
    _delayTimer = null;
    final interrupt = _delayInterrupt;
    if (interrupt != null && !interrupt.isCompleted) {
      interrupt.complete();
    }
  }

  void _emitState(QueueEngineState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  void _ensureEventListener() {
    _eventSub ??= _bridge.events.listen(
      _onNativeEvent,
      onError: (Object _, StackTrace __) {},
    );
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('QueueEngine has been disposed.');
    }
  }

  /// Computes throttle interval `max(campaignDelayMs, minMsPerSegment * segments)`.
  static int computeThrottleDelayMs({
    required int campaignDelayMs,
    required int previousSegments,
    int minMsPerSegment = 2500,
  }) {
    final safeSegments = math.max(1, previousSegments);
    return math.max(campaignDelayMs, minMsPerSegment * safeSegments);
  }

  static int _completedCount(CampaignLogCounts counts) =>
      counts.successful + counts.failed;

  static String _formatNotification(CampaignLogCounts counts) =>
      'Sending SMS: ${_completedCount(counts)} / ${counts.total} — Failed: ${counts.failed}';
}

class _PreSendCheckResult {
  const _PreSendCheckResult._({
    required this.canProceed,
    this.selectedSim,
    this.pauseReason,
    this.pauseMessage,
  });

  const _PreSendCheckResult.proceed(SimInfo sim)
    : this._(canProceed: true, selectedSim: sim);

  const _PreSendCheckResult.pause(QueuePauseReason reason, String message)
    : this._(canProceed: false, pauseReason: reason, pauseMessage: message);

  final bool canProceed;
  final SimInfo? selectedSim;
  final QueuePauseReason? pauseReason;
  final String? pauseMessage;
}
