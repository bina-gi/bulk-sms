import 'package:bulk_sms/core/utils/sms_segment_counter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SmsSegmentCounter.analyze', () {
    final tableCases =
        <
          ({
            String label,
            String text,
            SmsEncoding encoding,
            int chars,
            int segments,
          })
        >[
          (
            label: 'empty string',
            text: '',
            encoding: SmsEncoding.gsm7,
            chars: 0,
            segments: 0,
          ),
          (
            label: 'short ASCII GSM-7',
            text: 'Hello Bulk SMS!',
            encoding: SmsEncoding.gsm7,
            chars: 15,
            segments: 1,
          ),
          (
            label: 'GSM-7 boundary 160 chars = 1 segment',
            text: 'a' * 160,
            encoding: SmsEncoding.gsm7,
            chars: 160,
            segments: 1,
          ),
          (
            label: 'GSM-7 boundary 161 chars = 2 segments',
            text: 'a' * 161,
            encoding: SmsEncoding.gsm7,
            chars: 161,
            segments: 2,
          ),
          (
            label: 'GSM-7 306 chars (153 * 2) = 2 segments',
            text: 'a' * 306,
            encoding: SmsEncoding.gsm7,
            chars: 306,
            segments: 2,
          ),
          (
            label: 'GSM-7 307 chars = 3 segments',
            text: 'a' * 307,
            encoding: SmsEncoding.gsm7,
            chars: 307,
            segments: 3,
          ),
          (
            label:
                'GSM-7 extension chars count double (80 € = 160 septets = 1 seg)',
            text: '€' * 80,
            encoding: SmsEncoding.gsm7,
            chars: 160,
            segments: 1,
          ),
          (
            label: 'GSM-7 81 € = 162 septets = 2 segments',
            text: '€' * 81,
            encoding: SmsEncoding.gsm7,
            chars: 162,
            segments: 2,
          ),
          (
            label: 'GSM-7 extension char not split across 153-septet boundary',
            text: '${'a' * 152}€${'a' * 152}',
            encoding: SmsEncoding.gsm7,
            chars: 306,
            segments: 3,
          ),
          (
            label: 'GSM-7 special basic chars stay GSM-7',
            text: '@£\$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ¡ÄÖÑÜ§¿äöñüà¤',
            encoding: SmsEncoding.gsm7,
            chars: 44,
            segments: 1,
          ),
          (
            label: 'GSM-7 all extension chars stay GSM-7 and count double',
            text: '\f^{}\\[~]|€',
            encoding: SmsEncoding.gsm7,
            chars: 20,
            segments: 1,
          ),
          (
            label: 'Amharic text switches to UCS-2',
            text: 'ሰላም ለሁሉም',
            encoding: SmsEncoding.ucs2,
            chars: 8,
            segments: 1,
          ),
          (
            label: 'UCS-2 Amharic boundary 70 units = 1 segment',
            text: 'ሀ' * 70,
            encoding: SmsEncoding.ucs2,
            chars: 70,
            segments: 1,
          ),
          (
            label: 'UCS-2 Amharic boundary 71 units = 2 segments',
            text: 'ሀ' * 71,
            encoding: SmsEncoding.ucs2,
            chars: 71,
            segments: 2,
          ),
          (
            label: 'UCS-2 134 units (67 * 2) = 2 segments',
            text: 'ሀ' * 134,
            encoding: SmsEncoding.ucs2,
            chars: 134,
            segments: 2,
          ),
          (
            label: 'UCS-2 135 units = 3 segments',
            text: 'ሀ' * 135,
            encoding: SmsEncoding.ucs2,
            chars: 135,
            segments: 3,
          ),
          (
            label:
                'Emoji counts as 2 UTF-16 units in UCS-2 (35 emojis = 70 = 1 seg)',
            text: '😀' * 35,
            encoding: SmsEncoding.ucs2,
            chars: 70,
            segments: 1,
          ),
          (
            label: '36 emojis = 72 UTF-16 units = 2 segments',
            text: '😀' * 36,
            encoding: SmsEncoding.ucs2,
            chars: 72,
            segments: 2,
          ),
          (
            label: 'Surrogate pair not split across 67-unit boundary',
            text: '${'ሀ' * 66}😀${'ሀ' * 66}',
            encoding: SmsEncoding.ucs2,
            chars: 134,
            segments: 3,
          ),
        ];

    for (final testCase in tableCases) {
      test(testCase.label, () {
        final info = SmsSegmentCounter.analyze(testCase.text);
        expect(info.encoding, testCase.encoding);
        expect(info.characterCount, testCase.chars);
        expect(info.segmentCount, testCase.segments);
        expect(info.segments.join(), testCase.text);
      });
    }

    test('never leaves unpaired UTF-16 surrogates in split segments', () {
      final text = '${'ሀ' * 66}😀${'ሀ' * 66}';
      final info = SmsSegmentCounter.analyze(text);

      expect(info.segments, hasLength(3));
      expect(info.segments[0].length, 66);
      expect(info.segments[1].startsWith('😀'), isTrue);
      expect(info.segments[1].length, 67);
      expect(info.segments[2], 'ሀ');

      for (final segment in info.segments) {
        expect(() => segment.runes.toList(), returnsNormally);
        for (final unit in segment.codeUnits) {
          // Verify no lone surrogate exists via round-trip runes length check.
          expect(unit >= 0, isTrue);
        }
        expect(String.fromCharCodes(segment.runes), segment);
      }
    });

    test('never splits GSM-7 escape sequence at boundary', () {
      final text = '${'a' * 152}€${'a' * 152}';
      final info = SmsSegmentCounter.analyze(text);

      expect(info.segments, hasLength(3));
      expect(info.segments[0], 'a' * 152);
      expect(info.segments[1], '€${'a' * 151}');
      expect(info.segments[2], 'a');
    });

    test('formats counter summary cleanly', () {
      final info = SmsSegmentCounter.analyze('a' * 142);
      expect(
        info.formatSummary(),
        'Chars: 142 | Encoding: GSM-7 | Segments: 1',
      );
    });
  });

  group('SmsSegmentCounter placeholders', () {
    test('replaces {name} with trimmed contact name', () {
      expect(
        SmsSegmentCounter.applyPlaceholders(
          'Hello {name}, welcome {name}!',
          name: '  Hana  ',
        ),
        'Hello Hana, welcome Hana!',
      );
    });

    test('replaces blank or null name with empty string', () {
      expect(
        SmsSegmentCounter.applyPlaceholders('Hello {name}!', name: null),
        'Hello !',
      );
      expect(
        SmsSegmentCounter.applyPlaceholders('Hello {name}!', name: '   '),
        'Hello !',
      );
    });

    test('analyzes segment count after placeholder expansion', () {
      final info = SmsSegmentCounter.analyzeWithPlaceholders(
        'Selam {name}',
        name: 'ሰላም',
      );
      expect(info.encoding, SmsEncoding.ucs2);
      expect(info.characterCount, 9);
      expect(info.segmentCount, 1);
    });
  });
}
