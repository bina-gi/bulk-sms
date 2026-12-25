import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_controller.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:bulk_sms/features/campaigns/widgets/status_badge.dart';
import 'package:bulk_sms/features/composer/controllers/compose_campaign_controller.dart';
import 'package:bulk_sms/features/composer/screens/compose_campaign_screen.dart';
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
  final TextEditingController _searchController = TextEditingController();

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

  @override
  void didUpdateWidget(covariant CampaignReportScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.campaignId != widget.campaignId) {
      Future.microtask(() {
        if (mounted) {
          ref
              .read(campaignReportControllerProvider.notifier)
              .initialize(widget.campaignId);
        }
      });
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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
                      initialValue: chosenSim?.subscriptionId,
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

  Future<void> _openResendDialog(CampaignReportState state) async {
    if (state.isBusy) {
      return;
    }
    final summary = await ref
        .read(campaignReportControllerProvider.notifier)
        .prepareResendSummary();
    if (!mounted || summary == null) {
      return;
    }

    var selectedScope = CampaignResendScope.allRecipients;

    final chosenScope = await showDialog<CampaignResendScope>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final colors = Theme.of(context).colorScheme;
          final activeCount = summary.activeIdsFor(selectedScope).length;
          final excludedCount = summary.excludedArchivedFor(selectedScope);
          return AlertDialog(
            title: const Text('Resend Campaign'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Remaining daily allowance: ${state.remainingDailyAllowance} / ${state.dailyLimit}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  RadioListTile<CampaignResendScope>(
                    contentPadding: EdgeInsets.zero,
                    value: CampaignResendScope.allRecipients,
                    groupValue: selectedScope,
                    onChanged: (value) {
                      if (value != null) {
                        setDialogState(() => selectedScope = value);
                      }
                    },
                    title: Text(
                      'All recipients (${summary.allActiveContactIds.length})',
                    ),
                    subtitle: summary.allExcludedArchivedCount > 0
                        ? Text(
                            '${summary.allExcludedArchivedCount} archived excluded',
                          )
                        : null,
                  ),
                  RadioListTile<CampaignResendScope>(
                    contentPadding: EdgeInsets.zero,
                    value: CampaignResendScope.unsuccessfulOrCancelled,
                    groupValue: selectedScope,
                    onChanged: (value) {
                      if (value != null) {
                        setDialogState(() => selectedScope = value);
                      }
                    },
                    title: Text(
                      'Unsuccessful or cancelled (${summary.unsuccessfulActiveContactIds.length})',
                    ),
                    subtitle: summary.unsuccessfulExcludedArchivedCount > 0
                        ? Text(
                            '${summary.unsuccessfulExcludedArchivedCount} archived excluded',
                          )
                        : null,
                  ),
                  if (excludedCount > 0) ...[
                    const SizedBox(height: 6),
                    Text(
                      '$excludedCount archived contact(s) excluded.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'Warning: Recipients may receive these messages again. This creates a new campaign and leaves the original unchanged.',
                      style: TextStyle(color: colors.onSecondaryContainer),
                    ),
                  ),
                  if (activeCount == 0) ...[
                    const SizedBox(height: 8),
                    Text(
                      'No active recipients available for this option.',
                      style: TextStyle(color: colors.error),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Back'),
              ),
              FilledButton(
                onPressed: activeCount > 0
                    ? () => Navigator.of(dialogContext).pop(selectedScope)
                    : null,
                child: const Text('Open Composer'),
              ),
            ],
          );
        },
      ),
    );

    if (chosenScope == null || !mounted) {
      return;
    }

    final source = summary.sourceCampaign;
    final activeIds = summary.activeIdsFor(chosenScope);
    final excluded = summary.excludedArchivedFor(chosenScope);
    final prefill = ComposePrefill(
      title: source.title,
      messageBodies: summary.messageBodies,
      simMode: source.simMode,
      simSubscriptionId: source.simSubscriptionId,
      delaySeconds: (source.delayMs / 1000).round().clamp(1, 30),
      excludedArchivedCount: excluded,
      isResend: true,
    );

    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ComposeCampaignScreen(
          selectedContactIds: activeIds,
          prefill: prefill,
        ),
      ),
    );
    if (mounted) {
      await ref.read(campaignReportControllerProvider.notifier).refresh();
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

    return Scaffold(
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
          : CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: _DetailHeaderCard(
                    state: state,
                    campaign: campaign,
                    onPause: controller.pause,
                    onResume: controller.resume,
                    onCancel: _confirmAndCancel,
                    onResend: () => _openResendDialog(state),
                  ),
                ),
                if (state.errorMessage != null)
                  SliverToBoxAdapter(
                    child: Padding(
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
                  ),
                if (state.messages.isNotEmpty)
                  SliverToBoxAdapter(
                    child: _MessagesCard(messages: state.messages),
                  ),
                SliverToBoxAdapter(
                  child: _RecipientFilterBar(
                    state: state,
                    searchController: _searchController,
                    onSearchChanged: controller.setSearchQuery,
                    onFilterSelected: controller.setFilter,
                  ),
                ),
                if (state.failedLogs.isNotEmpty &&
                    (state.activeFilter == CampaignLogFilter.all ||
                        state.activeFilter == CampaignLogFilter.unsuccessful))
                  SliverToBoxAdapter(
                    child: _RetryActionsBar(
                      state: state,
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
                  ),
                const SliverToBoxAdapter(child: Divider(height: 1)),
                if (state.detailLogs.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _EmptyFilterResult(
                      filter: state.activeFilter,
                      hasSearch: state.searchQuery.trim().isNotEmpty,
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: state.detailLogs.length,
                    itemBuilder: (context, index) {
                      final detail = state.detailLogs[index];
                      final log = detail.log;
                      return _RecipientLogTile(
                        detail: detail,
                        isSelected:
                            log.id != null &&
                            state.selectedFailedIds.contains(log.id),
                        isBusy: state.isBusy,
                        onToggleSelection: log.id == null
                            ? null
                            : () => controller.toggleFailedSelection(log.id!),
                      );
                    },
                  ),
              ],
            ),
    );
  }
}

class _DetailHeaderCard extends StatelessWidget {
  const _DetailHeaderCard({
    required this.state,
    required this.campaign,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onResend,
  });

  final CampaignReportState state;
  final Campaign campaign;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onResend;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final counts = state.counts;
    final pendingAndSending = counts.pending + counts.sending;
    final completed = counts.successful + counts.failed;
    final progress = counts.total > 0 ? completed / counts.total : 0.0;
    final isRunning = campaign.status == CampaignStatus.running;
    final isPaused = campaign.status == CampaignStatus.paused;
    final isDraft = campaign.status == CampaignStatus.draft;
    final canCancel = isRunning || isPaused;
    final canResend =
        campaign.status == CampaignStatus.completed ||
        campaign.status == CampaignStatus.cancelled;

    final simModeLabel = campaign.simMode == SimMode.alternate
        ? 'Alternate SIMs'
        : 'Single SIM';
    final simText = campaign.simLabel.isNotEmpty
        ? '$simModeLabel (${campaign.simLabel})'
        : simModeLabel;
    final delayText = _formatDelay(campaign.delayMs);
    final createdText = _formatDateTime(campaign.createdAt);

    final totalColor = isDark
        ? const Color(0xFF64B5F6)
        : const Color(0xFF1565C0);
    final okColor = isDark ? const Color(0xFF81C784) : const Color(0xFF2E7D32);
    final failColor = isDark
        ? const Color(0xFFEF9A9A)
        : const Color(0xFFC62828);
    final baseCountStyle =
        theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600) ??
        const TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
    final separatorStyle = baseCountStyle.copyWith(
      color: colors.onSurfaceVariant,
      fontWeight: FontWeight.w500,
    );

    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    campaign.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                StatusBadge.fromCampaignStatus(campaign.status),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '$createdText · $simText · $delayText delay',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                container: true,
                label:
                    'Total ${counts.total}, '
                    'Successful ${counts.successful}, '
                    'Failed ${counts.failed}',
                excludeSemantics: true,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: 'Tot ${counts.total}',
                          style: baseCountStyle.copyWith(color: totalColor),
                        ),
                        TextSpan(text: ' · ', style: separatorStyle),
                        TextSpan(
                          text: 'OK ${counts.successful}',
                          style: baseCountStyle.copyWith(color: okColor),
                        ),
                        TextSpan(text: ' · ', style: separatorStyle),
                        TextSpan(
                          text: 'Fail ${counts.failed}',
                          style: baseCountStyle.copyWith(color: failColor),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    softWrap: false,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Pending: $pendingAndSending · Cancelled: ${counts.cancelled}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (state.pauseMessage != null) ...[
              const SizedBox(height: 8),
              Text(state.pauseMessage!, style: TextStyle(color: colors.error)),
            ],
            if (isRunning || isPaused || isDraft || canResend) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (isRunning)
                    FilledButton.tonal(
                      onPressed: state.isBusy ? null : onPause,
                      child: const Text('Pause'),
                    ),
                  if ((isPaused || isDraft) && pendingAndSending > 0)
                    FilledButton(
                      onPressed: state.isBusy ? null : onResume,
                      child: const Text('Resume'),
                    ),
                  if (canCancel)
                    TextButton(
                      onPressed: state.isBusy ? null : onCancel,
                      child: const Text('Cancel'),
                    ),
                  if (canResend)
                    FilledButton.icon(
                      onPressed: state.isBusy ? null : onResend,
                      icon: const Icon(Icons.replay),
                      label: const Text('Resend'),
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

class _MessagesCard extends StatelessWidget {
  const _MessagesCard({required this.messages});

  final List<CampaignMessage> messages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Messages (${messages.length})',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < messages.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colors.secondaryContainer,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '#${messages[i].sequenceOrder}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSecondaryContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      messages[i].body,
                      style: theme.textTheme.bodyMedium,
                    ),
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

class _RecipientFilterBar extends StatelessWidget {
  const _RecipientFilterBar({
    required this.state,
    required this.searchController,
    required this.onSearchChanged,
    required this.onFilterSelected,
  });

  final CampaignReportState state;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final ValueChanged<CampaignLogFilter> onFilterSelected;

  int _countForFilter(CampaignLogFilter filter) {
    final counts = state.counts;
    return switch (filter) {
      CampaignLogFilter.all => counts.total,
      CampaignLogFilter.successful => counts.successful,
      CampaignLogFilter.unsuccessful => counts.failed,
      CampaignLogFilter.pending => counts.pending + counts.sending,
      CampaignLogFilter.cancelled => counts.cancelled,
    };
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: searchController,
            onChanged: onSearchChanged,
            decoration: InputDecoration(
              hintText: 'Search recipients by name or number...',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              suffixIcon: state.searchQuery.isNotEmpty
                  ? IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        searchController.clear();
                        onSearchChanged('');
                      },
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final filter in CampaignLogFilter.values) ...[
                  ChoiceChip(
                    label: Text('${filter.label} (${_countForFilter(filter)})'),
                    selected: state.activeFilter == filter,
                    onSelected: (_) => onFilterSelected(filter),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RetryActionsBar extends StatelessWidget {
  const _RetryActionsBar({
    required this.state,
    required this.onSelectAll,
    required this.onClearSelection,
    required this.onRetryAll,
    required this.onRetrySelected,
  });

  final CampaignReportState state;
  final VoidCallback onSelectAll;
  final VoidCallback onClearSelection;
  final VoidCallback onRetryAll;
  final VoidCallback onRetrySelected;

  @override
  Widget build(BuildContext context) {
    final isRunning = state.campaign?.status == CampaignStatus.running;
    final disableRetry = state.isBusy || isRunning;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton.icon(
            onPressed: disableRetry ? null : onRetryAll,
            icon: const Icon(Icons.refresh),
            label: Text('Retry All Failed (${state.failedLogs.length})'),
          ),
          if (state.selectedFailedIds.isNotEmpty)
            FilledButton.tonal(
              onPressed: disableRetry ? null : onRetrySelected,
              child: Text('Retry Selected (${state.selectedFailedIds.length})'),
            ),
          if (state.selectedFailedIds.length < state.failedLogs.length)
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
    );
  }
}

class _RecipientLogTile extends StatelessWidget {
  const _RecipientLogTile({
    required this.detail,
    required this.isSelected,
    required this.isBusy,
    required this.onToggleSelection,
  });

  final CampaignLogDetail detail;
  final bool isSelected;
  final bool isBusy;
  final VoidCallback? onToggleSelection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final log = detail.log;
    final hasName = log.nameSnapshot.isNotEmpty;
    final title = hasName
        ? '${log.nameSnapshot} (${log.phoneSnapshot})'
        : log.phoneSnapshot;
    final statusLabel = _statusLabel(log.status);
    final simLabel = log.simSlotIndex != null
        ? 'SIM ${log.simSlotIndex! + 1}'
        : 'SIM -';
    final timeLabel = _formatTimestamp(log.sentAt) ?? '—';

    final (icon, iconColor) = switch (log.status) {
      SendLogStatus.delivered => (Icons.done_all, colors.primary),
      SendLogStatus.sent => (Icons.check, colors.primary),
      SendLogStatus.failed => (Icons.error_outline, colors.error),
      SendLogStatus.sending => (Icons.send_outlined, colors.secondary),
      SendLogStatus.pending => (Icons.schedule, colors.onSurfaceVariant),
      SendLogStatus.cancelled => (
        Icons.cancel_outlined,
        colors.onSurfaceVariant,
      ),
    };

    return ListTile(
      leading: Icon(icon, color: iconColor),
      title: Text(title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Msg #${detail.messageOrder} · $statusLabel · $simLabel · $timeLabel',
          ),
          if (log.status == SendLogStatus.failed)
            Text(
              describeSmsErrorCode(log.errorCode),
              style: TextStyle(color: colors.error),
            ),
        ],
      ),
      trailing: log.status == SendLogStatus.failed
          ? Checkbox(
              value: isSelected,
              onChanged: isBusy ? null : (_) => onToggleSelection?.call(),
            )
          : null,
      onTap: log.status == SendLogStatus.failed && !isBusy
          ? onToggleSelection
          : null,
    );
  }
}

class _EmptyFilterResult extends StatelessWidget {
  const _EmptyFilterResult({required this.filter, required this.hasSearch});

  final CampaignLogFilter filter;
  final bool hasSearch;

  @override
  Widget build(BuildContext context) {
    if (hasSearch) {
      return const EmptyStateView(
        icon: Icons.search_off,
        title: 'No matching recipients',
        subtitle: 'Try another name, number, or filter.',
      );
    }
    return switch (filter) {
      CampaignLogFilter.all => const EmptyStateView(
        icon: Icons.people_outline,
        title: 'No recipients',
        subtitle: 'No recipient logs exist for this campaign.',
      ),
      CampaignLogFilter.successful => const EmptyStateView(
        icon: Icons.check_circle_outline,
        title: 'No successful deliveries yet',
        subtitle: 'Sent and delivered messages will appear here.',
      ),
      CampaignLogFilter.unsuccessful => const EmptyStateView(
        icon: Icons.error_outline,
        title: 'No unsuccessful messages',
        subtitle: 'Failed dispatches and carrier errors will appear here.',
      ),
      CampaignLogFilter.pending => const EmptyStateView(
        icon: Icons.hourglass_empty,
        title: 'No pending messages',
        subtitle: 'All queued messages have finished processing.',
      ),
      CampaignLogFilter.cancelled => const EmptyStateView(
        icon: Icons.cancel_outlined,
        title: 'No cancelled messages',
        subtitle: 'Cancelled pending messages will appear here.',
      ),
    };
  }
}

String _statusLabel(SendLogStatus status) {
  return switch (status) {
    SendLogStatus.pending => 'Pending',
    SendLogStatus.sending => 'Sending',
    SendLogStatus.sent => 'Sent',
    SendLogStatus.delivered => 'Delivered',
    SendLogStatus.failed => 'Failed',
    SendLogStatus.cancelled => 'Cancelled',
  };
}

String _formatDelay(int delayMs) {
  if (delayMs % 1000 == 0) {
    return '${delayMs ~/ 1000}s';
  }
  return '${(delayMs / 1000).toStringAsFixed(1)}s';
}

String _formatDateTime(int epochMs) {
  final local = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

String? _formatTimestamp(int? epochMs) {
  if (epochMs == null) {
    return null;
  }
  final local = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}
