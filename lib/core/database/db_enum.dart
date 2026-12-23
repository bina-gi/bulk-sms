import 'package:bulk_sms/core/errors/app_exception.dart';

/// Resolves an enum constant from its persisted database [raw] string.
T enumFromDbValue<T extends Enum>(
  Iterable<T> values,
  String raw,
  String Function(T value) getDbValue, {
  required String fieldName,
}) {
  for (final value in values) {
    if (getDbValue(value) == raw) {
      return value;
    }
  }
  throw AppDatabaseException(
    'Unsupported $fieldName value "$raw" in database.',
    code: 'INVALID_ENUM_VALUE',
  );
}
