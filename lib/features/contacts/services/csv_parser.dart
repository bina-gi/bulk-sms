import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:csv/csv.dart';

/// Pure Dart RFC 4180 CSV parser handling UTF-8 BOM, quotes, and CRLF/LF.
abstract final class CsvParser {
  static const CsvToListConverter _converter = CsvToListConverter(
    eol: '\n',
    shouldParseNumbers: false,
  );

  /// Parses raw UTF-8 [bytes] (with optional BOM) into a matrix of strings.
  static List<List<String>> parseBytes(Uint8List bytes) {
    try {
      final text = utf8.decode(bytes);
      return parseString(text);
    } on FormatException catch (error, stackTrace) {
      throw AppImportException(
        'CSV file is not valid UTF-8 text.',
        code: 'CSV_DECODE_ERROR',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  /// Parses CSV [content] (stripping leading BOM and normalizing CRLF/CR).
  static List<List<String>> parseString(String content) {
    var normalized = content;
    if (normalized.startsWith('\uFEFF')) {
      normalized = normalized.substring(1);
    }
    if (normalized.trim().isEmpty) {
      return const [];
    }

    normalized = normalized.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final rawRows = _converter.convert(normalized);
    final rows = rawRows
        .map(
          (row) => row
              .map((cell) => cell == null ? '' : cell.toString())
              .toList(growable: false),
        )
        .toList(growable: false);

    // Strip a trailing single empty row emitted by a final newline.
    if (rows.isNotEmpty && rows.last.length == 1 && rows.last.first.isEmpty) {
      return rows.sublist(0, rows.length - 1);
    }
    return rows;
  }

  /// Generates a 5-row [ImportPreview] from CSV [bytes].
  static ImportPreview previewBytes(Uint8List bytes, {bool hasHeader = true}) =>
      ImportPreview.fromRows(parseBytes(bytes), hasHeader: hasHeader);
}
