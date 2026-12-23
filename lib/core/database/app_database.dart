import 'package:bulk_sms/core/database/migrations.dart';
import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Singleton/injectable SQLite database manager with foreign keys and migrations.
class AppDatabase {
  /// Creates an [AppDatabase] using optional [databaseFactory], [dbPath],
  /// [version], and [migrations] overrides (used for `sqflite_common_ffi` tests).
  AppDatabase({
    DatabaseFactory? databaseFactory,
    String? dbPath,
    this.version = currentDbVersion,
    Map<int, MigrationStep>? migrations,
  }) : _databaseFactory = databaseFactory,
       _dbPath = dbPath,
       _migrations = migrations ?? defaultDbMigrations;

  static const String _defaultDbFileName = 'bulk_sms.db';

  final DatabaseFactory? _databaseFactory;
  final String? _dbPath;

  /// Target schema version opened by this instance.
  final int version;
  final Map<int, MigrationStep> _migrations;

  Database? _database;

  /// Returns the lazily opened [Database] instance.
  Future<Database> get database async {
    final existing = _database;
    if (existing != null && existing.isOpen) {
      return existing;
    }

    return guardDbCall('open database', () async {
      final path =
          _dbPath ?? p.join(await getDatabasesPath(), _defaultDbFileName);
      final options = OpenDatabaseOptions(
        version: version,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, targetVersion) async {
          await runMigrations(db, 0, targetVersion, migrations: _migrations);
        },
        onUpgrade: (db, oldVersion, newVersion) async {
          await runMigrations(
            db,
            oldVersion,
            newVersion,
            migrations: _migrations,
          );
        },
      );
      final factory = _databaseFactory;
      final opened = factory != null
          ? await factory.openDatabase(path, options: options)
          : await openDatabase(
              path,
              version: options.version,
              onConfigure: options.onConfigure,
              onCreate: options.onCreate,
              onUpgrade: options.onUpgrade,
            );
      _database = opened;
      return opened;
    });
  }

  /// Executes [action] inside a single SQLite transaction.
  Future<T> runInTransaction<T>(Future<T> Function(Transaction txn) action) {
    return guardDbCall('run database transaction', () async {
      final db = await database;
      return db.transaction(action);
    });
  }

  /// Closes the active database connection if open.
  Future<void> close() async {
    final existing = _database;
    if (existing != null && existing.isOpen) {
      await existing.close();
    }
    _database = null;
  }
}

/// Wraps a SQLite operation, converting raw exceptions into [AppDatabaseException].
Future<T> guardDbCall<T>(String action, Future<T> Function() operation) async {
  try {
    return await operation();
  } on AppException {
    rethrow;
  } on DatabaseException catch (error, stackTrace) {
    throw AppDatabaseException(
      'Failed to $action.',
      code: 'SQLITE_ERROR',
      cause: error,
      stackTrace: stackTrace,
    );
  } catch (error, stackTrace) {
    throw AppDatabaseException(
      'Unexpected database error while trying to $action.',
      code: 'DB_UNEXPECTED',
      cause: error,
      stackTrace: stackTrace,
    );
  }
}
