import 'package:bulk_sms/core/database/db_enum.dart';

/// SIM selection mode for dispatching a campaign.
enum SimMode {
  single('single'),
  alternate('alternate');

  const SimMode(this.dbValue);

  /// String value persisted in SQLite.
  final String dbValue;

  /// Parses a [SimMode] from its persisted SQLite string.
  static SimMode fromDbValue(String raw) => enumFromDbValue(
    SimMode.values,
    raw,
    (value) => value.dbValue,
    fieldName: 'sim_mode',
  );
}

/// Lifecycle state of an SMS campaign.
enum CampaignStatus {
  draft('draft'),
  running('running'),
  paused('paused'),
  completed('completed'),
  cancelled('cancelled');

  const CampaignStatus(this.dbValue);

  /// String value persisted in SQLite.
  final String dbValue;

  /// Parses a [CampaignStatus] from its persisted SQLite string.
  static CampaignStatus fromDbValue(String raw) => enumFromDbValue(
    CampaignStatus.values,
    raw,
    (value) => value.dbValue,
    fieldName: 'status',
  );
}

/// Persisted campaign configuration and execution state.
class Campaign {
  /// Creates a [Campaign].
  const Campaign({
    this.id,
    required this.title,
    required this.simMode,
    this.simSubscriptionId,
    this.simLabel = '',
    this.delayMs = 3000,
    this.status = CampaignStatus.draft,
    required this.createdAt,
  });

  /// Auto-increment primary key.
  final int? id;

  /// User-facing campaign title.
  final String title;

  /// Single SIM or alternating SIM routing mode.
  final SimMode simMode;

  /// Android `subscriptionId` used when [simMode] is [SimMode.single].
  final int? simSubscriptionId;

  /// Snapshot label of the selected SIM (e.g. `SIM 1 (Ethio Telecom)`).
  final String simLabel;

  /// Throttle delay in milliseconds between dispatches.
  final int delayMs;

  /// Current campaign execution status.
  final CampaignStatus status;

  /// Creation timestamp in Unix epoch milliseconds.
  final int createdAt;

  /// Reconstructs a [Campaign] from a SQLite row map.
  factory Campaign.fromMap(Map<String, Object?> map) {
    return Campaign(
      id: map['id'] as int?,
      title: map['title']! as String,
      simMode: SimMode.fromDbValue(map['sim_mode']! as String),
      simSubscriptionId: map['sim_subscription_id'] as int?,
      simLabel: (map['sim_label'] as String?) ?? '',
      delayMs: map['delay_ms']! as int,
      status: CampaignStatus.fromDbValue(map['status']! as String),
      createdAt: map['created_at']! as int,
    );
  }

  /// Serializes this campaign into a SQLite column map.
  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'title': title,
    'sim_mode': simMode.dbValue,
    'sim_subscription_id': simSubscriptionId,
    'sim_label': simLabel,
    'delay_ms': delayMs,
    'status': status.dbValue,
    'created_at': createdAt,
  };

  /// Returns a copy with updated fields.
  Campaign copyWith({
    int? id,
    String? title,
    SimMode? simMode,
    int? simSubscriptionId,
    bool clearSimSubscriptionId = false,
    String? simLabel,
    int? delayMs,
    CampaignStatus? status,
    int? createdAt,
  }) {
    return Campaign(
      id: id ?? this.id,
      title: title ?? this.title,
      simMode: simMode ?? this.simMode,
      simSubscriptionId: clearSimSubscriptionId
          ? null
          : (simSubscriptionId ?? this.simSubscriptionId),
      simLabel: simLabel ?? this.simLabel,
      delayMs: delayMs ?? this.delayMs,
      status: status ?? this.status,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Campaign &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          title == other.title &&
          simMode == other.simMode &&
          simSubscriptionId == other.simSubscriptionId &&
          simLabel == other.simLabel &&
          delayMs == other.delayMs &&
          status == other.status &&
          createdAt == other.createdAt;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    simMode,
    simSubscriptionId,
    simLabel,
    delayMs,
    status,
    createdAt,
  );
}

/// Ordered SMS message template belonging to a [Campaign].
class CampaignMessage {
  /// Creates a [CampaignMessage].
  const CampaignMessage({
    this.id,
    required this.campaignId,
    required this.sequenceOrder,
    required this.body,
  });

  /// Auto-increment primary key.
  final int? id;

  /// Parent campaign ID.
  final int campaignId;

  /// 1-based dispatch order within the campaign.
  final int sequenceOrder;

  /// Message body template (may contain `{name}`).
  final String body;

  /// Reconstructs a [CampaignMessage] from a SQLite row map.
  factory CampaignMessage.fromMap(Map<String, Object?> map) {
    return CampaignMessage(
      id: map['id'] as int?,
      campaignId: map['campaign_id']! as int,
      sequenceOrder: map['sequence_order']! as int,
      body: map['body']! as String,
    );
  }

  /// Serializes this message into a SQLite column map.
  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'campaign_id': campaignId,
    'sequence_order': sequenceOrder,
    'body': body,
  };

  /// Returns a copy with updated fields.
  CampaignMessage copyWith({
    int? id,
    int? campaignId,
    int? sequenceOrder,
    String? body,
  }) {
    return CampaignMessage(
      id: id ?? this.id,
      campaignId: campaignId ?? this.campaignId,
      sequenceOrder: sequenceOrder ?? this.sequenceOrder,
      body: body ?? this.body,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CampaignMessage &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          campaignId == other.campaignId &&
          sequenceOrder == other.sequenceOrder &&
          body == other.body;

  @override
  int get hashCode => Object.hash(id, campaignId, sequenceOrder, body);
}
