import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/features/campaigns/models/send_attempt.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';

/// Repository for [SendAttempt] records and daily send-cap queries.
class SendAttemptRepository {
  /// Creates a [SendAttemptRepository].
  const SendAttemptRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Inserts a new [attempt] and returns it with its assigned ID.
  Future<SendAttempt> insert(SendAttempt attempt) {
    return guardDbCall('insert send attempt', () async {
      final db = await _appDatabase.database;
      final id = await db.insert('send_attempts', attempt.toMap());
      return attempt.copyWith(id: id);
    });
  }

  /// Finds a send attempt by [id], or returns `null` if not found.
  Future<SendAttempt?> findById(int id) {
    return guardDbCall('find send attempt by id', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'send_attempts',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return SendAttempt.fromMap(rows.first);
    });
  }

  /// Lists all attempts for [logId] ordered oldest-first.
  Future<List<SendAttempt>> findByLogId(int logId) {
    return guardDbCall('list send attempts for log', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'send_attempts',
        where: 'log_id = ?',
        whereArgs: [logId],
        orderBy: 'dispatched_at ASC, id ASC',
      );
      return rows.map(SendAttempt.fromMap).toList(growable: false);
    });
  }

  /// Updates an attempt upon completion with [finishedAt], [result], and
  /// optional [errorCode].
  Future<int> completeAttempt(
    int id, {
    required int finishedAt,
    required SendAttemptResult result,
    SmsErrorCode? errorCode,
  }) {
    return guardDbCall('complete send attempt', () async {
      final db = await _appDatabase.database;
      return db.update(
        'send_attempts',
        {
          'finished_at': finishedAt,
          'result': result.dbValue,
          'error_code': errorCode?.dbValue,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  /// Counts attempts dispatched in `[startMs, endMs)` (for daily cap checks).
  Future<int> countDispatchedBetween(int startMs, int endMs) {
    return guardDbCall('count dispatched send attempts', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery(
        '''
        SELECT COUNT(*) AS attempt_count
        FROM send_attempts
        WHERE dispatched_at >= ? AND dispatched_at < ?
        ''',
        [startMs, endMs],
      );
      return (rows.first['attempt_count'] as int?) ?? 0;
    });
  }
}
