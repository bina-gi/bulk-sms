import 'package:bulk_sms/core/database/db_enum.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';

/// Outcome of an individual SMS dispatch attempt.
enum SendAttemptResult {
  pending('pending'),
  sent('sent'),
  delivered('delivered'),
  failed('failed'),
  cancelled('cancelled');

  const SendAttemptResult(this.dbValue);

  /// String value persisted in SQLite.
  final String dbValue;

  /// Parses a [SendAttemptResult] from its persisted SQLite string.
  static SendAttemptResult fromDbValue(String raw) => enumFromDbValue(
    SendAttemptResult.values,
    raw,
    (value) => value.dbValue,
    fieldName: 'result',
  );
}

/// Individual dispatch attempt recorded for rate-cap tracking and retry auditing.
class SendAttempt {
  /// Creates a [SendAttempt].
  const SendAttempt({
    this.id,
    required this.logId,
    required this.dispatchedAt,
    this.subscriptionId,
    this.finishedAt,
    this.result = SendAttemptResult.pending,
    this.errorCode,
  });

  /// Auto-increment primary key.
  final int? id;

  /// Parent [SendLog] ID.
  final int logId;

  /// Dispatch timestamp in Unix epoch milliseconds (indexed).
  final int dispatchedAt;

  /// Android SIM subscription ID used for this attempt.
  final int? subscriptionId;

  /// Completion timestamp in Unix epoch milliseconds, or `null` while pending.
  final int? finishedAt;

  /// Attempt outcome.
  final SendAttemptResult result;

  /// Error code when [result] is [SendAttemptResult.failed].
  final SmsErrorCode? errorCode;

  /// Reconstructs a [SendAttempt] from a SQLite row map.
  factory SendAttempt.fromMap(Map<String, Object?> map) {
    final rawError = map['error_code'] as String?;
    return SendAttempt(
      id: map['id'] as int?,
      logId: map['log_id']! as int,
      dispatchedAt: map['dispatched_at']! as int,
      subscriptionId: map['subscription_id'] as int?,
      finishedAt: map['finished_at'] as int?,
      result: SendAttemptResult.fromDbValue(map['result']! as String),
      errorCode: rawError != null ? SmsErrorCode.fromDbValue(rawError) : null,
    );
  }

  /// Serializes this send attempt into a SQLite column map.
  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'log_id': logId,
    'dispatched_at': dispatchedAt,
    'subscription_id': subscriptionId,
    'finished_at': finishedAt,
    'result': result.dbValue,
    'error_code': errorCode?.dbValue,
  };

  /// Returns a copy with updated fields.
  SendAttempt copyWith({
    int? id,
    int? logId,
    int? dispatchedAt,
    int? subscriptionId,
    int? finishedAt,
    SendAttemptResult? result,
    SmsErrorCode? errorCode,
    bool clearErrorCode = false,
  }) {
    return SendAttempt(
      id: id ?? this.id,
      logId: logId ?? this.logId,
      dispatchedAt: dispatchedAt ?? this.dispatchedAt,
      subscriptionId: subscriptionId ?? this.subscriptionId,
      finishedAt: finishedAt ?? this.finishedAt,
      result: result ?? this.result,
      errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SendAttempt &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          logId == other.logId &&
          dispatchedAt == other.dispatchedAt &&
          subscriptionId == other.subscriptionId &&
          finishedAt == other.finishedAt &&
          result == other.result &&
          errorCode == other.errorCode;

  @override
  int get hashCode => Object.hash(
    id,
    logId,
    dispatchedAt,
    subscriptionId,
    finishedAt,
    result,
    errorCode,
  );
}
