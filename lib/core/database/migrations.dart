import 'package:sqflite/sqflite.dart';

/// Single schema migration step executed inside an upgrade transaction.
typedef MigrationStep = Future<void> Function(Database db);

/// Latest SQLite schema version.
const int currentDbVersion = 2;

/// Ordered migration steps keyed by target schema version (`1..N`).
final Map<int, MigrationStep> defaultDbMigrations = {
  1: _migrateToV1,
  2: _migrateToV2,
};

/// Executes all migrations strictly greater than [fromVersion] up to [toVersion].
Future<void> runMigrations(
  Database db,
  int fromVersion,
  int toVersion, {
  Map<int, MigrationStep>? migrations,
}) async {
  final steps = migrations ?? defaultDbMigrations;
  for (var version = fromVersion + 1; version <= toVersion; version++) {
    final step = steps[version];
    if (step == null) {
      throw StateError('Missing database migration for version $version.');
    }
    await step(db);
  }
}

Future<void> _migrateToV1(Database db) async {
  await db.execute('''
    CREATE TABLE import_batches (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      file_name TEXT NOT NULL,
      file_type TEXT NOT NULL CHECK (file_type IN ('csv', 'xlsx')),
      imported_count INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL
    )
  ''');

  await db.execute('''
    CREATE TABLE contacts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      import_batch_id INTEGER,
      name TEXT NOT NULL DEFAULT '',
      phone_number TEXT NOT NULL UNIQUE,
      group_tag TEXT NOT NULL DEFAULT '',
      created_at INTEGER NOT NULL,
      deleted_at INTEGER,
      FOREIGN KEY (import_batch_id) REFERENCES import_batches(id) ON DELETE SET NULL
    )
  ''');

  await db.execute('''
    CREATE TABLE campaigns (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      title TEXT NOT NULL,
      sim_mode TEXT NOT NULL CHECK (sim_mode IN ('single', 'alternate')),
      sim_subscription_id INTEGER,
      sim_label TEXT NOT NULL DEFAULT '',
      delay_ms INTEGER NOT NULL DEFAULT 3000,
      status TEXT NOT NULL DEFAULT 'draft'
        CHECK (status IN ('draft', 'running', 'paused', 'completed', 'cancelled')),
      created_at INTEGER NOT NULL
    )
  ''');

  await db.execute('''
    CREATE TABLE campaign_messages (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      campaign_id INTEGER NOT NULL,
      sequence_order INTEGER NOT NULL,
      body TEXT NOT NULL,
      FOREIGN KEY (campaign_id) REFERENCES campaigns(id) ON DELETE CASCADE
    )
  ''');

  await db.execute('''
    CREATE TABLE send_logs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      campaign_id INTEGER NOT NULL,
      contact_id INTEGER NOT NULL,
      message_id INTEGER NOT NULL,
      phone_snapshot TEXT NOT NULL,
      name_snapshot TEXT NOT NULL DEFAULT '',
      sim_subscription_id INTEGER,
      sim_slot_index INTEGER,
      status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'sending', 'sent', 'delivered', 'failed', 'cancelled')),
      error_code TEXT
        CHECK (
          error_code IS NULL OR
          error_code IN (
            'GENERIC_FAILURE',
            'NO_SERVICE',
            'NULL_PDU',
            'RADIO_OFF',
            'TIMEOUT',
            'INTERRUPTED'
          )
        ),
      sent_at INTEGER,
      FOREIGN KEY (campaign_id) REFERENCES campaigns(id) ON DELETE CASCADE,
      FOREIGN KEY (contact_id) REFERENCES contacts(id) ON DELETE RESTRICT,
      FOREIGN KEY (message_id) REFERENCES campaign_messages(id) ON DELETE CASCADE
    )
  ''');

  await db.execute('''
    CREATE TABLE send_attempts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      log_id INTEGER NOT NULL,
      dispatched_at INTEGER NOT NULL,
      subscription_id INTEGER,
      finished_at INTEGER,
      result TEXT NOT NULL DEFAULT 'pending'
        CHECK (result IN ('pending', 'sent', 'delivered', 'failed', 'cancelled')),
      error_code TEXT
        CHECK (
          error_code IS NULL OR
          error_code IN (
            'GENERIC_FAILURE',
            'NO_SERVICE',
            'NULL_PDU',
            'RADIO_OFF',
            'TIMEOUT',
            'INTERRUPTED'
          )
        ),
      FOREIGN KEY (log_id) REFERENCES send_logs(id) ON DELETE CASCADE
    )
  ''');

  await db.execute('CREATE INDEX idx_contacts_group ON contacts(group_tag)');
  await db.execute(
    'CREATE INDEX idx_contacts_batch ON contacts(import_batch_id)',
  );
  await db.execute(
    'CREATE INDEX idx_contacts_deleted_at ON contacts(deleted_at)',
  );
  await db.execute(
    'CREATE INDEX idx_logs_campaign_status ON send_logs(campaign_id, status)',
  );
  await db.execute('CREATE INDEX idx_logs_contact_id ON send_logs(contact_id)');
  await db.execute(
    'CREATE INDEX idx_attempts_dispatched_at ON send_attempts(dispatched_at)',
  );
  await db.execute('CREATE INDEX idx_attempts_log_id ON send_attempts(log_id)');
}

Future<void> _migrateToV2(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS settings (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL,
      updated_at INTEGER NOT NULL
    )
  ''');
}
