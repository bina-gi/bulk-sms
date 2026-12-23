import 'package:bulk_sms/core/database/database_providers.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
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
    this.filter = const AllContactsFilter(),
    this.searchQuery = '',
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

  /// Currently selected filter chip.
  final ContactsFilter filter;

  /// Live search text applied to name and phone number.
  final String searchQuery;

  /// Most recent directory load error, if any.
  final AppException? error;

  /// Returns a copy with updated fields.
  ContactsDirectoryState copyWith({
    bool? isLoading,
    List<Contact>? contacts,
    List<String>? groupTags,
    List<ImportBatch>? activeBatches,
    Map<int, DeliveryCounts>? contactCounts,
    Map<int, DeliveryCounts>? batchCounts,
    ContactsFilter? filter,
    String? searchQuery,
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
      filter: filter ?? this.filter,
      searchQuery: searchQuery ?? this.searchQuery,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Riverpod controller managing contact directory queries, search, and filters.
class ContactsController extends Notifier<ContactsDirectoryState> {
  int _loadSeq = 0;

  @override
  ContactsDirectoryState build() {
    Future.microtask(refresh);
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

      final results = await Future.wait([
        contactRepo.getAll(
          groupTag: groupTag,
          importBatchId: batchId,
          searchQuery: state.searchQuery,
        ),
        contactRepo.getDistinctGroupTags(),
        batchRepo.getActiveBatches(),
        contactRepo.getDeliveryCountsByContact(),
        batchRepo.getDeliveryCountsByBatch(),
      ]);

      if (!ref.mounted || seq != _loadSeq) {
        return;
      }

      var nextFilter = activeFilter;
      final batches = results[2] as List<ImportBatch>;
      final tags = results[1] as List<String>;
      var contacts = results[0] as List<Contact>;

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
        contactCounts: results[3] as Map<int, DeliveryCounts>,
        batchCounts: results[4] as Map<int, DeliveryCounts>,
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

  /// Updates the live search query and reloads matching contacts.
  Future<void> setSearchQuery(String query) async {
    if (query == state.searchQuery) {
      return;
    }
    state = state.copyWith(searchQuery: query);
    await refresh();
  }

  /// Switches the active filter chip and reloads matching contacts.
  Future<void> setFilter(ContactsFilter filter) async {
    if (filter == state.filter) {
      return;
    }
    state = state.copyWith(filter: filter);
    await refresh();
  }
}

/// Riverpod provider for [ContactsController].
final contactsControllerProvider =
    NotifierProvider<ContactsController, ContactsDirectoryState>(
      ContactsController.new,
    );
