/// Typed reasons why a raw phone number input fails normalization.
enum PhoneValidationError {
  /// Input contains no characters after cleaning.
  empty('Phone number is empty.'),

  /// Input contains non-digit characters (other than leading `+` and stripping).
  invalidCharacters('Phone number contains invalid characters.'),

  /// Input uses a country code other than `+251` / `251`.
  unsupportedCountryCode('Only Ethiopian (+251) numbers are supported.'),

  /// Input does not match the required digit length.
  invalidLength('Phone number must have 9 national digits after 0 or +251.'),

  /// National number does not begin with `9` or `7`.
  invalidPrefix('Ethiopian mobile numbers must start with 9 or 7.');

  const PhoneValidationError(this.message);

  /// Human-readable validation explanation.
  final String message;
}

/// Result of normalizing and validating a raw phone number string.
final class PhoneNormalizationResult {
  /// Creates a valid result with a canonical `+251XXXXXXXXX` number.
  const PhoneNormalizationResult.valid(String this.normalized) : error = null;

  /// Creates an invalid result with a typed [PhoneValidationError].
  const PhoneNormalizationResult.invalid(PhoneValidationError this.error)
    : normalized = null;

  /// Canonical normalized phone number (`+251` + 9 digits), or `null` if invalid.
  final String? normalized;

  /// Typed failure reason when [isValid] is `false`.
  final PhoneValidationError? error;

  /// Whether normalization succeeded.
  bool get isValid => normalized != null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhoneNormalizationResult &&
          runtimeType == other.runtimeType &&
          normalized == other.normalized &&
          error == other.error;

  @override
  int get hashCode => Object.hash(normalized, error);

  @override
  String toString() => isValid
      ? 'PhoneNormalizationResult.valid($normalized)'
      : 'PhoneNormalizationResult.invalid(${error?.name})';
}

/// Pure Dart normalizer & validator enforcing Ethiopian `+251` mobile numbers
/// (`+251` followed by 9 digits starting with `9` or `7`) per `DECISIONS.md`.
abstract final class PhoneNormalizer {
  static final RegExp _formattingChars = RegExp(r'[\s\-()]');
  static final RegExp _digitsOnly = RegExp(r'^\d+$');
  static final RegExp _canonicalPattern = RegExp(r'^\+251[79]\d{8}$');

  /// Normalizes [raw] into `+251XXXXXXXXX` or returns a typed [PhoneValidationError].
  static PhoneNormalizationResult normalize(String raw) {
    var cleaned = raw.trim().replaceAll(_formattingChars, '');
    if (cleaned.endsWith('.0')) {
      cleaned = cleaned.substring(0, cleaned.length - 2);
    }

    if (cleaned.isEmpty) {
      return const PhoneNormalizationResult.invalid(PhoneValidationError.empty);
    }

    if (cleaned.startsWith('+')) {
      final afterPlus = cleaned.substring(1);
      if (afterPlus.isEmpty || !_digitsOnly.hasMatch(afterPlus)) {
        return const PhoneNormalizationResult.invalid(
          PhoneValidationError.invalidCharacters,
        );
      }
      if (!afterPlus.startsWith('251')) {
        return const PhoneNormalizationResult.invalid(
          PhoneValidationError.unsupportedCountryCode,
        );
      }
      return _validateNational(afterPlus.substring(3));
    }

    if (!_digitsOnly.hasMatch(cleaned)) {
      return const PhoneNormalizationResult.invalid(
        PhoneValidationError.invalidCharacters,
      );
    }

    if (cleaned.startsWith('251')) {
      return _validateNational(cleaned.substring(3));
    }
    if (cleaned.startsWith('0')) {
      return _validateNational(cleaned.substring(1));
    }
    return _validateNational(cleaned);
  }

  /// Returns `true` if [value] is already in canonical `+251[79]XXXXXXXX` form.
  static bool isValidNormalized(String value) =>
      _canonicalPattern.hasMatch(value);

  static PhoneNormalizationResult _validateNational(String national) {
    if (national.length != 9) {
      return const PhoneNormalizationResult.invalid(
        PhoneValidationError.invalidLength,
      );
    }
    if (!national.startsWith('9') && !national.startsWith('7')) {
      return const PhoneNormalizationResult.invalid(
        PhoneValidationError.invalidPrefix,
      );
    }
    return PhoneNormalizationResult.valid('+251$national');
  }
}
