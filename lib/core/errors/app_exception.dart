/// Base application exception used across database, validation, permission,
/// import, and SMS dispatch layers.
sealed class AppException implements Exception {
  /// Creates an [AppException] with a user-readable [message].
  const AppException(this.message, {this.code, this.cause, this.stackTrace});

  /// Human-readable description suitable for UI display.
  final String message;

  /// Optional machine-readable error code.
  final String? code;

  /// Optional underlying exception or error object.
  final Object? cause;

  /// Optional stack trace captured when wrapping an error.
  final StackTrace? stackTrace;

  /// Maps any arbitrary [error] into an [AppException] instance.
  factory AppException.from(Object error, [StackTrace? stackTrace]) {
    if (error is AppException) {
      return error;
    }
    return AppUnexpectedException(
      error.toString(),
      cause: error,
      stackTrace: stackTrace,
    );
  }

  @override
  String toString() {
    final codePart = code != null ? ' [$code]' : '';
    return '$runtimeType$codePart: $message';
  }
}

/// Exception raised by SQLite schema, migration, or repository operations.
final class AppDatabaseException extends AppException {
  /// Creates an [AppDatabaseException].
  const AppDatabaseException(
    super.message, {
    super.code,
    super.cause,
    super.stackTrace,
  });
}

/// Exception raised when user input or imported data fails validation.
final class AppValidationException extends AppException {
  /// Creates an [AppValidationException].
  const AppValidationException(
    super.message, {
    super.code,
    super.cause,
    super.stackTrace,
  });
}

/// Exception raised when a required Android runtime permission is denied.
final class AppPermissionException extends AppException {
  /// Creates an [AppPermissionException].
  const AppPermissionException(
    super.message, {
    super.code,
    super.cause,
    super.stackTrace,
  });
}

/// Exception raised during native SMS dispatch or SIM discovery.
final class AppSmsException extends AppException {
  /// Creates an [AppSmsException].
  const AppSmsException(
    super.message, {
    super.code,
    super.cause,
    super.stackTrace,
  });
}

/// Exception raised while reading or parsing `.csv` or `.xlsx` files.
final class AppImportException extends AppException {
  /// Creates an [AppImportException].
  const AppImportException(
    super.message, {
    super.code,
    super.cause,
    super.stackTrace,
  });
}

/// Fallback exception for unexpected runtime errors.
final class AppUnexpectedException extends AppException {
  /// Creates an [AppUnexpectedException].
  const AppUnexpectedException(
    super.message, {
    super.code,
    super.cause,
    super.stackTrace,
  });
}
