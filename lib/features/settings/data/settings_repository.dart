import 'dart:io';
import 'dart:typed_data';

import 'package:bulk_sms/core/database/app_database.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:file_picker/file_picker.dart';
import 'package:sqflite/sqflite.dart';

/// Abstraction over Android's system save dialog for database backup export.
abstract interface class BackupSaveGateway {
  /// Prompts the user to save backup [bytes] with [fileName], returning the
  /// destination URI/path or `null` when cancelled.
  Future<String?> saveBackup({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  });
}

/// Default [BackupSaveGateway] backed by `FilePicker.saveFile`.
class FilePickerBackupSaveGateway implements BackupSaveGateway {
  /// Creates a [FilePickerBackupSaveGateway].
  const FilePickerBackupSaveGateway();

  @override
  Future<String?> saveBackup({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
  }) {
    return FilePicker.saveFile(
      dialogTitle: dialogTitle,
      fileName: fileName,
      type: FileType.any,
      bytes: bytes,
    );
  }
}

/// Result returned when backing up the local SQLite database.
sealed class DatabaseBackupOutcome {
  const DatabaseBackupOutcome();
}

/// Database backup was exported successfully.
final class DatabaseBackupSaved extends DatabaseBackupOutcome {
  /// Creates a [DatabaseBackupSaved].
  const DatabaseBackupSaved({required this.fileName, required this.byteCount});

  /// Exported backup filename.
  final String fileName;

  /// Size of the exported SQLite file in bytes.
  final int byteCount;
}

/// User dismissed the save dialog without exporting.
final class DatabaseBackupCancelled extends DatabaseBackupOutcome {
  /// Creates a [DatabaseBackupCancelled].
  const DatabaseBackupCancelled();
}

/// Repository managing persisted settings, safe SQLite backup export, and
/// destructive clear-data cleanup (`SPEC 7(6)`, `DECISIONS.md #7`).
class SettingsRepository {
  /// Creates a [SettingsRepository].
  const SettingsRepository(this._appDatabase);

  /// Settings key storing default send delay in seconds (`1..30`).
  static const String defaultDelaySecondsKey = 'default_delay_seconds';

  final AppDatabase _appDatabase;

  /// Returns the persisted default delay in seconds, or `null` if unset.
  Future<int?> getDefaultDelaySeconds() {
    return guardDbCall('read default delay setting', () async {
      final db = await _appDatabase.database;
      final rows = await db.query(
        'settings',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: [defaultDelaySecondsKey],
        limit: 1,
      );
      if (rows.isEmpty) {
        return null;
      }
      final parsed = int.tryParse(rows.first['value']! as String);
      return parsed?.clamp(1, 30);
    });
  }

  /// Persists the default send delay in seconds (clamped `1..30`).
  Future<void> setDefaultDelaySeconds(int seconds, {int? updatedAtMs}) {
    final safeSeconds = seconds.clamp(1, 30);
    return guardDbCall('save default delay setting', () async {
      final db = await _appDatabase.database;
      final timestamp = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;
      await db.insert('settings', {
        'key': defaultDelaySecondsKey,
        'value': '$safeSeconds',
        'updated_at': timestamp,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  /// Flushes/checkpoints WAL if active, closes the SQLite handle cleanly, reads
  /// the database file bytes, and writes them via [saveGateway].
  ///
  /// The next database access lazily re-opens [AppDatabase].
  Future<DatabaseBackupOutcome> exportBackup({
    required BackupSaveGateway saveGateway,
    DateTime? now,
  }) async {
    final bytes = await readBackupBytes();
    final timestamp = (now ?? DateTime.now()).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final fileName =
        'bulk_sms_backup_${timestamp.year}${two(timestamp.month)}${two(timestamp.day)}_'
        '${two(timestamp.hour)}${two(timestamp.minute)}.db';

    final savedPath = await saveGateway.saveBackup(
      dialogTitle: 'Save Database Backup',
      fileName: fileName,
      bytes: bytes,
    );
    if (savedPath == null) {
      return const DatabaseBackupCancelled();
    }
    return DatabaseBackupSaved(fileName: fileName, byteCount: bytes.length);
  }

  /// Safely checkpoints and closes the open SQLite database before reading its
  /// bytes from disk.
  Future<Uint8List> readBackupBytes() {
    return guardDbCall('create database backup', () async {
      final db = await _appDatabase.database;
      final dbPath = db.path;
      if (dbPath == inMemoryDatabasePath || dbPath.startsWith(':memory:')) {
        throw const AppDatabaseException(
          'In-memory databases cannot be exported to a file.',
          code: 'BACKUP_UNSUPPORTED_IN_MEMORY',
        );
      }

      try {
        await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      } catch (_) {
        // Non-WAL journal modes may not support wal_checkpoint; closing still flushes.
      }
      await _appDatabase.close();

      final file = File(dbPath);
      if (!await file.exists()) {
        throw const AppDatabaseException(
          'Database file could not be found on disk.',
          code: 'BACKUP_FILE_MISSING',
        );
      }
      return file.readAsBytes();
    });
  }

  /// Permanently deletes all user data across every application table inside a
  /// single FK-ordered transaction (`send_attempts` -> `send_logs` ->
  /// `campaign_messages` -> `campaigns` -> `contacts` -> `import_batches` ->
  /// `settings`).
  Future<void> clearAllData() {
    return guardDbCall('clear all database data', () async {
      final db = await _appDatabase.database;
      await db.transaction((txn) async {
        await txn.delete('send_attempts');
        await txn.delete('send_logs');
        await txn.delete('campaign_messages');
        await txn.delete('campaigns');
        await txn.delete('contacts');
        await txn.delete('import_batches');
        await txn.delete('settings');
      });
    });
  }
}
