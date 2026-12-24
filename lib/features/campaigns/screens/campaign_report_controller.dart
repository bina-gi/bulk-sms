import 'dart:async';
import 'dart:math' as math;

import 'package:bulk_sms/core/constants/app_limits.dart';
import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Human-readable explanation for [SmsErrorCode] shown on the Unsuccessful tab.
String describeSmsErrorCode(SmsErrorCode? code) {
  return switch (code) {
    SmsErrorCode.genericFailure =>
      'Failed by carrier or device modem (GENERIC_FAILURE).',
    SmsErrorCode.noService => 'No cellular network service (NO_SERVICE).',
    SmsErrorCode.nullPdu => 'Invalid message PDU payload (NULL_PDU).',
    SmsErrorCode.radioOff =>
      'Cellular radio is off or Airplane mode is enabled (RADIO_OFF).',
    SmsErrorCode.timeout =>
      'Timed out after 30s waiting for carrier confirmation (TIMEOUT).',
    SmsErrorCode.interrupted =>
      'Interrupted before carrier confirmation completed (INTERRUPTED).',
    null => 'Unknown dispatch failure.',
  };
}

/// Whether retrying [errorCode] carries duplicate-delivery risk.
bool hasDuplicateDeliveryRisk(SmsErrorCode? errorCode) =>
    errorCode == SmsErrorCode.timeout || errorCode == SmsErrorCode.interrupted;

/// Immutable UI snapshot for `CampaignReportScreen`.
final class CampaignReportState {
  /// Creates a [CampaignReportState].
  const CampaignReportState({
    this.campaignId,
    this.campaign,
    this.messages = const [],
    this.counts = const CampaignLogCounts(),
    this.detailLogs = const [],
    this.activeFilter = CampaignLogFilter.all,
    this.searchQuery = '',
    this.successfulLogs = const [],
    this.failedLogs = const [],
    this.pendingLogs = const [],
    this.selectedFailedIds = const {},
    this.availableSims = const [],
    this.remainingDailyAllowance = kDailySmsLimit,
    this.dailyLimit = kDailySmsLimit,
    this.pauseReason,
    this.pauseMessage,
    this.isLoading = true,
    this.isBusy = false,
    this.errorMessage,
  });

  /// Target campaign ID.
  final int? campaignId;

  /// Latest persisted campaign metadata.
  final Campaign? campaign;

  /// Ordered message templates attached to [campaign].
  final List<CampaignMessage> messages;

  /// Aggregated status counts.
  final CampaignLogCounts counts;

  /// Filtered recipient rows with message order for the detail list.
  final List<CampaignLogDetail> detailLogs;

  /// Currently selected status filter chip.
  final CampaignLogFilter activeFilter;

  /// Active recipient name/number search filter.
  final String searchQuery;

  /// Rows with status `sent` or `delivered`.
  final List<SendLog> successfulLogs;

  /// Rows with status `failed`.
  final List<SendLog> failedLogs;

  /// Rows with status `pending` or `sending`.
  final List<SendLog> pendingLogs;

  /// Selected failed log IDs for selective manual retry.
  final Set<int> selectedFailedIds;

  /// Active SIMs available for optional SIM switching during retry.
  final List<SimInfo> availableSims;

  /// Remaining send attempts today (`dailyLimit - attemptsToday`).
  final int remainingDailyAllowance;

  /// Daily send cap ([kDailySmsLimit]).
  final int dailyLimit;

  /// Pause reason from `QueueEngine`, if applicable.
  final QueuePauseReason? pauseReason;

  /// Human-readable pause explanation from `QueueEngine`.
  final String? pauseMessage;

  /// Initial load indicator.
  final bool isLoading;

  /// True while a retry/pause/resume/cancel command is executing.
  final bool isBusy;

  /// Latest non-fatal error message.
  final String? errorMessage;

  /// Whether any log in [targetIds] (or all failed logs if empty) has
  /// `TIMEOUT` or `INTERRUPTED`.
  bool requiresDuplicateConfirmation(Iterable<int> targetIds) {
    final idSet = targetIds.toSet();
    for (final log in failedLogs) {
      if (idSet.contains(log.id) && hasDuplicateDeliveryRisk(log.errorCode)) {
        return true;
      }
    }
    return false;
  }

  /// Returns a copy with updated fields.
  CampaignReportState copyWith({
    int? campaignId,
    Campaign? campaign,
    List<CampaignMessage>? messages,
    CampaignLogCounts? counts,
    List<CampaignLogDetail>? detailLogs,
    CampaignLogFilter? activeFilter,
    String? searchQuery,
    List<SendLog>? successfulLogs,
    List<SendLog>? failedLogs,
    List<SendLog>? pendingLogs,
    Set<int>? selectedFailedIds,
    List<SimInfo>? availableSims,
    int? remainingDailyAllowance,
    int? dailyLimit,
    QueuePauseReason? pauseReason,
    bool clearPauseReason = false,
    String? pauseMessage,
    bool clearPauseMessage = false,
    bool? isLoading,
    bool? isBusy,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return CampaignReportState(
      campaignId: campaignId ?? this.campaignId,
      campaign: campaign ?? this.campaign,
      messages: messages ?? this.messages,
      counts: counts ?? this.counts,
      detailLogs: detailLogs ?? this.detailLogs,
      activeFilter: activeFilter ?? this.activeFilter,
      searchQuery: searchQuery ?? this.searchQuery,
      successfulLogs: successfulLogs ?? this.successfulLogs,
      failedLogs: failedLogs ?? this.failedLogs,
      pendingLogs: pendingLogs ?? this.pendingLogs,
      selectedFailedIds: selectedFailedIds ?? this.selectedFailedIds,
      availableSims: availableSims ?? this.availableSims,
      remainingDailyAllowance:
          remainingDailyAllowance ?? this.remainingDailyAllowance,
      dailyLimit: dailyLimit ?? this.dailyLimit,
      pauseReason: clearPauseReason ? null : (pauseReason ?? this.pauseReason),
      pauseMessage: clearPauseMessage
          ? null
          : (pauseMessage ?? this.pauseMessage),
      isLoading: isLoading ?? this.isLoading,
      isBusy: isBusy ?? this.isBusy,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Controller backing `CampaignReportScreen`, observing live [QueueEngine]
/// updates and delegating all playback & retry operations through [QueueEngine].
class CampaignReportController extends Notifier<CampaignReportState> {
  StreamSubscription<QueueEngineState>? _engineSub;
  bool _initialized = false;
  bool _refreshInFlight = false;
  bool _refreshQueued = false;

  @override
  CampaignReportState build() {
    ref.onDispose(() {
      _engineSub?.cancel();
      _engineSub = null;
    });
    return const CampaignReportState();
  }

  /// Binds this controller to [campaignId], loads persisted state, and listens
  /// for live updates from [QueueEngine].
  Future<void> initialize(int campaignId) async {
    if (_initialized && state.campaignId == campaignId) {
      await refresh();
      return;
    }
    _initialized = true;
    await _engineSub?.cancel();

    state = state.copyWith(
      campaignId: campaignId,
      isLoading: true,
      clearErrorMessage: true,
    );

    final engine = ref.read(queueEngineProvider);
    _engineSub = engine.stateStream.listen((engineState) {
      if (engineState.activeCampaignId == campaignId) {
        unawaited(_scheduleRefresh());
      }
    });

    await refresh();
  }

  /// Reloads campaign metadata, split log lists, active SIMs, and daily quota
  /// from SQLite and `QueueEngine`.
  Future<void> refresh() => _scheduleRefresh();

  Future<void> _scheduleRefresh() async {
    if (_refreshInFlight) {
      _refreshQueued = true;
      return;
    }
    _refreshInFlight = true;
    try {
      do {
        _refreshQueued = false;
        await _loadSnapshot();
      } while (_refreshQueued && ref.mounted);
    } finally {
      _refreshInFlight = false;
    }
  }

  Future<void> _loadSnapshot() async {
    final campaignId = state.campaignId;
    if (campaignId == null) {
      return;
    }

    try {
      final campaignRepo = ref.read(campaignRepositoryProvider);
      final sendLogRepo = ref.read(sendLogRepositoryProvider);
      final engine = ref.read(queueEngineProvider);

      final campaign = await campaignRepo.findById(campaignId);
      final messages = campaign == null
          ? const <CampaignMessage>[]
          : await campaignRepo.getMessages(campaignId);
      final allLogs = await sendLogRepo.findByCampaign(campaignId);
      final counts = await sendLogRepo.getCampaignCounts(campaignId);
      final detailLogs = await sendLogRepo.queryCampaignDetailLogs(
        campaignId: campaignId,
        filter: state.activeFilter,
        searchQuery: state.searchQuery,
      );
      final usedToday = await engine.getAttemptsTodayCount();
      final sims = await _loadAvailableSimsSafe();

      if (!ref.mounted) {
        return;
      }

      final successful = <SendLog>[];
      final failed = <SendLog>[];
      final pending = <SendLog>[];
      for (final log in allLogs) {
        switch (log.status) {
          case SendLogStatus.sent:
          case SendLogStatus.delivered:
            successful.add(log);
          case SendLogStatus.failed:
            failed.add(log);
          case SendLogStatus.pending:
          case SendLogStatus.sending:
            pending.add(log);
          case SendLogStatus.cancelled:
            break;
        }
      }

      final activeFailedIds = failed.map((l) => l.id!).toSet();
      final retainedSelection = state.selectedFailedIds.intersection(
        activeFailedIds,
      );

      final liveEngineState = engine.state;
      final matchesLive = liveEngineState.activeCampaignId == campaignId;

      state = state.copyWith(
        campaign: campaign,
        messages: messages,
        counts: counts,
        detailLogs: detailLogs,
        successfulLogs: successful,
        failedLogs: failed,
        pendingLogs: pending,
        selectedFailedIds: retainedSelection,
        availableSims: sims,
        dailyLimit: engine.dailySendLimit,
        remainingDailyAllowance: math.max(0, engine.dailySendLimit - usedToday),
        pauseReason: matchesLive ? liveEngineState.pauseReason : null,
        clearPauseReason: !matchesLive || liveEngineState.pauseReason == null,
        pauseMessage: matchesLive ? liveEngineState.pauseMessage : null,
        clearPauseMessage: !matchesLive || liveEngineState.pauseMessage == null,
        isLoading: false,
      );
    } catch (error) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        errorMessage: AppException.from(error).message,
      );
    }
  }

  /// Changes the active recipient [filter] and reloads matching detail rows.
  Future<void> setFilter(CampaignLogFilter filter) async {
    if (state.activeFilter == filter) {
      return;
    }
    state = state.copyWith(activeFilter: filter);
    await _reloadDetailLogs();
  }

  /// Updates the recipient [query] and reloads matching detail rows.
  Future<void> setSearchQuery(String query) async {
    if (state.searchQuery == query) {
      return;
    }
    state = state.copyWith(searchQuery: query);
    await _reloadDetailLogs();
  }

  Future<void> _reloadDetailLogs() async {
    final campaignId = state.campaignId;
    if (campaignId == null) {
      return;
    }
    final requestedFilter = state.activeFilter;
    final requestedQuery = state.searchQuery;
    try {
      final rows = await ref
          .read(sendLogRepositoryProvider)
          .queryCampaignDetailLogs(
            campaignId: campaignId,
            filter: requestedFilter,
            searchQuery: requestedQuery,
          );
      if (!ref.mounted ||
          state.activeFilter != requestedFilter ||
          state.searchQuery != requestedQuery) {
        return;
      }
      state = state.copyWith(detailLogs: rows);
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    }
  }

  /// Toggles checkbox selection for failed log [logId].
  void toggleFailedSelection(int logId) {
    final next = Set<int>.of(state.selectedFailedIds);
    if (!next.add(logId)) {
      next.remove(logId);
    }
    state = state.copyWith(selectedFailedIds: Set.unmodifiable(next));
  }

  /// Selects all failed logs.
  void selectAllFailed() {
    state = state.copyWith(
      selectedFailedIds: Set<int>.unmodifiable(
        state.failedLogs.map((l) => l.id!),
      ),
    );
  }

  /// Clears selected failed logs.
  void clearFailedSelection() {
    state = state.copyWith(selectedFailedIds: const {});
  }

  /// Pauses the active campaign after its in-flight SMS settles.
  Future<void> pause() async {
    if (state.isBusy) {
      return;
    }
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      await ref.read(queueEngineProvider).pause();
      await refresh();
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  /// Resumes a paused campaign via [QueueEngine].
  Future<void> resume() async {
    final campaignId = state.campaignId;
    if (campaignId == null || state.isBusy) {
      return;
    }
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      await ref.read(queueEngineProvider).resumeCampaign(campaignId);
      await refresh();
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  /// Cancels remaining pending items in the campaign via [QueueEngine].
  Future<void> cancel() async {
    final campaignId = state.campaignId;
    if (campaignId == null || state.isBusy) {
      return;
    }
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      await ref.read(queueEngineProvider).cancelCampaign(campaignId);
      await refresh();
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  /// Loads active/archived recipient counts for resending this finished
  /// campaign (`SPEC`/`feat(campaigns): add resend`).
  Future<CampaignResendSummary?> prepareResendSummary() async {
    final campaignId = state.campaignId;
    if (campaignId == null) {
      return null;
    }
    try {
      return await ref
          .read(campaignRepositoryProvider)
          .getResendSummary(campaignId);
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
      return null;
    }
  }

  /// Retries failed [logIds] through [QueueEngine] with optional SIM switch.
  ///
  /// Requires [confirmedDuplicateRisk] == `true` if any target log failed due
  /// to `TIMEOUT` or `INTERRUPTED`.
  Future<bool> retryLogs({
    required List<int> logIds,
    SimInfo? switchToSim,
    bool confirmedDuplicateRisk = false,
  }) async {
    final campaignId = state.campaignId;
    if (campaignId == null || state.isBusy) {
      return false;
    }
    if (logIds.isEmpty) {
      state = state.copyWith(
        errorMessage: 'Select at least one failed message to retry.',
      );
      return false;
    }
    if (state.requiresDuplicateConfirmation(logIds) &&
        !confirmedDuplicateRisk) {
      state = state.copyWith(
        errorMessage:
            'Confirm that TIMEOUT or INTERRUPTED recipients may receive a duplicate SMS.',
      );
      return false;
    }

    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      await ref
          .read(queueEngineProvider)
          .retryFailedLogs(
            campaignId: campaignId,
            logIds: logIds,
            overrideSubscriptionId: switchToSim?.subscriptionId,
            overrideSlotIndex: switchToSim?.slotIndex,
          );
      if (!ref.mounted) {
        return true;
      }
      state = state.copyWith(selectedFailedIds: const {});
      await refresh();
      return true;
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(errorMessage: AppException.from(error).message);
      }
      return false;
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isBusy: false);
      }
    }
  }

  Future<List<SimInfo>> _loadAvailableSimsSafe() async {
    try {
      final perms = await ref
          .read(smsPermissionServiceProvider)
          .checkPermissions();
      if (!perms.phoneStateGranted) {
        return const [];
      }
      return await ref.read(smsBridgeProvider).getAvailableSims();
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    } catch (_) {
      return const [];
    }
  }
}

/// Riverpod provider for [CampaignReportController].
final campaignReportControllerProvider =
    NotifierProvider.autoDispose<CampaignReportController, CampaignReportState>(
      CampaignReportController.new,
    );
