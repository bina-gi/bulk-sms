import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_attempt.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';

/// Filter buckets for campaign detail recipient logs (`SPEC 3.6`, `3.7`).
enum CampaignLogFilter {
  all('All'),
  successful('Successful'),
  unsuccessful('Unsuccessful'),
  pending('Pending'),
  cancelled('Cancelled');

  const CampaignLogFilter(this.label);

  /// User-facing filter chip label.
  final String label;
}

/// Recipient send log paired with its 1-based [CampaignMessage.sequenceOrder].
class CampaignLogDetail {
  /// Creates a [CampaignLogDetail].
  const CampaignLogDetail({required this.log, required this.messageOrder});

  /// Persisted `send_logs` row (preserves phone/name snapshots for archived contacts).
  final SendLog log;

  /// One-based `campaign_messages.sequence_order`.
  final int messageOrder;
}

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

/// Summary of a campaign recovered from `running` state on app launch.
class RecoveredCampaign {
  /// Creates a [RecoveredCampaign].
  const RecoveredCampaign({
    required this.campaign,
    required this.interruptedCount,
    required this.pendingCount,
  });

  /// Recovered campaign (already transitioned to [CampaignStatus.paused]).
  final Campaign campaign;

  /// Number of `sending` rows converted to `failed` with `INTERRUPTED`.
  final int interruptedCount;

  /// Number of `pending` rows waiting for explicit Resume or Cancel.
  final int pendingCount;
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

  /// Queries [campaignId] recipient logs joined with message sequence order,
  /// filtered by [filter] and case-insensitive [searchQuery] on saved name or
  /// phone snapshot (so archived contacts remain visible).
  Future<List<CampaignLogDetail>> queryCampaignDetailLogs({
    required int campaignId,
    CampaignLogFilter filter = CampaignLogFilter.all,
    String searchQuery = '',
    int? limit,
    int? offset,
  }) {
    return guardDbCall('query campaign detail logs', () async {
      final db = await _appDatabase.database;
      final clauses = <String>['sl.campaign_id = ?'];
      final args = <Object?>[campaignId];

      switch (filter) {
        case CampaignLogFilter.all:
          break;
        case CampaignLogFilter.successful:
          clauses.add(
            "sl.status IN ('${SendLogStatus.sent.dbValue}', '${SendLogStatus.delivered.dbValue}')",
          );
        case CampaignLogFilter.unsuccessful:
          clauses.add('sl.status = ?');
          args.add(SendLogStatus.failed.dbValue);
        case CampaignLogFilter.pending:
          clauses.add(
            "sl.status IN ('${SendLogStatus.pending.dbValue}', '${SendLogStatus.sending.dbValue}')",
          );
        case CampaignLogFilter.cancelled:
          clauses.add('sl.status = ?');
          args.add(SendLogStatus.cancelled.dbValue);
      }

      final trimmed = searchQuery.trim().toLowerCase();
      if (trimmed.isNotEmpty) {
        final escaped = trimmed
            .replaceAll(r'\', r'\\')
            .replaceAll('%', r'\%')
            .replaceAll('_', r'\_');
        final pattern = '%$escaped%';
        clauses.add(
          "(LOWER(sl.name_snapshot) LIKE ? ESCAPE '\\' OR LOWER(sl.phone_snapshot) LIKE ? ESCAPE '\\')",
        );
        args.add(pattern);
        args.add(pattern);
      }

      final limitClause = limit != null
          ? ' LIMIT ?${offset != null ? ' OFFSET ?' : ''}'
          : '';
      if (limit != null) {
        args.add(limit);
        if (offset != null) {
          args.add(offset);
        }
      }

      final rows = await db.rawQuery('''
        SELECT sl.*, cm.sequence_order AS message_order
        FROM send_logs sl
        INNER JOIN campaign_messages cm ON cm.id = sl.message_id
        WHERE ${clauses.join(' AND ')}
        ORDER BY sl.id ASC$limitClause
        ''', args);

      return rows
          .map(
            (row) => CampaignLogDetail(
              log: SendLog.fromMap(row),
              messageOrder: (row['message_order'] as int?) ?? 1,
            ),
          )
          .toList(growable: false);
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

  /// Atomically resets selected `failed` rows in [campaignId] back to
  /// `pending` for manual retry (optionally switching SIM slot/subscription),
  /// and sets campaign status to `paused` ready for `QueueEngine`.
  Future<int> requeueFailedLogsForRetry({
    required int campaignId,
    required List<int> logIds,
    int? overrideSubscriptionId,
    int? overrideSlotIndex,
  }) {
    if (logIds.isEmpty) {
      return Future.value(0);
    }
    return guardDbCall('requeue failed logs for retry', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        var totalUpdated = 0;
        const chunkSize = 900;
        for (var offset = 0; offset < logIds.length; offset += chunkSize) {
          final chunk = logIds.sublist(
            offset,
            offset + chunkSize > logIds.length
                ? logIds.length
                : offset + chunkSize,
          );
          final placeholders = List.filled(chunk.length, '?').join(',');
          final values = <String, Object?>{
            'status': SendLogStatus.pending.dbValue,
            'error_code': null,
            'sent_at': null,
            if (overrideSubscriptionId != null)
              'sim_subscription_id': overrideSubscriptionId,
            if (overrideSlotIndex != null) 'sim_slot_index': overrideSlotIndex,
          };
          totalUpdated += await txn.update(
            'send_logs',
            values,
            where: 'campaign_id = ? AND status = ? AND id IN ($placeholders)',
            whereArgs: [campaignId, SendLogStatus.failed.dbValue, ...chunk],
          );
        }

        if (totalUpdated > 0) {
          await txn.update(
            'campaigns',
            {'status': CampaignStatus.paused.dbValue},
            where: 'id = ?',
            whereArgs: [campaignId],
          );
        }
        return totalUpdated;
      });
    });
  }

  /// Atomically cancels all remaining `pending` rows in [campaignId] and marks
  /// the campaign `cancelled`.
  Future<void> cancelCampaignAtomically(int campaignId) {
    return guardDbCall('cancel campaign atomically', () async {
      final db = await _appDatabase.database;
      await db.transaction((txn) async {
        await txn.update(
          'send_logs',
          {'status': SendLogStatus.cancelled.dbValue},
          where: 'campaign_id = ? AND status = ?',
          whereArgs: [campaignId, SendLogStatus.pending.dbValue],
        );
        await txn.update(
          'campaigns',
          {'status': CampaignStatus.cancelled.dbValue},
          where: 'id = ?',
          whereArgs: [campaignId],
        );
      });
    });
  }

  /// Recovers any campaigns left `running` and any `sending`/`pending` rows
  /// interrupted by app swipe-away or crash (`SPEC 4.2`, `DECISIONS.md #1, #6`).
  ///
  /// - Any `send_logs` stuck in `sending` -> `failed` (`INTERRUPTED`)
  /// - Any `send_attempts` stuck in `pending` -> `failed` (`INTERRUPTED`)
  /// - Any `campaigns` in `running` -> `paused`
  Future<List<RecoveredCampaign>> recoverInterruptedOnLaunch({
    required int recoveredAt,
  }) {
    return guardDbCall('recover interrupted campaigns on launch', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        final sendingCountsRows = await txn.rawQuery(
          '''
          SELECT campaign_id, COUNT(*) AS interrupted_count
          FROM send_logs
          WHERE status = ?
          GROUP BY campaign_id
          ''',
          [SendLogStatus.sending.dbValue],
        );
        final interruptedByCampaign = <int, int>{
          for (final row in sendingCountsRows)
            row['campaign_id']! as int: (row['interrupted_count'] as int?) ?? 0,
        };

        await txn.rawUpdate(
          '''
          UPDATE send_logs
          SET status = ?,
              error_code = ?,
              sent_at = COALESCE(sent_at, ?)
          WHERE status = ?
          ''',
          [
            SendLogStatus.failed.dbValue,
            SmsErrorCode.interrupted.dbValue,
            recoveredAt,
            SendLogStatus.sending.dbValue,
          ],
        );

        await txn.update(
          'send_attempts',
          {
            'result': SendAttemptResult.failed.dbValue,
            'error_code': SmsErrorCode.interrupted.dbValue,
            'finished_at': recoveredAt,
          },
          where: 'result = ?',
          whereArgs: [SendAttemptResult.pending.dbValue],
        );

        final runningRows = await txn.query(
          'campaigns',
          where: 'status = ?',
          whereArgs: [CampaignStatus.running.dbValue],
          orderBy: 'created_at DESC, id DESC',
        );
        if (runningRows.isEmpty) {
          return const [];
        }

        await txn.update(
          'campaigns',
          {'status': CampaignStatus.paused.dbValue},
          where: 'status = ?',
          whereArgs: [CampaignStatus.running.dbValue],
        );

        final recovered = <RecoveredCampaign>[];
        for (final row in runningRows) {
          final campaign = Campaign.fromMap(
            row,
          ).copyWith(status: CampaignStatus.paused);
          final pendingRows = await txn.rawQuery(
            '''
            SELECT COUNT(*) AS pending_count
            FROM send_logs
            WHERE campaign_id = ? AND status = ?
            ''',
            [campaign.id, SendLogStatus.pending.dbValue],
          );
          final pendingCount =
              (pendingRows.first['pending_count'] as int?) ?? 0;
          recovered.add(
            RecoveredCampaign(
              campaign: campaign,
              interruptedCount: interruptedByCampaign[campaign.id!] ?? 0,
              pendingCount: pendingCount,
            ),
          );
        }

        return recovered;
      });
    });
  }

  /// Atomically transitions [logId] from `pending` to `sending` and inserts a
  /// new `pending` [SendAttempt] BEFORE invoking native `sendSms`.
  ///
  /// Returns `null` if [logId] was no longer `pending` (preventing duplicate
  /// dispatch).
  Future<SendAttempt?> claimPendingForSending(
    int logId, {
    required int simSubscriptionId,
    required int simSlotIndex,
    required int dispatchedAt,
  }) {
    return guardDbCall('claim pending log for sending', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        final updated = await txn.update(
          'send_logs',
          {
            'status': SendLogStatus.sending.dbValue,
            'error_code': null,
            'sim_subscription_id': simSubscriptionId,
            'sim_slot_index': simSlotIndex,
          },
          where: 'id = ? AND status = ?',
          whereArgs: [logId, SendLogStatus.pending.dbValue],
        );
        if (updated == 0) {
          return null;
        }
        final attempt = SendAttempt(
          logId: logId,
          dispatchedAt: dispatchedAt,
          subscriptionId: simSubscriptionId,
          result: SendAttemptResult.pending,
        );
        final attemptId = await txn.insert('send_attempts', attempt.toMap());
        return attempt.copyWith(id: attemptId);
      });
    });
  }

  /// Marks an attempt/log as `failed` with `TIMEOUT` ONLY if the attempt is
  /// still `pending` at the moment the 30-second timeout fires.
  Future<bool> markAttemptTimedOutIfPending({
    required int logId,
    required int attemptId,
    required int finishedAt,
  }) {
    return guardDbCall('mark attempt timed out', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        final attemptRows = await txn.query(
          'send_attempts',
          where: 'id = ? AND log_id = ?',
          whereArgs: [attemptId, logId],
          limit: 1,
        );
        if (attemptRows.isEmpty) {
          return false;
        }
        final attempt = SendAttempt.fromMap(attemptRows.first);
        if (attempt.result != SendAttemptResult.pending) {
          return false;
        }

        await txn.update(
          'send_attempts',
          {
            'result': SendAttemptResult.failed.dbValue,
            'error_code': SmsErrorCode.timeout.dbValue,
            'finished_at': finishedAt,
          },
          where: 'id = ?',
          whereArgs: [attemptId],
        );

        await txn.update(
          'send_logs',
          {
            'status': SendLogStatus.failed.dbValue,
            'error_code': SmsErrorCode.timeout.dbValue,
            'sent_at': finishedAt,
          },
          where: 'id = ? AND status = ?',
          whereArgs: [logId, SendLogStatus.sending.dbValue],
        );
        return true;
      });
    });
  }

  /// Idempotently reconciles a native `sent`, `delivered`, or `failed` event
  /// against both `send_attempts` and `send_logs`.
  ///
  /// Allows a late `sent` to correct `failed/TIMEOUT` -> `sent`, and `delivered`
  /// to upgrade `sent` -> `delivered`, while ignoring duplicates or stale attempts.
  Future<bool> applyNativeEvent({
    required int logId,
    required int attemptId,
    required SmsEventStatus status,
    SmsErrorCode? errorCode,
    required int finishedAt,
  }) {
    return guardDbCall('apply native SMS event', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        final attemptRows = await txn.query(
          'send_attempts',
          where: 'id = ? AND log_id = ?',
          whereArgs: [attemptId, logId],
          limit: 1,
        );
        if (attemptRows.isEmpty) {
          return false;
        }
        final attempt = SendAttempt.fromMap(attemptRows.first);

        final latestRows = await txn.query(
          'send_attempts',
          columns: ['id'],
          where: 'log_id = ?',
          whereArgs: [logId],
          orderBy: 'id DESC',
          limit: 1,
        );
        final isLatestAttempt =
            latestRows.isNotEmpty &&
            (latestRows.first['id'] as int) == attemptId;

        final isTimedOutFailure =
            attempt.result == SendAttemptResult.failed &&
            attempt.errorCode == SmsErrorCode.timeout;

        switch (status) {
          case SmsEventStatus.sent:
            if (attempt.result != SendAttemptResult.pending &&
                !isTimedOutFailure) {
              return false;
            }
            await txn.update(
              'send_attempts',
              {
                'result': SendAttemptResult.sent.dbValue,
                'error_code': null,
                'finished_at': finishedAt,
              },
              where: 'id = ?',
              whereArgs: [attemptId],
            );
            if (isLatestAttempt) {
              await txn.rawUpdate(
                '''
                UPDATE send_logs
                SET status = ?,
                    error_code = NULL,
                    sent_at = COALESCE(sent_at, ?)
                WHERE id = ?
                  AND (status = ? OR (status = ? AND error_code = ?))
                ''',
                [
                  SendLogStatus.sent.dbValue,
                  finishedAt,
                  logId,
                  SendLogStatus.sending.dbValue,
                  SendLogStatus.failed.dbValue,
                  SmsErrorCode.timeout.dbValue,
                ],
              );
            }
            return true;

          case SmsEventStatus.delivered:
            if (attempt.result != SendAttemptResult.pending &&
                attempt.result != SendAttemptResult.sent &&
                !isTimedOutFailure) {
              return false;
            }
            await txn.update(
              'send_attempts',
              {
                'result': SendAttemptResult.delivered.dbValue,
                'error_code': null,
                'finished_at': attempt.finishedAt ?? finishedAt,
              },
              where: 'id = ?',
              whereArgs: [attemptId],
            );
            if (isLatestAttempt) {
              await txn.rawUpdate(
                '''
                UPDATE send_logs
                SET status = ?,
                    error_code = NULL,
                    sent_at = COALESCE(sent_at, ?)
                WHERE id = ?
                  AND (status IN (?, ?) OR (status = ? AND error_code = ?))
                ''',
                [
                  SendLogStatus.delivered.dbValue,
                  finishedAt,
                  logId,
                  SendLogStatus.sending.dbValue,
                  SendLogStatus.sent.dbValue,
                  SendLogStatus.failed.dbValue,
                  SmsErrorCode.timeout.dbValue,
                ],
              );
            }
            return true;

          case SmsEventStatus.failed:
            if (attempt.result != SendAttemptResult.pending) {
              return false;
            }
            final resolvedError = errorCode ?? SmsErrorCode.genericFailure;
            await txn.update(
              'send_attempts',
              {
                'result': SendAttemptResult.failed.dbValue,
                'error_code': resolvedError.dbValue,
                'finished_at': finishedAt,
              },
              where: 'id = ?',
              whereArgs: [attemptId],
            );
            if (isLatestAttempt) {
              await txn.update(
                'send_logs',
                {
                  'status': SendLogStatus.failed.dbValue,
                  'error_code': resolvedError.dbValue,
                  'sent_at': finishedAt,
                },
                where: 'id = ? AND status = ?',
                whereArgs: [logId, SendLogStatus.sending.dbValue],
              );
            }
            return true;
        }
      });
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
