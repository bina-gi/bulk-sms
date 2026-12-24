import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/features/settings/data/settings_repository.dart';
import 'package:bulk_sms/features/settings/screens/settings_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Application settings, permissions overview, daily quota meter, database
/// backup export, and typed-confirmation data wipe (`SPEC 7(6)`, `DECISIONS.md`).
class SettingsScreen extends ConsumerWidget {
  /// Creates a [SettingsScreen].
  const SettingsScreen({super.key});

  Future<void> _onExportBackup(BuildContext context, WidgetRef ref) async {
    try {
      final outcome = await ref
          .read(settingsControllerProvider.notifier)
          .exportDatabaseBackup();
      if (!context.mounted) {
        return;
      }
      if (outcome case DatabaseBackupSaved(:final fileName, :final byteCount)) {
        final kb = (byteCount / 1024).toStringAsFixed(1);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Backup saved to $fileName ($kb KB).')),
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

  Future<void> _onClearData(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Clear all app data?',
      message:
          'This permanently deletes all contacts, import batches, campaigns, send logs, and settings on this device. This cannot be undone.',
      confirmLabel: 'Clear Data',
      isDestructive: true,
      requiredConfirmationText: 'DELETE',
    );
    if (!confirmed || !context.mounted) {
      return;
    }

    try {
      await ref.read(settingsControllerProvider.notifier).clearAllData();
      if (!context.mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('All local data cleared.')));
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
    final state = ref.watch(settingsControllerProvider);
    final controller = ref.read(settingsControllerProvider.notifier);
    final colors = Theme.of(context).colorScheme;
    final perms = state.permissionStatus;
    final quotaRatio = state.dailyLimit > 0
        ? (state.usedToday / state.dailyLimit).clamp(0.0, 1.0)
        : 0.0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          IconButton(
            tooltip: 'Refresh settings',
            onPressed: state.isBusy ? null : controller.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (state.errorMessage != null) ...[
            Card(
              color: colors.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  state.errorMessage!,
                  style: TextStyle(color: colors.onErrorContainer),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Default Send Delay',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${state.defaultDelaySeconds} second(s) between messages',
                  ),
                  Slider(
                    value: state.defaultDelaySeconds.toDouble(),
                    min: 1,
                    max: 30,
                    divisions: 29,
                    label: '${state.defaultDelaySeconds} s',
                    onChanged: state.isBusy
                        ? null
                        : (v) => controller.updateDefaultDelay(v.round()),
                  ),
                  Text(
                    'Numbers use fixed Ethiopian (+251) normalization.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Daily Send Allowance',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: quotaRatio),
                  const SizedBox(height: 8),
                  Text(
                    'Today\'s usage: ${state.usedToday} / ${state.dailyLimit}',
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Includes retries; resets automatically at local midnight.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Permissions',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  _PermissionRow(
                    label: 'Send SMS (SEND_SMS)',
                    granted: perms?.sendSmsGranted,
                  ),
                  _PermissionRow(
                    label: 'Read SIM State (READ_PHONE_STATE)',
                    granted: perms?.phoneStateGranted,
                  ),
                  _PermissionRow(
                    label: 'Notifications (POST_NOTIFICATIONS)',
                    granted: perms?.notificationGranted,
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonal(
                        onPressed: state.isBusy
                            ? null
                            : controller.requestPermissions,
                        child: const Text('Grant Permissions'),
                      ),
                      TextButton(
                        onPressed: state.isBusy
                            ? null
                            : controller.openAppSettings,
                        child: const Text('App Settings'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            color: colors.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, color: colors.onSecondaryContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Android SMS Confirmation Tip',
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(color: colors.onSecondaryContainer),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Stock Android may prompt for confirmation after ~30 SMS sent within 30 minutes. Using a 3s+ delay and Alternate SIM mode reduces interruptions on larger batches.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.onSecondaryContainer),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Database & Data',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Export a read-only SQLite backup via the Android save dialog, or erase all local data.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (state.isSending) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Sending is currently active. Pause or finish the campaign to back up or clear data.',
                      style: TextStyle(color: colors.error),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: (state.isBusy || state.isSending)
                            ? null
                            : () => _onExportBackup(context, ref),
                        icon: const Icon(Icons.save_alt_outlined),
                        label: const Text('Export Database Backup'),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.error,
                          foregroundColor: colors.onError,
                        ),
                        onPressed: (state.isBusy || state.isSending)
                            ? null
                            : () => _onClearData(context, ref),
                        icon: const Icon(Icons.delete_forever_outlined),
                        label: const Text('Clear All Data'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.verified_outlined),
              title: const Text('App Version'),
              subtitle: Text(state.appVersion),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.code_outlined),
              title: const Text('Made by Biniyam'),
              subtitle: const Text('https://github.com/bina-gi'),
              trailing: const Icon(Icons.copy_outlined, size: 18),
              onTap: () async {
                await Clipboard.setData(
                  const ClipboardData(text: 'https://github.com/bina-gi'),
                );
                if (!context.mounted) {
                  return;
                }
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('GitHub profile URL copied to clipboard.'),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({required this.label, required this.granted});

  final String label;
  final bool? granted;

  @override
  Widget build(BuildContext context) {
    final statusText = switch (granted) {
      true => 'Granted',
      false => 'Denied',
      null => 'Unknown',
    };
    final icon = switch (granted) {
      true => Icons.check_circle_outline,
      false => Icons.cancel_outlined,
      null => Icons.help_outline,
    };
    final color = switch (granted) {
      true => Theme.of(context).colorScheme.primary,
      false => Theme.of(context).colorScheme.error,
      null => Theme.of(context).colorScheme.onSurfaceVariant,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(label)),
          Text(
            statusText,
            style: TextStyle(color: color, fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }
}
