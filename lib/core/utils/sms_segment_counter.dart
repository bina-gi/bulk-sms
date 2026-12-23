/// SMS character encoding selected for a message payload.
enum SmsEncoding {
  /// Standard 7-bit GSM 03.38 encoding (160 single / 153 multipart septets).
  gsm7('GSM-7'),

  /// 16-bit UCS-2 / UTF-16 encoding (70 single / 67 multipart UTF-16 units).
  ucs2('UCS-2');

  const SmsEncoding(this.label);

  /// Display label (e.g. `GSM-7`, `UCS-2`).
  final String label;
}

/// Segment breakdown and unit counts for an SMS message.
final class SmsSegmentInfo {
  /// Creates an [SmsSegmentInfo].
  const SmsSegmentInfo({
    required this.encoding,
    required this.characterCount,
    required this.segmentCount,
    required this.maxUnitsPerSegment,
    required this.remainingInCurrentSegment,
    required this.segments,
  });

  /// Selected SMS encoding.
  final SmsEncoding encoding;

  /// Total septets (GSM-7, counting extension chars as 2) or UTF-16 units (UCS-2).
  final int characterCount;

  /// Number of SMS segments required to transmit the message.
  final int segmentCount;

  /// Unit limit per segment for the resulting [segmentCount] (`160`/`153` or `70`/`67`).
  final int maxUnitsPerSegment;

  /// Remaining units available in the final segment.
  final int remainingInCurrentSegment;

  /// Ordered segment strings split without breaking surrogate pairs or GSM-7 escapes.
  final List<String> segments;

  /// Formats the live counter summary matching SPEC section 3.3.
  String formatSummary() =>
      'Chars: $characterCount | Encoding: ${encoding.label} | Segments: $segmentCount';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SmsSegmentInfo &&
          runtimeType == other.runtimeType &&
          encoding == other.encoding &&
          characterCount == other.characterCount &&
          segmentCount == other.segmentCount &&
          maxUnitsPerSegment == other.maxUnitsPerSegment &&
          remainingInCurrentSegment == other.remainingInCurrentSegment &&
          _listEquals(segments, other.segments);

  @override
  int get hashCode => Object.hash(
    encoding,
    characterCount,
    segmentCount,
    maxUnitsPerSegment,
    remainingInCurrentSegment,
    Object.hashAll(segments),
  );

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

/// Pure Dart SMS segment calculator and `{name}` placeholder helper.
abstract final class SmsSegmentCounter {
  static const int _gsm7SingleLimit = 160;
  static const int _gsm7MultipartLimit = 153;
  static const int _ucs2SingleLimit = 70;
  static const int _ucs2MultipartLimit = 67;

  static final Set<int> _gsm7BasicRunes = _codePointSet(
    '@£\$¥èéùìòÇ\nØø\rÅå'
    'Δ_ΦΓΛΩΠΨΣΘΞ'
    'ÆæßÉ'
    ' !"#¤%&\'()*+,-./'
    '0123456789:;<=>?'
    '¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§'
    '¿abcdefghijklmnopqrstuvwxyzäöñüà',
  );

  static final Set<int> _gsm7ExtensionRunes = _codePointSet('\f^{}\\[~]|€');

  static Set<int> _codePointSet(String chars) => chars.runes.toSet();

  /// Replaces `{name}` placeholders in [template] with [name], or an empty
  /// string when [name] is `null` or blank.
  static String applyPlaceholders(String template, {String? name}) {
    final resolved = (name ?? '').trim();
    return template.replaceAll('{name}', resolved);
  }

  /// Analyzes [template] after replacing `{name}` with [name].
  static SmsSegmentInfo analyzeWithPlaceholders(
    String template, {
    String? name,
  }) => analyze(applyPlaceholders(template, name: name));

  /// Computes encoding, character/unit count, and safe segment splits for [text].
  static SmsSegmentInfo analyze(String text) {
    if (text.isEmpty) {
      return const SmsSegmentInfo(
        encoding: SmsEncoding.gsm7,
        characterCount: 0,
        segmentCount: 0,
        maxUnitsPerSegment: _gsm7SingleLimit,
        remainingInCurrentSegment: _gsm7SingleLimit,
        segments: [],
      );
    }

    final encoding = _isGsm7(text) ? SmsEncoding.gsm7 : SmsEncoding.ucs2;
    final singleLimit = encoding == SmsEncoding.gsm7
        ? _gsm7SingleLimit
        : _ucs2SingleLimit;
    final multipartLimit = encoding == SmsEncoding.gsm7
        ? _gsm7MultipartLimit
        : _ucs2MultipartLimit;

    int costOf(int rune) {
      if (encoding == SmsEncoding.gsm7) {
        return _gsm7ExtensionRunes.contains(rune) ? 2 : 1;
      }
      // Supplementary plane code points (> 0xFFFF) occupy a UTF-16 surrogate pair.
      return rune > 0xFFFF ? 2 : 1;
    }

    var totalUnits = 0;
    for (final rune in text.runes) {
      totalUnits += costOf(rune);
    }

    if (totalUnits <= singleLimit) {
      return SmsSegmentInfo(
        encoding: encoding,
        characterCount: totalUnits,
        segmentCount: 1,
        maxUnitsPerSegment: singleLimit,
        remainingInCurrentSegment: singleLimit - totalUnits,
        segments: [text],
      );
    }

    final segments = <String>[];
    final buffer = StringBuffer();
    var currentUnits = 0;

    for (final rune in text.runes) {
      final cost = costOf(rune);
      if (currentUnits + cost > multipartLimit) {
        segments.add(buffer.toString());
        buffer.clear();
        currentUnits = 0;
      }
      buffer.writeCharCode(rune);
      currentUnits += cost;
    }
    if (buffer.isNotEmpty) {
      segments.add(buffer.toString());
    }

    return SmsSegmentInfo(
      encoding: encoding,
      characterCount: totalUnits,
      segmentCount: segments.length,
      maxUnitsPerSegment: multipartLimit,
      remainingInCurrentSegment: multipartLimit - currentUnits,
      segments: List<String>.unmodifiable(segments),
    );
  }

  static bool _isGsm7(String text) {
    for (final rune in text.runes) {
      if (!_gsm7BasicRunes.contains(rune) &&
          !_gsm7ExtensionRunes.contains(rune)) {
        return false;
      }
    }
    return true;
  }
}
