import 'package:bulk_sms/core/native/debug_sms_test_screen.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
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
class AppShell extends ConsumerWidget {
  /// Creates an [AppShell].
  const AppShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeTab = ref.watch(appTabProvider);

    return Scaffold(
      body: IndexedStack(
        index: activeTab.index,
        children: [
          const ContactsScreen(),
          const _TabPlaceholderScaffold(
            icon: Icons.campaign_outlined,
            title: 'Campaigns',
            subtitle: 'Campaign history and delivery reports will appear here.',
          ),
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
          ref.read(appTabProvider.notifier).select(AppTab.values[index]);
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
