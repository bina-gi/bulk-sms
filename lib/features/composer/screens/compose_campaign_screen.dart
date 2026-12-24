import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_report_screen.dart';
import 'package:bulk_sms/features/composer/controllers/compose_campaign_controller.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Multi-message composer, SIM picker, delay control, and preflight summary.
class ComposeCampaignScreen extends ConsumerStatefulWidget {
  /// Creates a [ComposeCampaignScreen].
  const ComposeCampaignScreen({
    super.key,
    required this.selectedContactIds,
    this.prefill,
  });

  /// Contact IDs selected from the Contacts directory or a Resend flow.
  final Set<int> selectedContactIds;

  /// Optional editable prefill parameters when resending a finished campaign.
  final ComposePrefill? prefill;

  @override
  ConsumerState<ComposeCampaignScreen> createState() =>
      _ComposeCampaignScreenState();
}

class _ComposeCampaignScreenState extends ConsumerState<ComposeCampaignScreen> {
  final TextEditingController _titleController = TextEditingController();
  final Map<int, TextEditingController> _messageControllers = {};

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) {
        ref
            .read(composeCampaignControllerProvider.notifier)
            .initialize(widget.selectedContactIds, prefill: widget.prefill);
      }
    });
  }

  @override
  void dispose() {
    _titleController.dispose();
    for (final controller in _messageControllers.values) {
      controller.dispose();
    }
    _messageControllers.clear();
    super.dispose();
  }

  TextEditingController _controllerForDraft(ComposerMessageDraft draft) {
    final existing = _messageControllers[draft.id];
    if (existing != null) {
      if (existing.text != draft.body) {
        existing.value = TextEditingValue(
          text: draft.body,
          selection: TextSelection.collapsed(offset: draft.body.length),
        );
      }
      return existing;
    }
    final created = TextEditingController(text: draft.body);
    _messageControllers[draft.id] = created;
    return created;
  }

  void _pruneRemovedControllers(List<ComposerMessageDraft> drafts) {
    final activeIds = drafts.map((d) => d.id).toSet();
    final staleIds = _messageControllers.keys
        .where((id) => !activeIds.contains(id))
        .toList(growable: false);
    for (final id in staleIds) {
      _messageControllers.remove(id)?.dispose();
    }
  }

  void _insertNameToken(int index, ComposerMessageDraft draft) {
    final textController = _controllerForDraft(draft);
    final value = textController.value;
    final selection = value.selection;
    final insertText = '{name}';
    final String updated;
    final int nextOffset;

    if (selection.isValid &&
        selection.start >= 0 &&
        selection.end <= value.text.length) {
      updated = value.text.replaceRange(
        selection.start,
        selection.end,
        insertText,
      );
      nextOffset = selection.start + insertText.length;
    } else {
      updated = '${value.text}$insertText';
      nextOffset = updated.length;
    }

    textController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    ref
        .read(composeCampaignControllerProvider.notifier)
        .updateMessageBody(index, updated);
  }

  Future<void> _onStartPressed(ComposeCampaignState state) async {
    if (!state.canStart) {
      return;
    }

    final controller = ref.read(composeCampaignControllerProvider.notifier);
    final allowanceWarning = state.exceedsDailyAllowance
        ? '\n\nDaily cap warning: only ${state.remainingDailyAllowance} SMS remain today. The rest will wait until resumed tomorrow.'
        : '';
    final resendWarning = state.isResend
        ? '\n\nResend warning: recipients may receive these messages again.'
        : '';
    final confirmed = await showConfirmDialog(
      context,
      title: 'Start campaign?',
      message:
          'Queue ${state.totalQueuedMessages} message(s) (${state.totalEstimatedSegments} segment(s)) for ${state.recipientCount} contact(s)?$resendWarning$allowanceWarning',
      confirmLabel: 'Start Sending',
    );
    if (!confirmed || !mounted) {
      return;
    }

    final outcome = await controller.startCampaign();
    if (!mounted) {
      return;
    }

    switch (outcome) {
      case ComposeStartSucceeded(:final campaignId):
        await Navigator.of(context).pushReplacement<void, void>(
          MaterialPageRoute(
            builder: (_) => CampaignReportScreen(campaignId: campaignId),
          ),
        );
      case ComposeStartPermissionDenied(:final permanentlyDenied):
        await _showPermissionDeniedDialog(permanentlyDenied: permanentlyDenied);
      case ComposeStartFailed(:final message):
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _showPermissionDeniedDialog({
    required bool permanentlyDenied,
  }) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('SMS & Phone Permissions Required'),
        content: Text(
          permanentlyDenied
              ? 'SEND_SMS or READ_PHONE_STATE is permanently denied. Open App Settings to enable both permissions before sending.'
              : 'SEND_SMS and READ_PHONE_STATE permissions are required to send SMS.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await ref.read(smsPermissionServiceProvider).openAppSettings();
              if (mounted) {
                await ref
                    .read(composeCampaignControllerProvider.notifier)
                    .refreshPermissionsAndSims();
              }
            },
            child: const Text('App Settings'),
          ),
        ],
      ),
    );
  }

  Future<void> _editRecipients(ComposeCampaignState state) async {
    List<Contact> allContacts;
    try {
      allContacts = await ref.read(contactRepositoryProvider).getAll();
    } catch (_) {
      allContacts = state.contacts;
    }
    if (allContacts.isEmpty) {
      allContacts = state.contacts;
    }
    if (!mounted) {
      return;
    }

    final keptIds = state.contacts.map((c) => c.id).whereType<int>().toSet();
    final updated = await showDialog<List<Contact>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Recipients (${keptIds.length})'),
          content: SizedBox(
            width: double.maxFinite,
            height: 320,
            child: ListView.builder(
              itemCount: allContacts.length,
              itemBuilder: (context, index) {
                final contact = allContacts[index];
                final id = contact.id!;
                final label = contact.name.isNotEmpty
                    ? contact.name
                    : contact.phoneNumber;
                return CheckboxListTile(
                  value: keptIds.contains(id),
                  title: Text(label),
                  subtitle: contact.name.isNotEmpty
                      ? Text(contact.phoneNumber)
                      : null,
                  onChanged: (checked) {
                    setDialogState(() {
                      if (checked ?? false) {
                        keptIds.add(id);
                      } else {
                        keptIds.remove(id);
                      }
                    });
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final next = allContacts
                    .where((c) => c.id != null && keptIds.contains(c.id))
                    .toList(growable: false);
                Navigator.of(dialogContext).pop(next);
              },
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );
    if (updated != null && mounted) {
      ref
          .read(composeCampaignControllerProvider.notifier)
          .setRecipients(updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(composeCampaignControllerProvider);
    final controller = ref.read(composeCampaignControllerProvider.notifier);

    _pruneRemovedControllers(state.messages);
    if (_titleController.text != state.title) {
      _titleController.value = TextEditingValue(
        text: state.title,
        selection: TextSelection.collapsed(offset: state.title.length),
      );
    }

    final displayRecipientCount = state.isLoading
        ? widget.selectedContactIds.length
        : state.recipientCount;

    return Scaffold(
      appBar: AppBar(title: const Text('Compose Campaign')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Chip(
                avatar: const Icon(Icons.people_outline, size: 18),
                label: Text('$displayRecipientCount Contacts Selected'),
              ),
              if (!state.isLoading &&
                  (state.isResend || state.contacts.isNotEmpty))
                TextButton.icon(
                  onPressed: state.isSubmitting
                      ? null
                      : () => _editRecipients(state),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit Recipients'),
                ),
            ],
          ),
          if (state.isResend || state.excludedArchivedCount > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.info_outline,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      [
                        if (state.isResend)
                          'Resend warning: recipients may receive these messages again.',
                        if (state.excludedArchivedCount > 0)
                          '${state.excludedArchivedCount} archived contact(s) excluded.',
                      ].join(' '),
                      style: TextStyle(
                        color: Theme.of(
                          context,
                        ).colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _titleController,
            onChanged: controller.setTitle,
            decoration: const InputDecoration(
              labelText: 'Campaign Title',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Messages (${state.messages.length})',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                onPressed: state.isSubmitting ? null : controller.addMessage,
                icon: const Icon(Icons.add),
                label: const Text('Add Message'),
              ),
            ],
          ),
          for (var i = 0; i < state.messages.length; i++) ...[
            _MessageComposerCard(
              key: ValueKey(state.messages[i].id),
              index: i,
              totalCount: state.messages.length,
              draft: state.messages[i],
              textController: _controllerForDraft(state.messages[i]),
              enabled: !state.isSubmitting,
              onChanged: (value) => controller.updateMessageBody(i, value),
              onInsertName: () => _insertNameToken(i, state.messages[i]),
              onMoveUp: i > 0 ? () => controller.moveMessage(i, i - 1) : null,
              onMoveDown: i < state.messages.length - 1
                  ? () => controller.moveMessage(i, i + 1)
                  : null,
              onRemove: state.messages.length > 1
                  ? () => controller.removeMessage(i)
                  : null,
            ),
            const SizedBox(height: 12),
          ],
          _SimSelectionCard(
            state: state,
            onSelectSingle: controller.selectSingleSim,
            onSelectAlternate: controller.selectAlternateSim,
            onGrantPermissions: () =>
                controller.refreshPermissionsAndSims(requestIfDenied: true),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Send Delay: ${state.delaySeconds} s',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Slider(
                    value: state.delaySeconds.toDouble(),
                    min: 1,
                    max: 30,
                    divisions: 29,
                    label: '${state.delaySeconds} s',
                    onChanged: state.isSubmitting
                        ? null
                        : (v) => controller.setDelaySeconds(v.round()),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          _SummaryAndQuotaCard(state: state),
          if (state.isLoading) ...[
            const SizedBox(height: 12),
            const LoadingView(message: 'Loading recipients and SIM info...'),
          ],
          if (state.errorMessage != null) ...[
            const SizedBox(height: 12),
            Text(
              state.errorMessage!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: state.canStart ? () => _onStartPressed(state) : null,
            icon: state.isSubmitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send),
            label: Text(state.isSubmitting ? 'Starting...' : 'Start Sending'),
          ),
        ],
      ),
    );
  }
}

class _MessageComposerCard extends StatelessWidget {
  const _MessageComposerCard({
    super.key,
    required this.index,
    required this.totalCount,
    required this.draft,
    required this.textController,
    required this.enabled,
    required this.onChanged,
    required this.onInsertName,
    this.onMoveUp,
    this.onMoveDown,
    this.onRemove,
  });

  final int index;
  final int totalCount;
  final ComposerMessageDraft draft;
  final TextEditingController textController;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final VoidCallback onInsertName;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final segInfo = draft.segmentInfo;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Message ${index + 1}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Move up',
                  onPressed: enabled ? onMoveUp : null,
                  icon: const Icon(Icons.arrow_upward),
                ),
                IconButton(
                  tooltip: 'Move down',
                  onPressed: enabled ? onMoveDown : null,
                  icon: const Icon(Icons.arrow_downward),
                ),
                IconButton(
                  tooltip: 'Remove message',
                  onPressed: enabled ? onRemove : null,
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
            TextField(
              controller: textController,
              enabled: enabled,
              maxLines: 4,
              minLines: 2,
              onChanged: onChanged,
              decoration: const InputDecoration(
                hintText: 'Write SMS message...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                ActionChip(
                  label: const Text('{name}'),
                  onPressed: enabled ? onInsertName : null,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    segInfo.formatSummary(),
                    textAlign: TextAlign.end,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SimSelectionCard extends StatelessWidget {
  const _SimSelectionCard({
    required this.state,
    required this.onSelectSingle,
    required this.onSelectAlternate,
    required this.onGrantPermissions,
  });

  final ComposeCampaignState state;
  final ValueChanged<int> onSelectSingle;
  final VoidCallback onSelectAlternate;
  final VoidCallback onGrantPermissions;

  @override
  Widget build(BuildContext context) {
    final sims = state.availableSims;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('SIM Card', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            if (sims.isEmpty) ...[
              const Text('No active SIM cards detected.'),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: state.isSubmitting ? null : onGrantPermissions,
                child: const Text('Check SIMs & Permissions'),
              ),
            ] else if (state.isSingleSimLocked) ...[
              RadioListTile<int>(
                value: sims.first.subscriptionId,
                groupValue: state.selectedSubscriptionId,
                onChanged: null,
                title: Text(sims.first.label),
                subtitle: const Text('Single SIM detected (locked)'),
              ),
            ] else ...[
              for (final sim in sims)
                RadioListTile<String>(
                  value: 'single:${sim.subscriptionId}',
                  groupValue: state.simMode == SimMode.alternate
                      ? 'alternate'
                      : 'single:${state.selectedSubscriptionId}',
                  onChanged: state.isSubmitting
                      ? null
                      : (_) => onSelectSingle(sim.subscriptionId),
                  title: Text(sim.label),
                ),
              RadioListTile<String>(
                value: 'alternate',
                groupValue: state.simMode == SimMode.alternate
                    ? 'alternate'
                    : 'single:${state.selectedSubscriptionId}',
                onChanged: state.isSubmitting
                    ? null
                    : (_) => onSelectAlternate(),
                title: const Text('Alternate SIMs (Split evenly)'),
                subtitle: const Text('Distributes recipients across SIM slots'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SummaryAndQuotaCard extends StatelessWidget {
  const _SummaryAndQuotaCard({required this.state});

  final ComposeCampaignState state;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Summary', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              'Total messages: ${state.totalQueuedMessages} • Estimated segments: ${state.totalEstimatedSegments}',
            ),
            const SizedBox(height: 4),
            Text(
              'Remaining today: ${state.remainingDailyAllowance} / ${state.dailyLimit}',
            ),
            if (state.exceedsDailyAllowance) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      color: colors.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Campaign exceeds today\'s remaining allowance (${state.remainingDailyAllowance}). Excess messages will pause at the daily cap and wait until resumed tomorrow.',
                        style: TextStyle(color: colors.onErrorContainer),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
