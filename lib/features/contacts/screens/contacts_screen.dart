import 'package:bulk_sms/core/widgets/confirm_dialog.dart';
import 'package:bulk_sms/core/widgets/empty_state_view.dart';
import 'package:bulk_sms/core/widgets/error_state_view.dart';
import 'package:bulk_sms/core/widgets/loading_view.dart';
import 'package:bulk_sms/features/composer/screens/compose_campaign_screen.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:bulk_sms/features/contacts/screens/contact_form_dialog.dart';
import 'package:bulk_sms/features/contacts/screens/contacts_controller.dart';
import 'package:bulk_sms/features/contacts/screens/import_wizard_screen.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum _ContactRowAction { edit, delete }

/// Contacts directory screen with search, tag/batch filter chips, CRUD,
/// archiving, lazy rendering, and multi-selection.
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

  Future<void> _openAddContactDialog() async {
    final controller = ref.read(contactsControllerProvider.notifier);
    await showContactFormDialog(
      context,
      onSubmit: ({required rawPhone, required name, required groupTag}) =>
          controller.addContact(
            rawPhone: rawPhone,
            name: name,
            groupTag: groupTag,
          ),
    );
  }

  Future<void> _openEditContactDialog(Contact contact) async {
    final controller = ref.read(contactsControllerProvider.notifier);
    await showContactFormDialog(
      context,
      existing: contact,
      onSubmit: ({required rawPhone, required name, required groupTag}) =>
          controller.editContact(
            existing: contact,
            rawPhone: rawPhone,
            name: name,
            groupTag: groupTag,
          ),
    );
  }

  Future<void> _confirmArchiveContact(Contact contact) async {
    final displayName = contact.name.isNotEmpty
        ? contact.name
        : contact.phoneNumber;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete contact?',
      message:
          '"$displayName" will be archived and hidden from your directory. Send and campaign history will be kept.',
      confirmLabel: 'Delete',
      isDestructive: true,
    );
    if (confirmed && mounted) {
      await ref
          .read(contactsControllerProvider.notifier)
          .archiveContact(contact.id!);
    }
  }

  Future<void> _confirmArchiveBatch(ImportBatch batch) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete entire batch?',
      message:
          'All active contacts from "${batch.fileName}" will be archived. Send and campaign history will be kept.',
      confirmLabel: 'Delete Batch',
      isDestructive: true,
    );
    if (confirmed && mounted) {
      await ref
          .read(contactsControllerProvider.notifier)
          .archiveBatch(batch.id!);
    }
  }

  Future<void> _openComposePlaceholder(Set<int> selectedIds) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ComposeCampaignScreen(selectedContactIds: selectedIds),
      ),
    );
    if (mounted) {
      await ref.read(contactsControllerProvider.notifier).refresh();
    }
  }

  Future<void> _openBatchStatsSheet(ContactsDirectoryState state) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final summaries = state.allBatchSummaries;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  'Import Batch Statistics',
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              if (summaries.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('No import batches yet.'),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: summaries.length,
                    itemBuilder: (context, index) {
                      final summary = summaries[index];
                      final activePart = summary.activeContactCount == 0
                          ? 'All archived'
                          : '${summary.activeContactCount} active';
                      return ListTile(
                        leading: const Icon(Icons.insert_drive_file_outlined),
                        title: Text(summary.batch.fileName),
                        subtitle: Text(
                          'Imported: ${summary.batch.importedCount} ($activePart) • '
                          'Sent: ${summary.sentCount} • Successful: ${summary.successfulCount}',
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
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
          IconButton(
            tooltip: 'Import CSV/Excel',
            icon: const Icon(Icons.upload_file_outlined),
            onPressed: _openImportWizard,
          ),
          IconButton(
            tooltip: 'Import batch statistics',
            icon: const Icon(Icons.analytics_outlined),
            onPressed: () => _openBatchStatsSheet(state),
          ),
          IconButton(
            tooltip: 'Add contact',
            icon: const Icon(Icons.person_add_outlined),
            onPressed: _openAddContactDialog,
          ),
          IconButton(
            tooltip: state.areAllFilteredSelected
                ? 'Deselect all'
                : 'Select all filtered',
            icon: Icon(
              state.areAllFilteredSelected
                  ? Icons.deselect_outlined
                  : Icons.select_all,
            ),
            onPressed: state.contacts.isEmpty
                ? null
                : (state.areAllFilteredSelected
                      ? controller.deselectAll
                      : controller.selectAllFiltered),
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
              onDeleteBatch: () => _confirmArchiveBatch(batch),
            ),
          Expanded(child: _buildBody(state, controller)),
          if (state.selectedCount > 0)
            _SelectionActionBar(
              selectedCount: state.selectedCount,
              onDeselectAll: controller.deselectAll,
              onCompose: () => _openComposePlaceholder(state.selectedIds),
            ),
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
            : 'Import contacts from a CSV or Excel file, or add one manually.',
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
        final isSelected = contact.id != null && state.isSelected(contact.id!);
        return _ContactListItem(
          contact: contact,
          counts: counts,
          isSelected: isSelected,
          onToggleSelection: () => controller.toggleSelection(contact.id!),
          onEdit: () => _openEditContactDialog(contact),
          onDelete: () => _confirmArchiveContact(contact),
        );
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
  const _ActiveBatchBar({
    required this.batch,
    required this.counts,
    required this.onDeleteBatch,
  });

  final ImportBatch batch;
  final DeliveryCounts counts;
  final VoidCallback onDeleteBatch;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${batch.fileName} • Sent: ${counts.sentCount} • Successful: ${counts.successfulCount}',
                style: Theme.of(context).textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: onDeleteBatch,
              style: TextButton.styleFrom(foregroundColor: colors.error),
              child: const Text('Delete entire batch'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ContactListItem extends StatelessWidget {
  const _ContactListItem({
    required this.contact,
    required this.counts,
    required this.isSelected,
    required this.onToggleSelection,
    required this.onEdit,
    required this.onDelete,
  });

  final Contact contact;
  final DeliveryCounts counts;
  final bool isSelected;
  final VoidCallback onToggleSelection;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final displayName = contact.name.isNotEmpty
        ? contact.name
        : contact.phoneNumber;
    final subtitleParts = <String>[
      if (contact.name.isNotEmpty) contact.phoneNumber,
      if (contact.groupTag.isNotEmpty) contact.groupTag,
      if (counts.sentCount > 0)
        'Sent: ${counts.sentCount} • Successful: ${counts.successfulCount}',
    ];

    return ListTile(
      leading: Checkbox(
        value: isSelected,
        onChanged: (_) => onToggleSelection(),
      ),
      title: Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: subtitleParts.isEmpty
          ? null
          : Text(
              subtitleParts.join(' • '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      onTap: onToggleSelection,
      trailing: PopupMenuButton<_ContactRowAction>(
        onSelected: (action) {
          switch (action) {
            case _ContactRowAction.edit:
              onEdit();
            case _ContactRowAction.delete:
              onDelete();
          }
        },
        itemBuilder: (context) => const [
          PopupMenuItem(value: _ContactRowAction.edit, child: Text('Edit')),
          PopupMenuItem(value: _ContactRowAction.delete, child: Text('Delete')),
        ],
      ),
    );
  }
}

class _SelectionActionBar extends StatelessWidget {
  const _SelectionActionBar({
    required this.selectedCount,
    required this.onDeselectAll,
    required this.onCompose,
  });

  final int selectedCount;
  final VoidCallback onDeselectAll;
  final VoidCallback onCompose;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      elevation: 2,
      color: colors.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '$selectedCount Selected',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: colors.onSecondaryContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: onDeselectAll,
              child: const Text('Deselect all'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: onCompose,
              icon: const Icon(Icons.send_outlined),
              label: const Text('Compose'),
            ),
          ],
        ),
      ),
    );
  }
}
