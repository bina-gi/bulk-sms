import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:sqflite/sqflite.dart';

/// Lightweight projection of an existing contact row for deduplication.
typedef ExistingContactRef = ({int id, bool isArchived});

/// Repository for local [Contact] records.
///
/// Contacts are never hard-deleted; archiving sets `deleted_at` so send and
/// campaign history remain intact.
class ContactRepository {
  /// Creates a [ContactRepository].
  const ContactRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Inserts a single [contact] and returns it with its assigned ID.
  Future<Contact> insert(Contact contact) {
    return guardDbCall('insert contact', () async {
      final db = await _appDatabase.database;
      final id = await db.insert('contacts', contact.toMap());
      return contact.copyWith(id: id);
    });
  }

  /// Inserts multiple [contacts] in a single transaction batch.
  Future<void> insertBatch(List<Contact> contacts) {
    if (contacts.isEmpty) {
      return Future.value();
    }
    return guardDbCall('batch insert contacts', () async {
      final db = await _appDatabase.database;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final contact in contacts) {
          batch.insert('contacts', contact.toMap());
        }
        await batch.commit(noResult: true);
      });
    });
  }

  /// Finds a contact by [id], excluding archived contacts unless [includeDeleted].
  Future<Contact?> findById(int id, {bool includeDeleted = false}) {
    return guardDbCall('find contact by id', () async {
      final db = await _appDatabase.database;
      final where = includeDeleted ? 'id = ?' : 'id = ? AND deleted_at IS NULL';
      final rows = await db.query(
        'contacts',
        where: where,
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return Contact.fromMap(rows.first);
    });
  }

  /// Finds a contact by normalized [phoneNumber].
  Future<Contact?> findByPhoneNumber(
    String phoneNumber, {
    bool includeDeleted = false,
  }) {
    return guardDbCall('find contact by phone number', () async {
      final db = await _appDatabase.database;
      final where = includeDeleted
          ? 'phone_number = ?'
          : 'phone_number = ? AND deleted_at IS NULL';
      final rows = await db.query(
        'contacts',
        where: where,
        whereArgs: [phoneNumber],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return Contact.fromMap(rows.first);
    });
  }

  /// Queries contacts with optional filters for archive state, tag, batch, and search.
  Future<List<Contact>> getAll({
    bool includeDeleted = false,
    String? groupTag,
    int? importBatchId,
    String? searchQuery,
  }) {
    return guardDbCall('list contacts', () async {
      final db = await _appDatabase.database;
      final clauses = <String>[];
      final args = <Object?>[];

      if (!includeDeleted) {
        clauses.add('deleted_at IS NULL');
      }
      if (groupTag != null && groupTag.isNotEmpty) {
        clauses.add('group_tag = ?');
        args.add(groupTag);
      }
      if (importBatchId != null) {
        clauses.add('import_batch_id = ?');
        args.add(importBatchId);
      }
      if (searchQuery != null && searchQuery.trim().isNotEmpty) {
        final pattern = '%${searchQuery.trim()}%';
        clauses.add('(name LIKE ? OR phone_number LIKE ?)');
        args.add(pattern);
        args.add(pattern);
      }

      final rows = await db.query(
        'contacts',
        where: clauses.isEmpty ? null : clauses.join(' AND '),
        whereArgs: args.isEmpty ? null : args,
        orderBy: 'name ASC, id ASC',
      );
      return rows.map(Contact.fromMap).toList(growable: false);
    });
  }

  /// Updates an existing [contact] identified by `contact.id`.
  Future<int> update(Contact contact) {
    return guardDbCall('update contact', () async {
      final db = await _appDatabase.database;
      return db.update(
        'contacts',
        contact.toMap(),
        where: 'id = ?',
        whereArgs: [contact.id],
      );
    });
  }

  /// Soft-deletes (archives) contact [id] by setting `deleted_at`.
  Future<int> archive(int id, {int? deletedAtMs}) {
    return guardDbCall('archive contact', () async {
      final db = await _appDatabase.database;
      final timestamp = deletedAtMs ?? DateTime.now().millisecondsSinceEpoch;
      return db.update(
        'contacts',
        {'deleted_at': timestamp},
        where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [id],
      );
    });
  }

  /// Soft-deletes all active contacts belonging to [importBatchId].
  Future<int> archiveByBatch(int importBatchId, {int? deletedAtMs}) {
    return guardDbCall('archive contacts by batch', () async {
      final db = await _appDatabase.database;
      final timestamp = deletedAtMs ?? DateTime.now().millisecondsSinceEpoch;
      return db.update(
        'contacts',
        {'deleted_at': timestamp},
        where: 'import_batch_id = ? AND deleted_at IS NULL',
        whereArgs: [importBatchId],
      );
    });
  }

  /// Restores an archived contact [id] by clearing `deleted_at`.
  Future<int> restore(int id) {
    return guardDbCall('restore contact', () async {
      final db = await _appDatabase.database;
      return db.update(
        'contacts',
        {'deleted_at': null},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  /// Returns a lookup map of normalized `phone_number` -> [ExistingContactRef]
  /// across both active and archived contacts.
  Future<Map<String, ExistingContactRef>> getPhoneIndex({
    DatabaseExecutor? executor,
  }) {
    return guardDbCall('load contact phone index', () async {
      final db = executor ?? await _appDatabase.database;
      final rows = await db.query(
        'contacts',
        columns: ['id', 'phone_number', 'deleted_at'],
      );
      final index = <String, ExistingContactRef>{};
      for (final row in rows) {
        index[row['phone_number']! as String] = (
          id: row['id']! as int,
          isArchived: row['deleted_at'] != null,
        );
      }
      return index;
    });
  }

  /// Applies inserts, updates, and restores for an import batch using a
  /// single [DatabaseExecutor.batch] committed with `noResult: true`.
  Future<void> applyImportBatch(
    DatabaseExecutor executor, {
    required List<Contact> inserts,
    required List<({int id, int importBatchId, String name, String groupTag})>
    updates,
    required List<({int id, int importBatchId})> restores,
  }) {
    if (inserts.isEmpty && updates.isEmpty && restores.isEmpty) {
      return Future.value();
    }
    return guardDbCall('apply import batch operations', () async {
      final batch = executor.batch();
      for (final contact in inserts) {
        batch.insert('contacts', contact.toMap());
      }
      for (final update in updates) {
        batch.update(
          'contacts',
          {
            'import_batch_id': update.importBatchId,
            'name': update.name,
            'group_tag': update.groupTag,
            'deleted_at': null,
          },
          where: 'id = ?',
          whereArgs: [update.id],
        );
      }
      for (final restore in restores) {
        batch.update(
          'contacts',
          {'import_batch_id': restore.importBatchId, 'deleted_at': null},
          where: 'id = ?',
          whereArgs: [restore.id],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Computes sent and successful (`sent` or `delivered`) counts for [contactId].
  Future<DeliveryCounts> getDeliveryCounts(int contactId) {
    return guardDbCall('compute contact delivery counts', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery(
        '''
        SELECT
          COALESCE(SUM(CASE
            WHEN status IN ('sending', 'sent', 'delivered', 'failed') THEN 1
            ELSE 0
          END), 0) AS sent_count,
          COALESCE(SUM(CASE
            WHEN status IN ('sent', 'delivered') THEN 1
            ELSE 0
          END), 0) AS successful_count
        FROM send_logs
        WHERE contact_id = ?
        ''',
        [contactId],
      );
      final row = rows.first;
      return DeliveryCounts(
        sentCount: (row['sent_count'] as int?) ?? 0,
        successfulCount: (row['successful_count'] as int?) ?? 0,
      );
    });
  }
}
