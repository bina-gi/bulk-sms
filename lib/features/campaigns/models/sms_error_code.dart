import 'package:bulk_sms/core/database/db_enum.dart';

/// Standard Android SMS dispatch failure and interruption codes.
enum SmsErrorCode {
  genericFailure('GENERIC_FAILURE'),
  noService('NO_SERVICE'),
  nullPdu('NULL_PDU'),
  radioOff('RADIO_OFF'),
  timeout('TIMEOUT'),
  interrupted('INTERRUPTED');

  const SmsErrorCode(this.dbValue);

  /// String value persisted in SQLite.
  final String dbValue;

  /// Parses an [SmsErrorCode] from its persisted SQLite string.
  static SmsErrorCode fromDbValue(String raw) => enumFromDbValue(
    SmsErrorCode.values,
    raw,
    (value) => value.dbValue,
    fieldName: 'error_code',
  );
}
