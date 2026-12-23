import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Filter mode active in the contacts directory.
sealed class ContactsFilter {
  const ContactsFilter();
}

/// Shows all active (non-archived) contacts.
final class AllContactsFilter extends ContactsFilter {
  /// Creates an [AllContactsFilter].
  const AllContactsFilter();

  @override
  bool operator ==(Object other) => other is AllContactsFilter;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Filters active contacts by a specific [groupTag].
final class TagContactsFilter extends ContactsFilter {
  /// Creates a [TagContactsFilter].
  const TagContactsFilter(this.groupTag);

  /// Group/tag string to match.
  final String groupTag;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TagContactsFilter &&
          runtimeType == other.runtimeType &&
          groupTag == other.groupTag;

  @override
  int get hashCode => groupTag.hashCode;
}

/// Filters active contacts belonging to a specific [batch].
final class BatchContactsFilter extends ContactsFilter {
  /// Creates a [BatchContactsFilter].
  const BatchContactsFilter(this.batch);

  /// Target import batch.
  final ImportBatch batch;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BatchContactsFilter &&
          runtimeType == other.runtimeType &&
          batch.id == other.batch.id;

  @override
  int get hashCode => batch.id.hashCode;
}

/// Immutable state for [ContactsController].
class ContactsDirectoryState {
  /// Creates a [ContactsDirectoryState].
  const ContactsDirectoryState({
    this.isLoading = true,
    this.contacts = const [],
    this.groupTags = const [],
    this.activeBatches = const [],
    this.contactCounts = const {},
    this.batchCounts = const {},
    this.allBatchSummaries = const [],
    this.filter = const AllContactsFilter(),
    this.searchQuery = '',
    this.selectedIds = const {},
    this.error,
  });

  /// Whether directory data is currently loading.
  final bool isLoading;

  /// Active contacts matching the current [filter] and [searchQuery].
  final List<Contact> contacts;

  /// Distinct non-empty group tags available as filter chips.
  final List<String> groupTags;

  /// Import batches that have at least one active contact.
  final List<ImportBatch> activeBatches;

  /// Sent & successful counts keyed by `contact.id`.
  final Map<int, DeliveryCounts> contactCounts;

  /// Sent & successful counts keyed by `import_batch.id`.
  final Map<int, DeliveryCounts> batchCounts;

  /// All import batches (active and fully archived) with delivery totals.
  final List<BatchDeliverySummary> allBatchSummaries;

  /// Currently selected filter chip.
  final ContactsFilter filter;

  /// Live search text applied to name and phone number.
  final String searchQuery;

  /// Selected active contact IDs (survives filtering and search changes).
  final Set<int> selectedIds;

  /// Most recent directory load error, if any.
  final AppException? error;

  /// Total selected contacts count.
  int get selectedCount => selectedIds.length;

  /// Whether [contactId] is currently selected.
  bool isSelected(int contactId) => selectedIds.contains(contactId);

  /// Whether every contact in the current filtered list is selected.
  bool get areAllFilteredSelected =>
      contacts.isNotEmpty &&
      contacts.every((contact) => selectedIds.contains(contact.id));

  /// Returns a copy with updated fields.
  ContactsDirectoryState copyWith({
    bool? isLoading,
    List<Contact>? contacts,
    List<String>? groupTags,
    List<ImportBatch>? activeBatches,
    Map<int, DeliveryCounts>? contactCounts,
    Map<int, DeliveryCounts>? batchCounts,
    List<BatchDeliverySummary>? allBatchSummaries,
    ContactsFilter? filter,
    String? searchQuery,
    Set<int>? selectedIds,
    AppException? error,
    bool clearError = false,
  }) {
    return ContactsDirectoryState(
      isLoading: isLoading ?? this.isLoading,
      contacts: contacts ?? this.contacts,
      groupTags: groupTags ?? this.groupTags,
      activeBatches: activeBatches ?? this.activeBatches,
      contactCounts: contactCounts ?? this.contactCounts,
      batchCounts: batchCounts ?? this.batchCounts,
      allBatchSummaries: allBatchSummaries ?? this.allBatchSummaries,
      filter: filter ?? this.filter,
      searchQuery: searchQuery ?? this.searchQuery,
      selectedIds: selectedIds ?? this.selectedIds,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Riverpod controller managing contacts directory, filters, CRUD, archiving,
/// and multi-selection.
class ContactsController extends Notifier<ContactsDirectoryState> {
  int _loadSeq = 0;

  @override
  ContactsDirectoryState build() {
    Future.microtask(() {
      if (_loadSeq == 0 && ref.mounted) {
        refresh();
      }
    });
    return const ContactsDirectoryState(isLoading: true);
  }

  /// Reloads active contacts, filter metadata, and delivery counts.
  Future<void> refresh() async {
    final seq = ++_loadSeq;
    final keepAlive = ref.keepAlive();

    state = state.copyWith(isLoading: true, clearError: true);

    try {
      final contactRepo = ref.read(contactRepositoryProvider);
      final batchRepo = ref.read(importBatchRepositoryProvider);

      final activeFilter = state.filter;
      final groupTag = activeFilter is TagContactsFilter
          ? activeFilter.groupTag
          : null;
      final batchId = activeFilter is BatchContactsFilter
          ? activeFilter.batch.id
          : null;

      final contactsInitial = await contactRepo.getAll(
        groupTag: groupTag,
        importBatchId: batchId,
        searchQuery: state.searchQuery,
      );
      final tags = await contactRepo.getDistinctGroupTags();
      final batches = await batchRepo.getActiveBatches();
      final contactCounts = await contactRepo.getDeliveryCountsByContact();
      final batchCounts = await batchRepo.getDeliveryCountsByBatch();
      final allBatchSummaries = await batchRepo.getAllBatchStatistics();

      if (!ref.mounted || seq != _loadSeq) {
        return;
      }

      var nextFilter = activeFilter;
      var contacts = contactsInitial;

      // If the active tag or batch no longer exists after updates, reset to All.
      final filterVanished = switch (activeFilter) {
        AllContactsFilter() => false,
        TagContactsFilter(:final groupTag) => !tags.contains(groupTag),
        BatchContactsFilter(:final batch) => !batches.any(
          (b) => b.id == batch.id,
        ),
      };

      if (filterVanished) {
        nextFilter = const AllContactsFilter();
        contacts = await contactRepo.getAll(searchQuery: state.searchQuery);
        if (!ref.mounted || seq != _loadSeq) {
          return;
        }
      }

      state = state.copyWith(
        isLoading: false,
        contacts: contacts,
        groupTags: tags,
        activeBatches: batches,
        contactCounts: contactCounts,
        batchCounts: batchCounts,
        allBatchSummaries: allBatchSummaries,
        filter: nextFilter,
      );
    } catch (error, stackTrace) {
      if (!ref.mounted || seq != _loadSeq) {
        return;
      }
      state = state.copyWith(
        isLoading: false,
        error: AppException.from(error, stackTrace),
      );
    } finally {
      keepAlive.close();
    }
  }

  /// Updates the live search query and reloads matching contacts while
  /// preserving existing selections.
  Future<void> setSearchQuery(String query) async {
    if (query == state.searchQuery) {
      return;
    }
    state = state.copyWith(searchQuery: query);
    await refresh();
  }

  /// Switches the active filter chip and reloads matching contacts while
  /// preserving existing selections.
  Future<void> setFilter(ContactsFilter filter) async {
    if (filter == state.filter) {
      return;
    }
    state = state.copyWith(filter: filter);
    await refresh();
  }

  /// Toggles selection for an active [contactId] present in the visible list.
  void toggleSelection(int contactId) {
    final next = Set<int>.from(state.selectedIds);
    if (next.contains(contactId)) {
      next.remove(contactId);
    } else {
      final isVisibleActive = state.contacts.any(
        (c) => c.id == contactId && !c.isArchived,
      );
      if (!isVisibleActive) {
        return;
      }
      next.add(contactId);
    }
    state = state.copyWith(selectedIds: Set<int>.unmodifiable(next));
  }

  /// Adds all active contacts currently matching the filter to [selectedIds].
  void selectAllFiltered() {
    final next = Set<int>.from(state.selectedIds);
    for (final contact in state.contacts) {
      if (contact.id != null && !contact.isArchived) {
        next.add(contact.id!);
      }
    }
    state = state.copyWith(selectedIds: Set<int>.unmodifiable(next));
  }

  /// Clears all selected contact IDs across all filters.
  void deselectAll() {
    if (state.selectedIds.isEmpty) {
      return;
    }
    state = state.copyWith(selectedIds: const {});
  }

  /// Adds a contact validated with `PhoneNormalizer`, restoring any archived match.
  Future<Contact> addContact({
    required String rawPhone,
    String name = '',
    String groupTag = '',
  }) async {
    final saved = await ref
        .read(contactRepositoryProvider)
        .addOrRestore(rawPhone: rawPhone, name: name, groupTag: groupTag);
    await refresh();
    return saved;
  }

  /// Validates and updates an existing contact.
  Future<Contact> editContact({
    required Contact existing,
    required String rawPhone,
    required String name,
    required String groupTag,
  }) async {
    final updated = await ref
        .read(contactRepositoryProvider)
        .updateValidated(
          existing: existing,
          rawPhone: rawPhone,
          name: name,
          groupTag: groupTag,
        );
    await refresh();
    return updated;
  }

  /// Soft-deletes (archives) a single contact and removes it from selection.
  Future<void> archiveContact(int contactId) async {
    await ref.read(contactRepositoryProvider).archive(contactId);
    if (state.selectedIds.contains(contactId)) {
      final next = Set<int>.from(state.selectedIds)..remove(contactId);
      state = state.copyWith(selectedIds: Set<int>.unmodifiable(next));
    }
    await refresh();
  }

  /// Soft-deletes all active contacts in [batchId] and prunes archived IDs
  /// from [selectedIds].
  Future<void> archiveBatch(int batchId) async {
    final repo = ref.read(contactRepositoryProvider);
    await repo.archiveByBatch(batchId);
    if (state.selectedIds.isNotEmpty) {
      final activeContacts = await repo.getAll();
      final activeIds = activeContacts.map((c) => c.id!).toSet();
      state = state.copyWith(
        selectedIds: Set<int>.unmodifiable(
          state.selectedIds.intersection(activeIds),
        ),
      );
    }
    await refresh();
  }
}

/// Riverpod provider for [ContactsController].
final contactsControllerProvider =
    NotifierProvider<ContactsController, ContactsDirectoryState>(
      ContactsController.new,
    );
