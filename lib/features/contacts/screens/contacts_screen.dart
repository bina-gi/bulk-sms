import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/error_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_controller.dart';
import 'package:bulk_sms/features/contacts/screens/import_wizard_screen.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Contacts directory screen with search, tag/batch filter chips, and lazy list.
class ContactsScreen extends ConsumerStatefulWidget {
  /// Creates a [ContactsScreen].
  const ContactsScreen({super.key});

  @override
  ConsumerState<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends ConsumerState<ContactsScreen> {
  final TextEditingController _searchController = TextEditingController();
  bool _isSearching = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _openImportWizard() async {
    final result = await Navigator.of(context).push<ImportSummary>(
      MaterialPageRoute(builder: (_) => const ImportWizardScreen()),
    );
    if (result != null && mounted) {
      await ref.read(contactsControllerProvider.notifier).refresh();
    }
  }

  void _toggleSearch() {
    final controller = ref.read(contactsControllerProvider.notifier);
    setState(() {
      _isSearching = !_isSearching;
      if (!_isSearching) {
        _searchController.clear();
        controller.setSearchQuery('');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(contactsControllerProvider);
    final controller = ref.read(contactsControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: _isSearching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search name or phone...',
                  border: InputBorder.none,
                  filled: false,
                ),
                onChanged: controller.setSearchQuery,
              )
            : const Text('Contacts'),
        actions: [
          IconButton(
            tooltip: _isSearching ? 'Close search' : 'Search',
            icon: Icon(_isSearching ? Icons.close : Icons.search),
            onPressed: _toggleSearch,
          ),
          TextButton.icon(
            onPressed: _openImportWizard,
            icon: const Icon(Icons.upload_file_outlined),
            label: const Text('Import'),
          ),
        ],
      ),
      body: Column(
        children: [
          _FilterChipBar(state: state, onSelectFilter: controller.setFilter),
          if (state.filter case BatchContactsFilter(:final batch))
            _ActiveBatchBar(
              batch: batch,
              counts: state.batchCounts[batch.id] ?? const DeliveryCounts(),
            ),
          Expanded(child: _buildBody(state, controller)),
        ],
      ),
    );
  }

  Widget _buildBody(
    ContactsDirectoryState state,
    ContactsController controller,
  ) {
    if (state.error != null && state.contacts.isEmpty) {
      return ErrorStateView(error: state.error!, onRetry: controller.refresh);
    }
    if (state.isLoading && state.contacts.isEmpty) {
      return const LoadingView(message: 'Loading contacts...');
    }
    if (state.contacts.isEmpty) {
      final hasFilter =
          state.searchQuery.trim().isNotEmpty ||
          state.filter is! AllContactsFilter;
      return EmptyStateView(
        icon: Icons.contacts_outlined,
        title: hasFilter ? 'No matching contacts' : 'No contacts yet',
        subtitle: hasFilter
            ? 'Try clearing your search or choosing another filter.'
            : 'Import contacts from a CSV or Excel file to get started.',
        actionLabel: hasFilter ? 'Clear filters' : 'Import Contacts',
        onAction: hasFilter
            ? () {
                _searchController.clear();
                setState(() => _isSearching = false);
                controller.setSearchQuery('');
                controller.setFilter(const AllContactsFilter());
              }
            : _openImportWizard,
      );
    }

    return ListView.builder(
      itemCount: state.contacts.length,
      itemBuilder: (context, index) {
        final contact = state.contacts[index];
        final counts =
            state.contactCounts[contact.id] ?? const DeliveryCounts();
        return _ContactListItem(contact: contact, counts: counts);
      },
    );
  }
}

class _FilterChipBar extends StatelessWidget {
  const _FilterChipBar({required this.state, required this.onSelectFilter});

  final ContactsDirectoryState state;
  final ValueChanged<ContactsFilter> onSelectFilter;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilterChip(
              label: const Text('All'),
              selected: state.filter is AllContactsFilter,
              onSelected: (_) => onSelectFilter(const AllContactsFilter()),
            ),
          ),
          for (final tag in state.groupTags)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                label: Text(tag),
                selected: state.filter == TagContactsFilter(tag),
                onSelected: (_) => onSelectFilter(TagContactsFilter(tag)),
              ),
            ),
          for (final batch in state.activeBatches)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                avatar: const Icon(Icons.insert_drive_file_outlined, size: 16),
                label: Text(batch.fileName),
                selected: state.filter == BatchContactsFilter(batch),
                onSelected: (_) => onSelectFilter(BatchContactsFilter(batch)),
              ),
            ),
        ],
      ),
    );
  }
}

class _ActiveBatchBar extends StatelessWidget {
  const _ActiveBatchBar({required this.batch, required this.counts});

  final ImportBatch batch;
  final DeliveryCounts counts;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${batch.fileName} • Sent: ${counts.sentCount} • Successful: ${counts.successfulCount}',
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactListItem extends StatelessWidget {
  const _ContactListItem({required this.contact, required this.counts});

  final Contact contact;
  final DeliveryCounts counts;

  @override
  Widget build(BuildContext context) {
    final displayName = contact.name.isNotEmpty
        ? contact.name
        : contact.phoneNumber;
    final subtitleParts = <String>[
      if (contact.name.isNotEmpty) contact.phoneNumber,
      if (contact.groupTag.isNotEmpty) contact.groupTag,
      if (counts.sentCount > 0)
        'Sent ${counts.sentCount} (${counts.successfulCount} ok)',
    ];

    return ListTile(
      title: Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitleParts.isEmpty
          ? null
          : Text(
              subtitleParts.join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
    );
  }
}
