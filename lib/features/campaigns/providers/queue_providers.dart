import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Injectable [QueueClock] provider (overridable in tests).
final queueClockProvider = Provider<QueueClock>(
  (ref) => const SystemQueueClock(),
);

/// Provides the singleton [QueueEngine] coordinating sequential SMS dispatch.
final queueEngineProvider = Provider<QueueEngine>((ref) {
  final engine = QueueEngine(
    campaignRepository: ref.watch(campaignRepositoryProvider),
    sendLogRepository: ref.watch(sendLogRepositoryProvider),
    sendAttemptRepository: ref.watch(sendAttemptRepositoryProvider),
    bridge: ref.watch(smsBridgeProvider),
    permissionService: ref.watch(smsPermissionServiceProvider),
    clock: ref.watch(queueClockProvider),
  );
  ref.onDispose(() {
    engine.dispose();
  });
  return engine;
});

/// Streams live [QueueEngineState] updates from [queueEngineProvider].
final queueEngineStateProvider = StreamProvider<QueueEngineState>((ref) {
  final engine = ref.watch(queueEngineProvider);
  return engine.stateStream;
});

/// Recovers interrupted campaigns on launch and lets the UI prompt Resume/Cancel.
class LaunchRecoveryNotifier extends AsyncNotifier<List<RecoveredCampaign>> {
  @override
  Future<List<RecoveredCampaign>> build() {
    return ref.read(queueEngineProvider).recoverOnLaunch();
  }

  /// Resumes a recovered [campaignId] and removes its prompt entry.
  Future<void> resumeRecovered(int campaignId) async {
    _removeCampaign(campaignId);
    await ref.read(queueEngineProvider).resumeCampaign(campaignId);
  }

  /// Cancels a recovered [campaignId] and removes its prompt entry.
  Future<void> cancelRecovered(int campaignId) async {
    _removeCampaign(campaignId);
    await ref.read(queueEngineProvider).cancelCampaign(campaignId);
  }

  /// Dismisses all remaining launch recovery prompts without starting or cancelling.
  void dismissAll() {
    state = const AsyncData([]);
  }

  void _removeCampaign(int campaignId) {
    final current = state.asData?.value ?? const [];
    state = AsyncData(
      current
          .where((item) => item.campaign.id != campaignId)
          .toList(growable: false),
    );
  }
}

/// Riverpod provider holding any campaigns recovered as `paused` on app launch.
final launchRecoveryProvider =
    AsyncNotifierProvider<LaunchRecoveryNotifier, List<RecoveredCampaign>>(
      LaunchRecoveryNotifier.new,
    );
