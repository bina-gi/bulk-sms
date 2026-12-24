import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/error_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_history_controller.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_screen.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:bulk_sms/features/campaigns/widgets/campaign_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Campaigns tab displaying query-computed history rows, report navigation,
/// and Full / Unsuccessful CSV export (`SPEC 3.7`).
class CampaignHistoryScreen extends ConsumerWidget {
  /// Creates a [CampaignHistoryScreen].
  const CampaignHistoryScreen({super.key});

  Future<void> _exportCampaign(
    BuildContext context,
    WidgetRef ref,
    CampaignHistoryItem item,
    CampaignCsvExportScope scope,
  ) async {
    final campaignId = item.campaign.id;
    if (campaignId == null) {
      return;
    }
    try {
      final outcome = await ref
          .read(campaignHistoryControllerProvider.notifier)
          .exportCsv(campaignId: campaignId, scope: scope);
      if (!context.mounted) {
        return;
      }
      if (outcome case CsvExportSaved(:final fileName, :final rowCount)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported $rowCount row(s) to $fileName.')),
        );
      }
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppException.from(error).message)));
    }
  }

  Future<void> _openReport(
    BuildContext context,
    WidgetRef ref,
    int campaignId,
  ) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CampaignReportScreen(campaignId: campaignId),
      ),
    );
    await ref.read(campaignHistoryControllerProvider.notifier).refresh();
  }

  Future<void> _confirmAndCancel(
    BuildContext context,
    WidgetRef ref,
    CampaignHistoryItem item,
  ) async {
    final campaignId = item.campaign.id;
    if (campaignId == null) {
      return;
    }
    final state = ref.read(campaignHistoryControllerProvider);
    if (state.cancellingCampaignIds.contains(campaignId)) {
      return;
    }
    final pendingCount = item.pendingCount;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Cancel campaign?',
      message:
          '$pendingCount pending message(s) will be marked cancelled and cannot be resumed. Any message already handed to Android cannot be recalled.',
      confirmLabel: 'Cancel Campaign',
      cancelLabel: 'Keep',
      isDestructive: true,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      await ref
          .read(campaignHistoryControllerProvider.notifier)
          .cancelCampaign(campaignId);
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppException.from(error).message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(campaignHistoryControllerProvider);
    final controller = ref.read(campaignHistoryControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Campaigns'),
        actions: [
          IconButton(
            tooltip: 'Refresh history',
            onPressed: state.isLoading ? null : controller.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Builder(
        builder: (context) {
          if (state.isLoading && state.items.isEmpty) {
            return const LoadingView(message: 'Loading campaign history...');
          }
          if (state.error != null && state.items.isEmpty) {
            return ErrorStateView(
              error: state.error!,
              onRetry: controller.refresh,
            );
          }
          if (state.items.isEmpty) {
            return const EmptyStateView(
              icon: Icons.campaign_outlined,
              title: 'No campaigns yet',
              subtitle:
                  'Campaign history and delivery reports will appear here.',
            );
          }

          return ListView.builder(
            itemCount: state.items.length,
            itemBuilder: (context, index) {
              final item = state.items[index];
              final campaign = item.campaign;
              final campaignId = campaign.id;
              return CampaignCard(
                item: item,
                isExporting: state.isExporting,
                isCancelling:
                    campaignId != null &&
                    state.cancellingCampaignIds.contains(campaignId),
                onTap: campaignId == null
                    ? null
                    : () => _openReport(context, ref, campaignId),
                onExport: (scope) => _exportCampaign(context, ref, item, scope),
                onCancel: campaignId == null
                    ? null
                    : () => _confirmAndCancel(context, ref, item),
              );
            },
          );
        },
      ),
    );
  }
}
