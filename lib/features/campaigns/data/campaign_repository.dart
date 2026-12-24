import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/core/native/sms_bridge.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';
import 'package:bulk_sms/features/campaigns/models/send_log.dart';
import 'package:bulk_sms/features/contacts/models/contact.dart';

/// Recipient selection mode when resending a completed or cancelled campaign.
enum CampaignResendScope {
  /// Include every active recipient from the original campaign.
  allRecipients,

  /// Include only active recipients who had at least one `failed` or `cancelled` log.
  unsuccessfulOrCancelled,
}

/// Active & excluded-archived recipient counts for both [CampaignResendScope] options.
class CampaignResendSummary {
  /// Creates a [CampaignResendSummary].
  const CampaignResendSummary({
    required this.sourceCampaign,
    required this.messageBodies,
    required this.allActiveContactIds,
    required this.allExcludedArchivedCount,
    required this.unsuccessfulActiveContactIds,
    required this.unsuccessfulExcludedArchivedCount,
  });

  /// Original finished campaign (unchanged).
  final Campaign sourceCampaign;

  /// Ordered original message templates.
  final List<String> messageBodies;

  /// Unique non-archived contact IDs for [CampaignResendScope.allRecipients].
  final Set<int> allActiveContactIds;

  /// Unique archived contacts excluded under [CampaignResendScope.allRecipients].
  final int allExcludedArchivedCount;

  /// Unique non-archived contact IDs for [CampaignResendScope.unsuccessfulOrCancelled].
  final Set<int> unsuccessfulActiveContactIds;

  /// Unique archived contacts excluded under [CampaignResendScope.unsuccessfulOrCancelled].
  final int unsuccessfulExcludedArchivedCount;

  /// Active contact IDs for [scope].
  Set<int> activeIdsFor(CampaignResendScope scope) => switch (scope) {
    CampaignResendScope.allRecipients => allActiveContactIds,
    CampaignResendScope.unsuccessfulOrCancelled => unsuccessfulActiveContactIds,
  };

  /// Number of excluded archived contacts for [scope].
  int excludedArchivedFor(CampaignResendScope scope) => switch (scope) {
    CampaignResendScope.allRecipients => allExcludedArchivedCount,
    CampaignResendScope.unsuccessfulOrCancelled =>
      unsuccessfulExcludedArchivedCount,
  };
}

/// Paired [Campaign] and its ordered [CampaignMessage] list.
class CampaignWithMessages {
  /// Creates a [CampaignWithMessages].
  const CampaignWithMessages({required this.campaign, required this.messages});

  /// Persisted campaign record.
  final Campaign campaign;

  /// Ordered messages attached to [campaign].
  final List<CampaignMessage> messages;
}

/// Query-aggregated history summary for a [Campaign] computed directly from
/// `send_logs` (including archived contacts via snapshots).
class CampaignHistoryItem {
  /// Creates a [CampaignHistoryItem].
  const CampaignHistoryItem({
    required this.campaign,
    required this.totalCount,
    required this.successfulCount,
    required this.unsuccessfulCount,
    required this.pendingCount,
    required this.cancelledCount,
  });

  /// Persisted campaign metadata.
  final Campaign campaign;

  /// Total queued `send_logs` rows for [campaign].
  final int totalCount;

  /// Rows with `status` in (`sent`, `delivered`).
  final int successfulCount;

  /// Rows with `status = 'failed'`.
  final int unsuccessfulCount;

  /// Rows with `status` in (`pending`, `sending`).
  final int pendingCount;

  /// Rows with `status = 'cancelled'`.
  final int cancelledCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CampaignHistoryItem &&
          runtimeType == other.runtimeType &&
          campaign == other.campaign &&
          totalCount == other.totalCount &&
          successfulCount == other.successfulCount &&
          unsuccessfulCount == other.unsuccessfulCount &&
          pendingCount == other.pendingCount &&
          cancelledCount == other.cancelledCount;

  @override
  int get hashCode => Object.hash(
    campaign,
    totalCount,
    successfulCount,
    unsuccessfulCount,
    pendingCount,
    cancelledCount,
  );
}

/// Repository for [Campaign] and [CampaignMessage] persistence.
class CampaignRepository {
  /// Creates a [CampaignRepository].
  const CampaignRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  /// Atomically inserts a [campaign] and its [messages] inside a transaction.
  Future<CampaignWithMessages> createWithMessages(
    Campaign campaign,
    List<CampaignMessage> messages,
  ) {
    return guardDbCall('create campaign with messages', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        final campaignId = await txn.insert('campaigns', campaign.toMap());
        final savedCampaign = campaign.copyWith(id: campaignId);

        final savedMessages = <CampaignMessage>[];
        for (final message in messages) {
          final bound = message.copyWith(campaignId: campaignId);
          final messageId = await txn.insert(
            'campaign_messages',
            bound.toMap(),
          );
          savedMessages.add(bound.copyWith(id: messageId));
        }

        return CampaignWithMessages(
          campaign: savedCampaign,
          messages: savedMessages,
        );
      });
    });
  }

  /// Atomically creates a [campaign], ordered [messageBodies], and sequential
  /// per-contact [SendLog] rows inside a single SQLite transaction.
  ///
  /// When [SimMode.alternate] is selected, SIMs from [sims] are assigned round-
  /// robin by recipient index (`contactIndex % sims.length`) so all messages
  /// to the same recipient share the same SIM card.
  Future<CampaignWithMessages> createCampaignWithQueue({
    required String title,
    required List<Contact> contacts,
    required List<String> messageBodies,
    required SimMode simMode,
    required List<SimInfo> sims,
    required int delayMs,
    required int createdAt,
  }) {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty) {
      throw const AppValidationException('Campaign title cannot be empty.');
    }
    if (contacts.isEmpty) {
      throw const AppValidationException(
        'Select at least one contact to create a campaign.',
      );
    }
    final sanitizedBodies = messageBodies
        .map((body) => body)
        .where((body) => body.isNotEmpty)
        .toList(growable: false);
    if (sanitizedBodies.isEmpty) {
      throw const AppValidationException(
        'Add at least one non-empty message template.',
      );
    }
    if (sims.isEmpty) {
      throw const AppValidationException(
        'Select at least one active SIM card.',
      );
    }
    if (delayMs < 0) {
      throw const AppValidationException(
        'Send delay must be greater than or equal to 0 ms.',
      );
    }

    final singleSim = simMode == SimMode.single ? sims.first : null;
    final simLabel = simMode == SimMode.alternate
        ? 'Alternate (${sims.map((s) => 'SIM ${s.slotIndex + 1}').join(' / ')})'
        : singleSim!.label;

    final campaign = Campaign(
      title: trimmedTitle,
      simMode: simMode,
      simSubscriptionId: singleSim?.subscriptionId,
      simLabel: simLabel,
      delayMs: delayMs,
      status: CampaignStatus.draft,
      createdAt: createdAt,
    );

    return guardDbCall('create campaign with queue', () async {
      final db = await _appDatabase.database;
      return db.transaction((txn) async {
        final campaignId = await txn.insert('campaigns', campaign.toMap());
        final savedCampaign = campaign.copyWith(id: campaignId);

        final savedMessages = <CampaignMessage>[];
        for (var i = 0; i < sanitizedBodies.length; i++) {
          final message = CampaignMessage(
            campaignId: campaignId,
            sequenceOrder: i + 1,
            body: sanitizedBodies[i],
          );
          final messageId = await txn.insert(
            'campaign_messages',
            message.toMap(),
          );
          savedMessages.add(message.copyWith(id: messageId));
        }

        final batch = txn.batch();
        for (
          var contactIndex = 0;
          contactIndex < contacts.length;
          contactIndex++
        ) {
          final contact = contacts[contactIndex];
          final contactId = contact.id;
          if (contactId == null || contact.isArchived) {
            throw const AppValidationException(
              'All selected contacts must be persisted and active.',
            );
          }
          final assignedSim = simMode == SimMode.alternate
              ? sims[contactIndex % sims.length]
              : singleSim!;

          for (final message in savedMessages) {
            final log = SendLog(
              campaignId: campaignId,
              contactId: contactId,
              messageId: message.id!,
              phoneSnapshot: contact.phoneNumber,
              nameSnapshot: contact.name,
              simSubscriptionId: assignedSim.subscriptionId,
              simSlotIndex: assignedSim.slotIndex,
              status: SendLogStatus.pending,
            );
            batch.insert('send_logs', log.toMap());
          }
        }
        await batch.commit(noResult: true);

        return CampaignWithMessages(
          campaign: savedCampaign,
          messages: savedMessages,
        );
      });
    });
  }

  /// Finds a campaign by [id], or returns `null` if not found.
  Future<Campaign?> findById(int id) {
    return guardDbCall('find campaign by id', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'campaigns',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      return Campaign.fromMap(rows.first);
    });
  }

  /// Lists all campaigns ordered newest-first.
  Future<List<Campaign>> getAll() {
    return guardDbCall('list campaigns', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'campaigns',
        orderBy: 'created_at DESC, id DESC',
      );
      return rows.map(Campaign.fromMap).toList(growable: false);
    });
  }

  /// Lists campaigns matching [status].
  Future<List<Campaign>> findByStatus(CampaignStatus status) {
    return guardDbCall('find campaigns by status', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'campaigns',
        where: 'status = ?',
        whereArgs: [status.dbValue],
        orderBy: 'created_at DESC, id DESC',
      );
      return rows.map(Campaign.fromMap).toList(growable: false);
    });
  }

  /// Returns true if any campaign (optionally excluding [excludeCampaignId]) is `running`.
  Future<bool> hasRunningCampaign({int? excludeCampaignId}) {
    return guardDbCall('check running campaign', () async {
      final db = await _appDatabase.database;
      final where = excludeCampaignId != null
          ? 'status = ? AND id != ?'
          : 'status = ?';
      final whereArgs = excludeCampaignId != null
          ? [CampaignStatus.running.dbValue, excludeCampaignId]
          : [CampaignStatus.running.dbValue];
      final rows = await db.query(
        'campaigns',
        columns: ['id'],
        where: where,
        whereArgs: whereArgs,
        limit: 1,
      );
      return rows.isNotEmpty;
    });
  }

  /// Updates the execution [status] for campaign [id].
  Future<int> updateStatus(int id, CampaignStatus status) {
    return guardDbCall('update campaign status', () async {
      final db = await _appDatabase.database;
      return db.update(
        'campaigns',
        {'status': status.dbValue},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
  }

  /// Returns all messages for [campaignId] ordered by `sequence_order`.
  Future<List<CampaignMessage>> getMessages(int campaignId) {
    return guardDbCall('list campaign messages', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'campaign_messages',
        where: 'campaign_id = ?',
        whereArgs: [campaignId],
        orderBy: 'sequence_order ASC, id ASC',
      );
      return rows.map(CampaignMessage.fromMap).toList(growable: false);
    });
  }

  /// Queries all campaigns with live `total`, `successful` (`sent`/`delivered`),
  /// `unsuccessful` (`failed`), `pending`, and `cancelled` counts aggregated
  /// directly from `send_logs`.
  Future<List<CampaignHistoryItem>> getHistorySummaries() {
    return guardDbCall('list campaign history summaries', () async {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery('''
        SELECT
          c.*,
          COUNT(sl.id) AS total_count,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('sent', 'delivered') THEN 1 ELSE 0
          END), 0) AS successful_count,
          COALESCE(SUM(CASE
            WHEN sl.status = 'failed' THEN 1 ELSE 0
          END), 0) AS unsuccessful_count,
          COALESCE(SUM(CASE
            WHEN sl.status IN ('pending', 'sending') THEN 1 ELSE 0
          END), 0) AS pending_count,
          COALESCE(SUM(CASE
            WHEN sl.status = 'cancelled' THEN 1 ELSE 0
          END), 0) AS cancelled_count
        FROM campaigns c
        LEFT JOIN send_logs sl ON sl.campaign_id = c.id
        GROUP BY c.id
        ORDER BY c.created_at DESC, c.id DESC
        ''');

      return rows
          .map(
            (row) => CampaignHistoryItem(
              campaign: Campaign.fromMap(row),
              totalCount: (row['total_count'] as int?) ?? 0,
              successfulCount: (row['successful_count'] as int?) ?? 0,
              unsuccessfulCount: (row['unsuccessful_count'] as int?) ?? 0,
              pendingCount: (row['pending_count'] as int?) ?? 0,
              cancelledCount: (row['cancelled_count'] as int?) ?? 0,
            ),
          )
          .toList(growable: false);
    });
  }

  /// Queries resend recipient sets and excluded archived counts for a
  /// `completed` or `cancelled` campaign without modifying the original data.
  Future<CampaignResendSummary> getResendSummary(int campaignId) {
    return guardDbCall('build campaign resend summary', () async {
      final campaign = await findById(campaignId);
      if (campaign == null) {
        throw AppValidationException('Campaign $campaignId was not found.');
      }
      if (campaign.status != CampaignStatus.completed &&
          campaign.status != CampaignStatus.cancelled) {
        throw const AppValidationException(
          'Only completed or cancelled campaigns can be resent.',
        );
      }

      final messages = await getMessages(campaignId);
      final db = await _appDatabase.database;

      final allRows = await db.rawQuery(
        '''
        SELECT sl.contact_id, c.deleted_at
        FROM send_logs sl
        INNER JOIN contacts c ON c.id = sl.contact_id
        WHERE sl.campaign_id = ?
        GROUP BY sl.contact_id, c.deleted_at
        ORDER BY MIN(sl.id) ASC
        ''',
        [campaignId],
      );

      final allActiveIds = <int>{};
      var allExcluded = 0;
      for (final row in allRows) {
        final contactId = row['contact_id']! as int;
        if (row['deleted_at'] == null) {
          allActiveIds.add(contactId);
        } else {
          allExcluded++;
        }
      }

      final unsuccessfulRows = await db.rawQuery(
        '''
        SELECT sl.contact_id, c.deleted_at
        FROM send_logs sl
        INNER JOIN contacts c ON c.id = sl.contact_id
        WHERE sl.campaign_id = ?
          AND sl.status IN ('${SendLogStatus.failed.dbValue}', '${SendLogStatus.cancelled.dbValue}')
        GROUP BY sl.contact_id, c.deleted_at
        ORDER BY MIN(sl.id) ASC
        ''',
        [campaignId],
      );

      final unsuccessfulActiveIds = <int>{};
      var unsuccessfulExcluded = 0;
      for (final row in unsuccessfulRows) {
        final contactId = row['contact_id']! as int;
        if (row['deleted_at'] == null) {
          unsuccessfulActiveIds.add(contactId);
        } else {
          unsuccessfulExcluded++;
        }
      }

      return CampaignResendSummary(
        sourceCampaign: campaign,
        messageBodies: messages.map((m) => m.body).toList(growable: false),
        allActiveContactIds: Set<int>.unmodifiable(allActiveIds),
        allExcludedArchivedCount: allExcluded,
        unsuccessfulActiveContactIds: Set<int>.unmodifiable(
          unsuccessfulActiveIds,
        ),
        unsuccessfulExcludedArchivedCount: unsuccessfulExcluded,
      );
    });
  }
}
