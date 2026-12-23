import 'package:bulk_sms/core/database/db_enum.dart';
import 'package:bulk_sms/features/campaigns/models/sms_error_code.dart';

/// Delivery state for a single `(contact x message)` dispatch entry.
enum SendLogStatus {
  pending('pending'),
  sending('sending'),
  sent('sent'),
  delivered('delivered'),
  failed('failed'),
  cancelled('cancelled');

  const SendLogStatus(this.dbValue);

  /// String value persisted in SQLite.
  final String dbValue;

  /// Whether this status counts as a successful dispatch (`sent` or `delivered`).
  bool get isSuccessful =>
      this == SendLogStatus.sent || this == SendLogStatus.delivered;

  /// Parses a [SendLogStatus] from its persisted SQLite string.
  static SendLogStatus fromDbValue(String raw) => enumFromDbValue(
    SendLogStatus.values,
    raw,
    (value) => value.dbValue,
    fieldName: 'status',
  );
}

/// Persisted send queue and delivery record for one recipient-message pair.
class SendLog {
  /// Creates a [SendLog].
  const SendLog({
    this.id,
    required this.campaignId,
    required this.contactId,
    required this.messageId,
    required this.phoneSnapshot,
    this.nameSnapshot = '',
    this.simSubscriptionId,
    this.simSlotIndex,
    this.status = SendLogStatus.pending,
    this.errorCode,
    this.sentAt,
  });

  /// Auto-increment primary key.
  final int? id;

  /// Parent campaign ID.
  final int campaignId;

  /// Target contact ID (`ON DELETE RESTRICT` to preserve history).
  final int contactId;

  /// Target campaign message ID.
  final int messageId;

  /// Recipient phone snapshot captured when queued.
  final String phoneSnapshot;

  /// Recipient name snapshot captured when queued.
  final String nameSnapshot;

  /// Android SIM subscription ID used to send.
  final int? simSubscriptionId;

  /// Zero-based SIM slot index used to send.
  final int? simSlotIndex;

  /// Current dispatch/delivery status.
  final SendLogStatus status;

  /// Error code when [status] is [SendLogStatus.failed].
  final SmsErrorCode? errorCode;

  /// Timestamp in Unix epoch milliseconds when sent/completed.
  final int? sentAt;

  /// Reconstructs a [SendLog] from a SQLite row map.
  factory SendLog.fromMap(Map<String, Object?> map) {
    final rawError = map['error_code'] as String?;
    return SendLog(
      id: map['id'] as int?,
      campaignId: map['campaign_id']! as int,
      contactId: map['contact_id']! as int,
      messageId: map['message_id']! as int,
      phoneSnapshot: map['phone_snapshot']! as String,
      nameSnapshot: (map['name_snapshot'] as String?) ?? '',
      simSubscriptionId: map['sim_subscription_id'] as int?,
      simSlotIndex: map['sim_slot_index'] as int?,
      status: SendLogStatus.fromDbValue(map['status']! as String),
      errorCode: rawError != null ? SmsErrorCode.fromDbValue(rawError) : null,
      sentAt: map['sent_at'] as int?,
    );
  }

  /// Serializes this send log into a SQLite column map.
  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'campaign_id': campaignId,
    'contact_id': contactId,
    'message_id': messageId,
    'phone_snapshot': phoneSnapshot,
    'name_snapshot': nameSnapshot,
    'sim_subscription_id': simSubscriptionId,
    'sim_slot_index': simSlotIndex,
    'status': status.dbValue,
    'error_code': errorCode?.dbValue,
    'sent_at': sentAt,
  };

  /// Returns a copy with updated fields.
  SendLog copyWith({
    int? id,
    int? campaignId,
    int? contactId,
    int? messageId,
    String? phoneSnapshot,
    String? nameSnapshot,
    int? simSubscriptionId,
    int? simSlotIndex,
    SendLogStatus? status,
    SmsErrorCode? errorCode,
    bool clearErrorCode = false,
    int? sentAt,
  }) {
    return SendLog(
      id: id ?? this.id,
      campaignId: campaignId ?? this.campaignId,
      contactId: contactId ?? this.contactId,
      messageId: messageId ?? this.messageId,
      phoneSnapshot: phoneSnapshot ?? this.phoneSnapshot,
      nameSnapshot: nameSnapshot ?? this.nameSnapshot,
      simSubscriptionId: simSubscriptionId ?? this.simSubscriptionId,
      simSlotIndex: simSlotIndex ?? this.simSlotIndex,
      status: status ?? this.status,
      errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
      sentAt: sentAt ?? this.sentAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SendLog &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          campaignId == other.campaignId &&
          contactId == other.contactId &&
          messageId == other.messageId &&
          phoneSnapshot == other.phoneSnapshot &&
          nameSnapshot == other.nameSnapshot &&
          simSubscriptionId == other.simSubscriptionId &&
          simSlotIndex == other.simSlotIndex &&
          status == other.status &&
          errorCode == other.errorCode &&
          sentAt == other.sentAt;

  @override
  int get hashCode => Object.hash(
    id,
    campaignId,
    contactId,
    messageId,
    phoneSnapshot,
    nameSnapshot,
    simSubscriptionId,
    simSlotIndex,
    status,
    errorCode,
    sentAt,
  );
}
