import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/features/campaigns/models/campaign.dart';

/// Paired [Campaign] and its ordered [CampaignMessage] list.
class CampaignWithMessages {
  /// Creates a [CampaignWithMessages].
  const CampaignWithMessages({required this.campaign, required this.messages});

  /// Persisted campaign record.
  final Campaign campaign;

  /// Ordered messages attached to [campaign].
  final List<CampaignMessage> messages;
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
}
