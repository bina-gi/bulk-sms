import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Lightweight live progress screen opened immediately upon starting a campaign.
class CampaignProgressScreen extends ConsumerStatefulWidget {
  /// Creates a [CampaignProgressScreen].
  const CampaignProgressScreen({super.key, required this.campaignId});

  /// ID of the campaign being tracked.
  final int campaignId;

  @override
  ConsumerState<CampaignProgressScreen> createState() =>
      _CampaignProgressScreenState();
}

class _CampaignProgressScreenState
    extends ConsumerState<CampaignProgressScreen> {
  Campaign? _campaign;
  CampaignLogCounts _initialCounts = const CampaignLogCounts();

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadSnapshot);
  }

  Future<void> _loadSnapshot() async {
    final campaign = await ref
        .read(campaignRepositoryProvider)
        .findById(widget.campaignId);
    final counts = await ref
        .read(sendLogRepositoryProvider)
        .getCampaignCounts(widget.campaignId);
    if (!mounted) {
      return;
    }
    setState(() {
      _campaign = campaign;
      _initialCounts = counts;
    });
  }

  @override
  Widget build(BuildContext context) {
    final engineStateAsync = ref.watch(queueEngineStateProvider);
    final liveState = engineStateAsync.asData?.value;
    final matchesLive = liveState?.activeCampaignId == widget.campaignId;

    final counts = matchesLive ? liveState!.counts : _initialCounts;
    final status = matchesLive
        ? liveState!.status
        : (_campaign?.status ?? CampaignStatus.running);
    final pauseMessage = matchesLive ? liveState!.pauseMessage : null;
    final finished = counts.successful + counts.failed;
    final progress = counts.total > 0 ? finished / counts.total : 0.0;
    final engine = ref.read(queueEngineProvider);

    return Scaffold(
      appBar: AppBar(title: Text(_campaign?.title ?? 'Campaign Progress')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Status: ${status?.dbValue.toUpperCase() ?? 'LOADING'}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    LinearProgressIndicator(value: progress),
                    const SizedBox(height: 12),
                    Text(
                      'Sent: ${counts.successful} • Failed: ${counts.failed} • Pending: ${counts.pending} / ${counts.total}',
                    ),
                    if (pauseMessage != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        pauseMessage,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (status == CampaignStatus.running)
                          FilledButton.tonal(
                            onPressed: () => engine.pause(),
                            child: const Text('Pause'),
                          ),
                        if (status == CampaignStatus.paused)
                          FilledButton(
                            onPressed: () =>
                                engine.resumeCampaign(widget.campaignId),
                            child: const Text('Resume'),
                          ),
                        if (status == CampaignStatus.running ||
                            status == CampaignStatus.paused)
                          TextButton(
                            onPressed: () =>
                                engine.cancelCampaign(widget.campaignId),
                            child: const Text('Cancel'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Detailed Successful, Unsuccessful, and Pending tabs with retry & CSV export will appear here.',
            ),
          ],
        ),
      ),
    );
  }
}
