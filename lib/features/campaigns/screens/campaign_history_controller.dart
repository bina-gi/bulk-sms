import 'dart:async';

import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:bulk_sms/features/campaigns/services/queue_engine.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// State for `CampaignHistoryScreen`.
final class CampaignHistoryState {
  /// Creates a [CampaignHistoryState].
  const CampaignHistoryState({
    this.items = const [],
    this.isLoading = true,
    this.isExporting = false,
    this.cancellingCampaignIds = const {},
    this.error,
  });

  /// Campaign history rows ordered newest-first with aggregated log counts.
  final List<CampaignHistoryItem> items;

  /// True while fetching history items from SQLite.
  final bool isLoading;

  /// True while exporting a CSV report (blocks concurrent export taps).
  final bool isExporting;

  /// Campaign IDs currently being cancelled (blocks duplicate taps).
  final Set<int> cancellingCampaignIds;

  /// Last error encountered while loading or exporting.
  final AppException? error;

  /// Returns a copy with updated fields.
  CampaignHistoryState copyWith({
    List<CampaignHistoryItem>? items,
    bool? isLoading,
    bool? isExporting,
    Set<int>? cancellingCampaignIds,
    AppException? error,
    bool clearError = false,
  }) {
    return CampaignHistoryState(
      items: items ?? this.items,
      isLoading: isLoading ?? this.isLoading,
      isExporting: isExporting ?? this.isExporting,
      cancellingCampaignIds:
          cancellingCampaignIds ?? this.cancellingCampaignIds,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Controller for [CampaignHistoryScreen] loading query-aggregated history
/// summaries and coordinating CSV exports.
class CampaignHistoryController extends Notifier<CampaignHistoryState> {
  StreamSubscription<QueueEngineState>? _engineSub;

  @override
  CampaignHistoryState build() {
    final engine = ref.read(queueEngineProvider);
    _engineSub?.cancel();
    _engineSub = engine.stateStream.listen((_) {
      unawaited(refresh());
    });
    ref.onDispose(() {
      _engineSub?.cancel();
      _engineSub = null;
    });
    Future.microtask(refresh);
    return const CampaignHistoryState();
  }

  /// Reloads history items directly from SQLite `send_logs`.
  Future<void> refresh() async {
    try {
      final items = await ref
          .read(campaignRepositoryProvider)
          .getHistorySummaries();
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(items: items, isLoading: false, clearError: true);
    } catch (error, stackTrace) {
      if (!ref.mounted) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        error: AppException.from(error, stackTrace),
      );
    }
  }

  /// Exports [campaignId] CSV with [scope] via Android save dialog.
  Future<CsvExportOutcome> exportCsv({
    required int campaignId,
    required CampaignCsvExportScope scope,
  }) async {
    if (state.isExporting) {
      return const CsvExportCancelled();
    }
    state = state.copyWith(isExporting: true, clearError: true);
    try {
      final outcome = await ref
          .read(campaignCsvExporterProvider)
          .exportCampaign(campaignId: campaignId, scope: scope);
      return outcome;
    } catch (error, stackTrace) {
      if (ref.mounted) {
        state = state.copyWith(error: AppException.from(error, stackTrace));
      }
      rethrow;
    } finally {
      if (ref.mounted) {
        state = state.copyWith(isExporting: false);
      }
    }
  }

  /// Cancels an ongoing (`running` or `paused`) campaign via [QueueEngine].
  Future<void> cancelCampaign(int campaignId) async {
    if (state.cancellingCampaignIds.contains(campaignId)) {
      return;
    }
    state = state.copyWith(
      cancellingCampaignIds: Set<int>.unmodifiable({
        ...state.cancellingCampaignIds,
        campaignId,
      }),
      clearError: true,
    );
    try {
      await ref.read(queueEngineProvider).cancelCampaign(campaignId);
      await refresh();
    } catch (error, stackTrace) {
      if (ref.mounted) {
        state = state.copyWith(error: AppException.from(error, stackTrace));
      }
      rethrow;
    } finally {
      if (ref.mounted) {
        final next = Set<int>.of(state.cancellingCampaignIds)
          ..remove(campaignId);
        state = state.copyWith(
          cancellingCampaignIds: Set<int>.unmodifiable(next),
        );
      }
    }
  }
}

/// Riverpod provider for [CampaignHistoryController].
final campaignHistoryControllerProvider =
    NotifierProvider<CampaignHistoryController, CampaignHistoryState>(
      CampaignHistoryController.new,
    );
