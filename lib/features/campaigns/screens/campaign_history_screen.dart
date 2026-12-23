import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/error_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_history_controller.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_screen.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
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
              final simPart = campaign.simLabel.isNotEmpty
                  ? campaign.simLabel
                  : campaign.simMode.dbValue;
              return Card(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: ListTile(
                  onTap: campaign.id == null
                      ? null
                      : () => _openReport(context, ref, campaign.id!),
                  title: Text(
                    campaign.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 2),
                      Text(
                        '${_formatDateTime(campaign.createdAt)} • $simPart • ${campaign.status.dbValue.toUpperCase()}',
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Total: ${item.totalCount} • Successful: ${item.successfulCount} • Unsuccessful: ${item.unsuccessfulCount}',
                      ),
                    ],
                  ),
                  isThreeLine: true,
                  trailing: PopupMenuButton<CampaignCsvExportScope>(
                    tooltip: 'Export CSV',
                    enabled: !state.isExporting,
                    onSelected: (scope) =>
                        _exportCampaign(context, ref, item, scope),
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: CampaignCsvExportScope.full,
                        child: Text('Export Full CSV'),
                      ),
                      if (item.unsuccessfulCount > 0)
                        const PopupMenuItem(
                          value: CampaignCsvExportScope.unsuccessful,
                          child: Text('Export Unsuccessful CSV'),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

String _formatDateTime(int epochMs) {
  final local = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
