import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/features/contacts/models/import_batch.dart';
import 'package:sqflite/sqflite.dart';

/// Query-aggregated delivery statistics for a single [ImportBatch], including
/// archived contacts so historical batch stats remain accurate.
class BatchDeliverySummary {
  /// Creates a [BatchDeliverySummary].
  const BatchDeliverySummary({
    required this.batch,
    required this.activeContactCount,
    required this.sentCount,
    required this.successfulCount,
  });

  /// Persisted import batch record.
  final ImportBatch batch;

  /// Number of currently active (non-archived) contacts in this batch.
  final int activeContactCount;

  /// Total attempted SMS count (`sending`, `sent`, `delivered`, `failed`) across
  /// all contacts imported in this batch (including archived contacts).
  final int sentCount;

  /// Total successful SMS count (`sent` or `delivered`) across all contacts
  /// imported in this batch (including archived contacts).
  final int successfulCount;
}

/// Repository for [ImportBatch] records and batch-level delivery statistics.
class ImportBatchRepository {
  /// Creates an [ImportBatchRepository].
  const ImportBatchRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Inserts a new [batch] and returns the persisted record with its ID.
  Future<ImportBatch> insert(ImportBatch batch, {DatabaseExecutor? executor}) {
    return guardDbCall('insert import batch', () async {
      final db = executor ?? await _appDatabase.database;
      final id = await db.insert('import_batches', batch.toMap());
      return batch.copyWith(id: id);
    });
  }

  /// Finds an import batch by [id], or returns `null` if not found.
  Future<ImportBatch?> findById(int id) {
    return guardDbCall('find import batch by id', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'import_batches',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return ImportBatch.fromMap(rows.first);
    });
  }

  /// Lists import batches that still have at least one active (non-archived) contact.
  Future<List<ImportBatch>> getActiveBatches() {
    return guardDbCall('list active import batches', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery('''
        SELECT DISTINCT ib.*
        FROM import_batches ib
        INNER JOIN contacts c ON c.import_batch_id = ib.id
        WHERE c.deleted_at IS NULL
        ORDER BY ib.created_at DESC, ib.id DESC
        ''');
      return rows.map(ImportBatch.fromMap).toList(growable: false);
    });
  }

  /// Lists all import batches ordered newest-first.
  Future<List<ImportBatch>> getAll() {
    return guardDbCall('list import batches', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'import_batches',
        orderBy: 'created_at DESC, id DESC',
      );
      return rows.map(ImportBatch.fromMap).toList(growable: false);
    });
  }

  /// Updates the [importedCount] for batch [id].
  Future<int> updateImportedCount(
    int id,
    int importedCount, {
    DatabaseExecutor? executor,
  }) {
    return guardDbCall('update import batch count', () async {
      final db = executor ?? await _appDatabase.database;
      return db.update(
        'import_batches',
        {'imported_count': importedCount},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  /// Computes sent and successful (`sent` or `delivered`) counts keyed by batch ID.
  Future<Map<int, DeliveryCounts>> getDeliveryCountsByBatch() {
    return guardDbCall('compute delivery counts per batch', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery('''
        SELECT
          c.import_batch_id AS batch_id,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sending', 'sent', 'delivered', 'failed') THEN 1
            ELSE 0
          END), 0) AS sent_count,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sent', 'delivered') THEN 1
            ELSE 0
          END), 0) AS successful_count
        FROM contacts c
        LEFT JOIN send_logs sl ON sl.contact_id = c.id
        WHERE c.import_batch_id IS NOT NULL
        GROUP BY c.import_batch_id
        ''');
      return {
        for (final row in rows)
          row['batch_id']! as int: DeliveryCounts(
            sentCount: (row['sent_count'] as int?) ?? 0,
            successfulCount: (row['successful_count'] as int?) ?? 0,
          ),
      };
    });
  }

  /// Computes sent and successful (`sent` or `delivered`) counts for [batchId],
  /// including archived contacts so history stays intact.
  Future<DeliveryCounts> getDeliveryCounts(int batchId) {
    return guardDbCall('compute batch delivery counts', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery(
        '''
        SELECT
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sending', 'sent', 'delivered', 'failed') THEN 1
            ELSE 0
          END), 0) AS sent_count,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sent', 'delivered') THEN 1
            ELSE 0
          END), 0) AS successful_count
        FROM contacts c
        LEFT JOIN send_logs sl ON sl.contact_id = c.id
        WHERE c.import_batch_id = ?
        ''',
        [batchId],
      );
      final row = rows.first;
      return DeliveryCounts(
        sentCount: (row['sent_count'] as int?) ?? 0,
        successfulCount: (row['successful_count'] as int?) ?? 0,
      );
    });
  }

  /// Queries all import batches (even if all contacts were later archived) with
  /// active contact count plus live `sent` and `successful` counts from
  /// `send_logs`.
  Future<List<BatchDeliverySummary>> getAllBatchStatistics() {
    return guardDbCall('list all import batch delivery statistics', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery('''
        SELECT
          ib.*,
          COUNT(DISTINCT CASE
            WHEN c.id IS NOT NULL AND c.deleted_at IS NULL THEN c.id
          END) AS active_contact_count,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sending', 'sent', 'delivered', 'failed') THEN 1
            ELSE 0
          END), 0) AS sent_count,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sent', 'delivered') THEN 1
            ELSE 0
          END), 0) AS successful_count
        FROM import_batches ib
        LEFT JOIN contacts c ON c.import_batch_id = ib.id
        LEFT JOIN send_logs sl ON sl.contact_id = c.id
        GROUP BY ib.id
        ORDER BY ib.created_at DESC, ib.id DESC
        ''');

      return rows
          .map(
            (row) => BatchDeliverySummary(
              batch: ImportBatch.fromMap(row),
              activeContactCount: (row['active_contact_count'] as int?) ?? 0,
              sentCount: (row['sent_count'] as int?) ?? 0,
              successfulCount: (row['successful_count'] as int?) ?? 0,
            ),
          )
          .toList(growable: false);
    });
  }
}
