import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_controller.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Live campaign execution progress, playback controls, delivery tabs, and
/// manual retry screen (`SPEC 3.6`, `SPEC 7(5)`).
class CampaignReportScreen extends ConsumerStatefulWidget {
  /// Creates a [CampaignReportScreen].
  const CampaignReportScreen({super.key, required this.campaignId});

  /// ID of the campaign to observe and control.
  final int campaignId;

  @override
  ConsumerState<CampaignReportScreen> createState() =>
      _CampaignReportScreenState();
}

class _CampaignReportScreenState extends ConsumerState<CampaignReportScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) {
        ref
            .read(campaignReportControllerProvider.notifier)
            .initialize(widget.campaignId);
      }
    });
  }

  Future<void> _confirmAndCancel() async {
    final reportState = ref.read(campaignReportControllerProvider);
    if (reportState.isBusy) {
      return;
    }
    final pendingCount = reportState.counts.pending;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Cancel campaign?',
      message:
          '$pendingCount pending message(s) will be marked cancelled and cannot be resumed. Any message already handed to Android cannot be recalled.',
      confirmLabel: 'Cancel Campaign',
      cancelLabel: 'Keep',
      isDestructive: true,
    );
    if (confirmed && mounted) {
      await ref.read(campaignReportControllerProvider.notifier).cancel();
    }
  }

  Future<void> _openRetryDialog(
    CampaignReportState state,
    List<int> targetLogIds,
  ) async {
    if (targetLogIds.isEmpty || state.isBusy) {
      return;
    }

    final needsDuplicateAck = state.requiresDuplicateConfirmation(targetLogIds);
    SimInfo? chosenSim;
    var acknowledgedDuplicate = !needsDuplicateAck;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final colors = Theme.of(context).colorScheme;
          return AlertDialog(
            title: Text('Retry ${targetLogIds.length} Failed SMS'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Remaining daily allowance: ${state.remainingDailyAllowance} / ${state.dailyLimit}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (state.availableSims.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<int?>(
                      value: chosenSim?.subscriptionId,
                      decoration: const InputDecoration(
                        labelText: 'SIM Card for Retry',
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        const DropdownMenuItem<int?>(
                          value: null,
                          child: Text('Keep original SIM'),
                        ),
                        for (final sim in state.availableSims)
                          DropdownMenuItem<int?>(
                            value: sim.subscriptionId,
                            child: Text(sim.label),
                          ),
                      ],
                      onChanged: (subId) {
                        setDialogState(() {
                          chosenSim = subId == null
                              ? null
                              : state.availableSims.firstWhere(
                                  (s) => s.subscriptionId == subId,
                                );
                        });
                      },
                    ),
                  ],
                  if (needsDuplicateAck) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colors.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        'Warning: Selection contains TIMEOUT or INTERRUPTED messages. The carrier may have delivered them already, so retrying may deliver the message twice.',
                        style: TextStyle(color: colors.onErrorContainer),
                      ),
                    ),
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: acknowledgedDuplicate,
                      onChanged: (checked) {
                        setDialogState(() {
                          acknowledgedDuplicate = checked ?? false;
                        });
                      },
                      title: const Text(
                        'I confirm the recipient may receive this message twice',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Back'),
              ),
              FilledButton(
                onPressed: acknowledgedDuplicate
                    ? () => Navigator.of(dialogContext).pop(true)
                    : null,
                child: const Text('Retry Now'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true && mounted) {
      await ref
          .read(campaignReportControllerProvider.notifier)
          .retryLogs(
            logIds: targetLogIds,
            switchToSim: chosenSim,
            confirmedDuplicateRisk: acknowledgedDuplicate,
          );
    }
  }

  Future<void> _exportCsv(CampaignCsvExportScope scope) async {
    try {
      final outcome = await ref
          .read(campaignCsvExporterProvider)
          .exportCampaign(campaignId: widget.campaignId, scope: scope);
      if (!mounted) {
        return;
      }
      if (outcome case CsvExportSaved(:final fileName, :final rowCount)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Exported $rowCount row(s) to $fileName.')),
        );
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(AppException.from(error).message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(campaignReportControllerProvider);
    final controller = ref.read(campaignReportControllerProvider.notifier);
    final campaign = state.campaign;

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(campaign?.title ?? 'Campaign Report'),
          actions: [
            if (campaign != null)
              PopupMenuButton<CampaignCsvExportScope>(
                tooltip: 'Export CSV',
                onSelected: _exportCsv,
                itemBuilder: (context) => [
                  const PopupMenuItem(
                    value: CampaignCsvExportScope.full,
                    child: Text('Export Full CSV'),
                  ),
                  if (state.failedLogs.isNotEmpty)
                    const PopupMenuItem(
                      value: CampaignCsvExportScope.unsuccessful,
                      child: Text('Export Unsuccessful CSV'),
                    ),
                ],
              ),
          ],
        ),
        body: state.isLoading && campaign == null
            ? const LoadingView(message: 'Loading campaign report...')
            : campaign == null
            ? const EmptyStateView(
                icon: Icons.campaign_outlined,
                title: 'Campaign not found',
                subtitle: 'This campaign record could not be loaded.',
              )
            : Column(
                children: [
                  _ProgressHeaderCard(
                    state: state,
                    campaign: campaign,
                    onPause: controller.pause,
                    onResume: controller.resume,
                    onCancel: _confirmAndCancel,
                  ),
                  if (state.errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          state.errorMessage!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    ),
                  TabBar(
                    tabs: [
                      Tab(text: 'Successful (${state.successfulLogs.length})'),
                      Tab(text: 'Unsuccessful (${state.failedLogs.length})'),
                      Tab(text: 'Pending (${state.pendingLogs.length})'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _SuccessfulLogsTab(logs: state.successfulLogs),
                        _UnsuccessfulLogsTab(
                          state: state,
                          onToggleSelection: controller.toggleFailedSelection,
                          onSelectAll: controller.selectAllFailed,
                          onClearSelection: controller.clearFailedSelection,
                          onRetryAll: () => _openRetryDialog(
                            state,
                            state.failedLogs.map((l) => l.id!).toList(),
                          ),
                          onRetrySelected: () => _openRetryDialog(
                            state,
                            state.selectedFailedIds.toList(),
                          ),
                        ),
                        _PendingLogsTab(logs: state.pendingLogs),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _ProgressHeaderCard extends StatelessWidget {
  const _ProgressHeaderCard({
    required this.state,
    required this.campaign,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
  });

  final CampaignReportState state;
  final Campaign campaign;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final counts = state.counts;
    final completed = counts.successful + counts.failed;
    final progress = counts.total > 0 ? completed / counts.total : 0.0;
    final isRunning = campaign.status == CampaignStatus.running;
    final isPaused = campaign.status == CampaignStatus.paused;
    final isDraft = campaign.status == CampaignStatus.draft;
    final canCancel = isRunning || isPaused;

    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(campaign.status.dbValue.toUpperCase()),
                ),
                const SizedBox(width: 8),
                if (campaign.simLabel.isNotEmpty)
                  Flexible(
                    child: Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.sim_card_outlined, size: 16),
                      label: Text(
                        campaign.simLabel,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 10),
            Text(
              'Sent: ${counts.successful} • Failed: ${counts.failed} • Pending: ${counts.pending}'
              '${counts.cancelled > 0 ? ' • Cancelled: ${counts.cancelled}' : ''}'
              ' (${counts.total} total)',
            ),
            if (state.pauseMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                state.pauseMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (isRunning || isPaused || isDraft) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: [
                  if (isRunning)
                    FilledButton.tonal(
                      onPressed: state.isBusy ? null : onPause,
                      child: const Text('Pause'),
                    ),
                  if ((isPaused || isDraft) && counts.pending > 0)
                    FilledButton(
                      onPressed: state.isBusy ? null : onResume,
                      child: const Text('Resume'),
                    ),
                  if (canCancel)
                    TextButton(
                      onPressed: state.isBusy ? null : onCancel,
                      child: const Text('Cancel'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SuccessfulLogsTab extends StatelessWidget {
  const _SuccessfulLogsTab({required this.logs});

  final List<SendLog> logs;

  @override
  Widget build(BuildContext context) {
    if (logs.isEmpty) {
      return const EmptyStateView(
        icon: Icons.check_circle_outline,
        title: 'No successful deliveries yet',
        subtitle: 'Sent and delivered messages will appear here.',
      );
    }

    return ListView.builder(
      itemCount: logs.length,
      itemBuilder: (context, index) {
        final log = logs[index];
        final title = log.nameSnapshot.isNotEmpty
            ? '${log.nameSnapshot} (${log.phoneSnapshot})'
            : log.phoneSnapshot;
        final statusLabel = log.status == SendLogStatus.delivered
            ? 'Delivered'
            : 'Sent';
        final simPart = log.simSlotIndex != null
            ? 'SIM ${log.simSlotIndex! + 1}'
            : 'SIM';
        final timePart = _formatTimestamp(log.sentAt);
        return ListTile(
          leading: Icon(
            log.status == SendLogStatus.delivered
                ? Icons.done_all
                : Icons.check,
            color: Theme.of(context).colorScheme.primary,
          ),
          title: Text(title),
          subtitle: Text(
            [statusLabel, simPart, if (timePart != null) timePart].join(' • '),
          ),
        );
      },
    );
  }
}

class _UnsuccessfulLogsTab extends StatelessWidget {
  const _UnsuccessfulLogsTab({
    required this.state,
    required this.onToggleSelection,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onRetryAll,
    required this.onRetrySelected,
  });

  final CampaignReportState state;
  final ValueChanged<int> onToggleSelection;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final VoidCallback onRetryAll;
  final VoidCallback onRetrySelected;

  @override
  Widget build(BuildContext context) {
    final logs = state.failedLogs;
    if (logs.isEmpty) {
      return const EmptyStateView(
        icon: Icons.error_outline,
        title: 'No unsuccessful messages',
        subtitle: 'Failed dispatches and carrier errors will appear here.',
      );
    }

    final isRunning = state.campaign?.status == CampaignStatus.running;
    final disableRetry = state.isBusy || isRunning;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: disableRetry ? null : onRetryAll,
                icon: const Icon(Icons.refresh),
                label: Text('Retry All Failed (${logs.length})'),
              ),
              if (state.selectedFailedIds.isNotEmpty)
                FilledButton.tonal(
                  onPressed: disableRetry ? null : onRetrySelected,
                  child: Text(
                    'Retry Selected (${state.selectedFailedIds.length})',
                  ),
                ),
              if (state.selectedFailedIds.length < logs.length)
                TextButton(
                  onPressed: state.isBusy ? null : onSelectAll,
                  child: const Text('Select All'),
                )
              else
                TextButton(
                  onPressed: state.isBusy ? null : onClearSelection,
                  child: const Text('Clear Selection'),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            itemCount: logs.length,
            itemBuilder: (context, index) {
              final log = logs[index];
              final isSelected = state.selectedFailedIds.contains(log.id);
              final title = log.nameSnapshot.isNotEmpty
                  ? '${log.nameSnapshot} (${log.phoneSnapshot})'
                  : log.phoneSnapshot;
              return CheckboxListTile(
                value: isSelected,
                onChanged: state.isBusy
                    ? null
                    : (_) => onToggleSelection(log.id!),
                title: Text(title),
                subtitle: Text(describeSmsErrorCode(log.errorCode)),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _PendingLogsTab extends StatelessWidget {
  const _PendingLogsTab({required this.logs});

  final List<SendLog> logs;

  @override
  Widget build(BuildContext context) {
    if (logs.isEmpty) {
      return const EmptyStateView(
        icon: Icons.hourglass_empty,
        title: 'No pending messages',
        subtitle: 'All queued messages have finished processing.',
      );
    }

    return ListView.builder(
      itemCount: logs.length,
      itemBuilder: (context, index) {
        final log = logs[index];
        final title = log.nameSnapshot.isNotEmpty
            ? '${log.nameSnapshot} (${log.phoneSnapshot})'
            : log.phoneSnapshot;
        final stateLabel = log.status == SendLogStatus.sending
            ? 'Sending...'
            : 'Queued';
        final simPart = log.simSlotIndex != null
            ? 'SIM ${log.simSlotIndex! + 1}'
            : 'SIM';
        return ListTile(
          leading: Icon(
            log.status == SendLogStatus.sending
                ? Icons.send_outlined
                : Icons.schedule,
          ),
          title: Text(title),
          subtitle: Text('$stateLabel • $simPart'),
        );
      },
    );
  }
}

String? _formatTimestamp(int? epochMs) {
  if (epochMs == null) {
    return null;
  }
  final local = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}
