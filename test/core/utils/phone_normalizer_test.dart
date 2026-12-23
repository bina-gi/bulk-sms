import 'package:bulk_sms/core/utils/phone_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PhoneNormalizer.normalize', () {
    final validCases = <({String label, String input, String expected})>[
      (
        label: '09 local format',
        input: '0911223344',
        expected: '+251911223344',
      ),
      (
        label: '07 Safaricom local format',
        input: '0712345678',
        expected: '+251712345678',
      ),
      (
        label: '9-prefix bare 9 digits',
        input: '911223344',
        expected: '+251911223344',
      ),
      (
        label: '7-prefix bare 9 digits',
        input: '712345678',
        expected: '+251712345678',
      ),
      (
        label: '251 prefix without plus',
        input: '251911223344',
        expected: '+251911223344',
      ),
      (
        label: '2517 prefix without plus',
        input: '251712345678',
        expected: '+251712345678',
      ),
      (
        label: 'canonical +2519 format',
        input: '+251911223344',
        expected: '+251911223344',
      ),
      (
        label: 'canonical +2517 format',
        input: '+251712345678',
        expected: '+251712345678',
      ),
      (
        label: 'trims whitespace and removes spaces, hyphens, parentheses',
        input: '  (+251) 911-22 33 44  ',
        expected: '+251911223344',
      ),
      (
        label: 'strips formatting on 09 format',
        input: ' (091) 122-3344 ',
        expected: '+251911223344',
      ),
      (
        label: 'strips trailing .0 Excel float artifact on 9 digits',
        input: '911223344.0',
        expected: '+251911223344',
      ),
      (
        label: 'strips trailing .0 Excel float artifact on 251 format',
        input: ' 251712345678.0 ',
        expected: '+251712345678',
      ),
    ];

    for (final testCase in validCases) {
      test('accepts ${testCase.label}', () {
        final result = PhoneNormalizer.normalize(testCase.input);
        expect(result.isValid, isTrue);
        expect(result.normalized, testCase.expected);
        expect(result.error, isNull);
        expect(PhoneNormalizer.isValidNormalized(result.normalized!), isTrue);
      });
    }

    final invalidCases =
        <({String label, String input, PhoneValidationError error})>[
          (label: 'empty string', input: '', error: PhoneValidationError.empty),
          (
            label: 'whitespace only',
            input: '   \t ',
            error: PhoneValidationError.empty,
          ),
          (
            label: 'plus sign only',
            input: '+',
            error: PhoneValidationError.invalidCharacters,
          ),
          (
            label: 'alphabetic characters',
            input: '0911abc344',
            error: PhoneValidationError.invalidCharacters,
          ),
          (
            label: 'plus in middle',
            input: '251+911223344',
            error: PhoneValidationError.invalidCharacters,
          ),
          (
            label: 'double .00 decimal',
            input: '911223344.00',
            error: PhoneValidationError.invalidCharacters,
          ),
          (
            label: 'US foreign number',
            input: '+14155552671',
            error: PhoneValidationError.unsupportedCountryCode,
          ),
          (
            label: 'Kenyan foreign number',
            input: '+254712345678',
            error: PhoneValidationError.unsupportedCountryCode,
          ),
          (
            label: 'short local number (7 digits)',
            input: '9112233',
            error: PhoneValidationError.invalidLength,
          ),
          (
            label: 'short 09 number (9 total)',
            input: '091122334',
            error: PhoneValidationError.invalidLength,
          ),
          (
            label: 'too long +251 number',
            input: '+2519112233445',
            error: PhoneValidationError.invalidLength,
          ),
          (
            label: '+251 with extra leading 0',
            input: '+2510911223344',
            error: PhoneValidationError.invalidLength,
          ),
          (
            label: '00251 international dialing prefix',
            input: '00251911223344',
            error: PhoneValidationError.invalidLength,
          ),
          (
            label: 'Addis landline starting with 01',
            input: '0111223344',
            error: PhoneValidationError.invalidPrefix,
          ),
          (
            label: 'invalid prefix starting with 8',
            input: '+251811223344',
            error: PhoneValidationError.invalidPrefix,
          ),
          (
            label: 'bare 9 digits starting with 6',
            input: '611223344',
            error: PhoneValidationError.invalidPrefix,
          ),
        ];

    for (final testCase in invalidCases) {
      test('rejects ${testCase.label}', () {
        final result = PhoneNormalizer.normalize(testCase.input);
        expect(result.isValid, isFalse);
        expect(result.normalized, isNull);
        expect(result.error, testCase.error);
      });
    }
  });
}
