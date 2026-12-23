import 'package:bulk_sms/core/native/debug_sms_test_screen.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/campaigns/providers/queue_providers.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_history_controller.dart';
import 'package:bulk_sms/features/campaigns/screens/campaign_history_screen.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_controller.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Primary bottom navigation tabs defined in SPEC section 7.1.
enum AppTab {
  /// Contacts directory & import entry point.
  contacts('Contacts', Icons.contacts_outlined, Icons.contacts),

  /// Campaign history & progress reports.
  campaigns('Campaigns', Icons.campaign_outlined, Icons.campaign),

  /// Application preferences, permissions, and data tools.
  settings('Settings', Icons.settings_outlined, Icons.settings);

  const AppTab(this.label, this.icon, this.selectedIcon);

  /// Label displayed in the app bar and navigation destination.
  final String label;

  /// Unselected destination icon.
  final IconData icon;

  /// Selected destination icon.
  final IconData selectedIcon;
}

/// Manages the currently active bottom navigation tab.
class AppTabNotifier extends Notifier<AppTab> {
  @override
  AppTab build() => AppTab.contacts;

  /// Switches the active tab to [tab].
  void select(AppTab tab) {
    state = tab;
  }
}

/// Riverpod provider holding the active [AppTab].
final appTabProvider = NotifierProvider<AppTabNotifier, AppTab>(
  AppTabNotifier.new,
);

/// Root application shell containing the three primary tabs.
class AppShell extends ConsumerStatefulWidget {
  /// Creates an [AppShell].
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  bool _recoveryPromptVisible = false;

  Future<void> _showRecoveryPrompt(RecoveredCampaign recovered) async {
    if (_recoveryPromptVisible || !mounted) {
      return;
    }
    _recoveryPromptVisible = true;
    try {
      final action = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Interrupted Campaign Found'),
          content: Text(
            '“${recovered.campaign.title}” was interrupted before finishing.\n'
            '${recovered.interruptedCount} in-flight message(s) were marked failed (INTERRUPTED), and '
            '${recovered.pendingCount} pending message(s) remain.\n\n'
            'Resume sending remaining pending messages or cancel this campaign?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop('cancel'),
              child: const Text('Cancel Campaign'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop('resume'),
              child: const Text('Resume'),
            ),
          ],
        ),
      );
      if (!mounted) {
        return;
      }
      final notifier = ref.read(launchRecoveryProvider.notifier);
      final id = recovered.campaign.id!;
      if (action == 'resume') {
        await notifier.resumeRecovered(id);
      } else if (action == 'cancel') {
        await notifier.cancelRecovered(id);
      }
    } finally {
      _recoveryPromptVisible = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeTab = ref.watch(appTabProvider);
    ref.listen<AsyncValue<List<RecoveredCampaign>>>(launchRecoveryProvider, (
      _,
      next,
    ) {
      final list = next.asData?.value;
      if (list != null && list.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && list.isNotEmpty) {
            _showRecoveryPrompt(list.first);
          }
        });
      }
    });

    return Scaffold(
      body: IndexedStack(
        index: activeTab.index,
        children: [
          const ContactsScreen(),
          const CampaignHistoryScreen(),
          _TabPlaceholderScaffold(
            icon: Icons.settings_outlined,
            title: 'Settings',
            subtitle: 'Sending preferences and permissions will appear here.',
            actionLabel: kDebugMode ? 'Debug SMS Test' : null,
            onAction: kDebugMode
                ? (context) => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => const DebugSmsTestScreen(),
                    ),
                  )
                : null,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: activeTab.index,
        onDestinationSelected: (index) {
          final selected = AppTab.values[index];
          ref.read(appTabProvider.notifier).select(selected);
          if (selected == AppTab.contacts) {
            ref.read(contactsControllerProvider.notifier).refresh();
          } else if (selected == AppTab.campaigns) {
            ref.read(campaignHistoryControllerProvider.notifier).refresh();
          }
        },
        destinations: [
          for (final tab in AppTab.values)
            NavigationDestination(
              icon: Icon(tab.icon),
              selectedIcon: Icon(tab.selectedIcon),
              label: tab.label,
            ),
        ],
      ),
    );
  }
}

class _TabPlaceholderScaffold extends StatelessWidget {
  const _TabPlaceholderScaffold({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final ValueChanged<BuildContext>? onAction;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: EmptyStateView(
        icon: icon,
        title: title,
        subtitle: subtitle,
        actionLabel: actionLabel,
        onAction: onAction != null ? () => onAction!(context) : null,
      ),
    );
  }
}
