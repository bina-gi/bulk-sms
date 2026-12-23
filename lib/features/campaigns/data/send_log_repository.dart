import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';

/// Per-campaign aggregated log counts by status bucket.
class CampaignLogCounts {
  /// Creates a [CampaignLogCounts] summary.
  const CampaignLogCounts({
    this.total = 0,
    this.pending = 0,
    this.sending = 0,
    this.successful = 0,
    this.failed = 0,
    this.cancelled = 0,
  });

  /// Total log rows in the campaign.
  final int total;

  /// Rows waiting to be sent.
  final int pending;

  /// Rows currently in flight.
  final int sending;

  /// Rows with status `sent` or `delivered`.
  final int successful;

  /// Rows with status `failed`.
  final int failed;

  /// Rows with status `cancelled`.
  final int cancelled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CampaignLogCounts &&
          runtimeType == other.runtimeType &&
          total == other.total &&
          pending == other.pending &&
          sending == other.sending &&
          successful == other.successful &&
          failed == other.failed &&
          cancelled == other.cancelled;

  @override
  int get hashCode =>
      Object.hash(total, pending, sending, successful, failed, cancelled);
}

/// Repository for [SendLog] dispatch queue and delivery rows.
class SendLogRepository {
  /// Creates a [SendLogRepository].
  const SendLogRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Inserts a single [log] row and returns it with its assigned ID.
  Future<SendLog> insert(SendLog log) {
    return guardDbCall('insert send log', () async {
      final db = await _appDatabase.database;
      final id = await db.insert('send_logs', log.toMap());
      return log.copyWith(id: id);
    });
  }

  /// Inserts multiple [logs] in a single transaction batch.
  Future<void> insertAll(List<SendLog> logs) {
    if (logs.isEmpty) {
      return Future.value();
    }
    return guardDbCall('batch insert send logs', () async {
      final db = await _appDatabase.database;
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final log in logs) {
          batch.insert('send_logs', log.toMap());
        }
        await batch.commit(noResult: true);
      });
    });
  }

  /// Finds a send log by [id], or returns `null` if not found.
  Future<SendLog?> findById(int id) {
    return guardDbCall('find send log by id', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'send_logs',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return SendLog.fromMap(rows.first);
    });
  }

  /// Lists send logs for [campaignId], optionally filtered by [status].
  Future<List<SendLog>> findByCampaign(
    int campaignId, {
    SendLogStatus? status,
  }) {
    return guardDbCall('list send logs for campaign', () async {
      final db = await _appDatabase.database;
      final where = status != null
          ? 'campaign_id = ? AND status = ?'
          : 'campaign_id = ?';
      final whereArgs = status != null
          ? [campaignId, status.dbValue]
          : [campaignId];
      final rows = await db.query(
        'send_logs',
        where: where,
        whereArgs: whereArgs,
        orderBy: 'id ASC',
      );
      return rows.map(SendLog.fromMap).toList(growable: false);
    });
  }

  /// Returns the next `pending` send log for [campaignId], or `null` if done.
  Future<SendLog?> findNextPending(int campaignId) {
    return guardDbCall('find next pending send log', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'send_logs',
        where: 'campaign_id = ? AND status = ?',
        whereArgs: [campaignId, SendLogStatus.pending.dbValue],
        orderBy: 'id ASC',
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return SendLog.fromMap(rows.first);
    });
  }

  /// Updates [status] and optional error/SIM/timestamp metadata for log [id].
  Future<int> updateStatus(
    int id, {
    required SendLogStatus status,
    SmsErrorCode? errorCode,
    int? sentAt,
    int? simSubscriptionId,
    int? simSlotIndex,
  }) {
    return guardDbCall('update send log status', () async {
      final db = await _appDatabase.database;
      return db.update(
        'send_logs',
        {
          'status': status.dbValue,
          'error_code': errorCode?.dbValue,
          if (sentAt != null) 'sent_at': sentAt,
          if (simSubscriptionId != null)
            'sim_subscription_id': simSubscriptionId,
          if (simSlotIndex != null) 'sim_slot_index': simSlotIndex,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  /// Marks any in-flight `sending` rows for [campaignId] as `failed` with
  /// `INTERRUPTED` (per DECISIONS.md #6: never auto-resend interrupted rows).
  Future<int> markSendingAsInterrupted(int campaignId) {
    return guardDbCall('mark sending logs as interrupted', () async {
      final db = await _appDatabase.database;
      return db.update(
        'send_logs',
        {
          'status': SendLogStatus.failed.dbValue,
          'error_code': SmsErrorCode.interrupted.dbValue,
        },
        where: 'campaign_id = ? AND status = ?',
        whereArgs: [campaignId, SendLogStatus.sending.dbValue],
      );
    });
  }

  /// Marks remaining `pending` rows in [campaignId] as `cancelled`.
  Future<int> cancelRemainingPending(int campaignId) {
    return guardDbCall('cancel remaining pending logs', () async {
      final db = await _appDatabase.database;
      return db.update(
        'send_logs',
        {'status': SendLogStatus.cancelled.dbValue},
        where: 'campaign_id = ? AND status = ?',
        whereArgs: [campaignId, SendLogStatus.pending.dbValue],
      );
    });
  }

  /// Aggregates status counts for [campaignId].
  Future<CampaignLogCounts> getCampaignCounts(int campaignId) {
    return guardDbCall('compute campaign log counts', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery(
        '''
        SELECT
          COUNT(*) AS total,
          COALESCE(SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END), 0) AS pending_count,
          COALESCE(SUM(CASE WHEN status = 'sending' THEN 1 ELSE 0 END), 0) AS sending_count,
          COALESCE(SUM(CASE WHEN status IN ('sent', 'delivered') THEN 1 ELSE 0 END), 0) AS successful_count,
          COALESCE(SUM(CASE WHEN status = 'failed' THEN 1 ELSE 0 END), 0) AS failed_count,
          COALESCE(SUM(CASE WHEN status = 'cancelled' THEN 1 ELSE 0 END), 0) AS cancelled_count
        FROM send_logs
        WHERE campaign_id = ?
        ''',
        [campaignId],
      );
      final row = rows.first;
      return CampaignLogCounts(
        total: (row['total'] as int?) ?? 0,
        pending: (row['pending_count'] as int?) ?? 0,
        sending: (row['sending_count'] as int?) ?? 0,
        successful: (row['successful_count'] as int?) ?? 0,
        failed: (row['failed_count'] as int?) ?? 0,
        cancelled: (row['cancelled_count'] as int?) ?? 0,
      );
    });
  }
}
