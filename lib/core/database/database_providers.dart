import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/features/campaigns/data/campaign_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_attempt_repository.dart';
import 'package:bulk_sms/features/campaigns/data/send_log_repository.dart';
import 'package:bulk_sms/features/contacts/data/contact_repository.dart';
import 'package:bulk_sms/features/contacts/data/import_batch_repository.dart';
import 'package:bulk_sms/features/settings/data/settings_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Provides the application's [AppDatabase] instance.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final appDb = AppDatabase();
  ref.onDispose(appDb.close);
  return appDb;
});

/// Provides [ImportBatchRepository].
final importBatchRepositoryProvider = Provider<ImportBatchRepository>(
  (ref) => ImportBatchRepository(ref.watch(appDatabaseProvider)),
);

/// Provides [ContactRepository].
final contactRepositoryProvider = Provider<ContactRepository>(
  (ref) => ContactRepository(ref.watch(appDatabaseProvider)),
);

/// Provides [CampaignRepository].
final campaignRepositoryProvider = Provider<CampaignRepository>(
  (ref) => CampaignRepository(ref.watch(appDatabaseProvider)),
);

/// Provides [SendLogRepository].
final sendLogRepositoryProvider = Provider<SendLogRepository>(
  (ref) => SendLogRepository(ref.watch(appDatabaseProvider)),
);

/// Provides [SendAttemptRepository].
final sendAttemptRepositoryProvider = Provider<SendAttemptRepository>(
  (ref) => SendAttemptRepository(ref.watch(appDatabaseProvider)),
);

/// Provides [SettingsRepository].
final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(appDatabaseProvider)),
);
