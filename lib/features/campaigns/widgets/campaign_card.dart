import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/services/campaign_csv_exporter.dart';
import 'package:bulk_sms/features/campaigns/widgets/status_badge.dart';
import 'package:flutter/material.dart';

/// Clean, left-aligned campaign history card with a colored [StatusBadge],
/// muted timestamp/SIM metadata, CSV export & cancel actions, and single-line colored counts.
class CampaignCard extends StatelessWidget {
  /// Creates a [CampaignCard].
  const CampaignCard({
    super.key,
    required this.item,
    required this.onTap,
    required this.onExport,
    this.onCancel,
    this.isExporting = false,
    this.isCancelling = false,
  });

  /// Campaign metadata and query-computed counts.
  final CampaignHistoryItem item;

  /// Invoked when tapping the card to open its report.
  final VoidCallback? onTap;

  /// Invoked when selecting an export scope from the overflow menu.
  final ValueChanged<CampaignCsvExportScope>? onExport;

  /// Invoked when tapping Cancel on a running or paused campaign.
  final VoidCallback? onCancel;

  /// Disables the export menu while an export is already running.
  final bool isExporting;

  /// Disables Cancel while cancellation is in progress.
  final bool isCancelling;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final campaign = item.campaign;
    final canCancel =
        onCancel != null &&
        (campaign.status == CampaignStatus.running ||
            campaign.status == CampaignStatus.paused);
    final simLabel = campaign.simLabel.isNotEmpty
        ? campaign.simLabel
        : campaign.simMode.dbValue;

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
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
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
                      maxLines: 1,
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
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      '${_formatDateTime(campaign.createdAt)} · $simLabel',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (canCancel) ...[
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: isCancelling ? null : onCancel,
                      style: TextButton.styleFrom(
                        foregroundColor: colors.error,
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: Size.zero,
                      ),
                      child: const Text('Cancel'),
                    ),
                  ],
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 32,
                    height: 32,
                    child: PopupMenuButton<CampaignCsvExportScope>(
                      tooltip: 'Export CSV',
                      enabled: !isExporting && onExport != null,
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      icon: Icon(
                        Icons.more_vert,
                        color: colors.onSurfaceVariant,
                      ),
                      onSelected: onExport,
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
                ],
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Semantics(
                  container: true,
                  label:
                      'Total ${item.totalCount}, '
                      'Successful ${item.successfulCount}, '
                      'Failed ${item.unsuccessfulCount}',
                  excludeSemantics: true,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: 'Tot ${item.totalCount}',
                            style: baseCountStyle.copyWith(color: totalColor),
                          ),
                          TextSpan(text: ' · ', style: separatorStyle),
                          TextSpan(
                            text: 'OK ${item.successfulCount}',
                            style: baseCountStyle.copyWith(color: okColor),
                          ),
                          TextSpan(text: ' · ', style: separatorStyle),
                          TextSpan(
                            text: 'Fail ${item.unsuccessfulCount}',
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
            ],
          ),
        ),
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
