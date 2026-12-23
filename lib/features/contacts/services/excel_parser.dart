import 'dart:typed_data';

import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/contacts/services/import_models.dart';
import 'package:excel/excel.dart';

/// Pure Dart `.xlsx` parser reading the first worksheet and preserving
/// numeric / scientific-notation phone cells cleanly.
abstract final class ExcelParser {
  static final RegExp _scientificPattern = RegExp(
    r'^([+-]?)(\d+)(?:\.(\d+))?[eE]([+-]?\d+)$',
  );

  /// Parses `.xlsx` [bytes] from the first worksheet into string rows.
  static List<List<String>> parseBytes(Uint8List bytes) {
    final Excel workbook;
    try {
      workbook = Excel.decodeBytes(bytes);
    } catch (error, stackTrace) {
      throw AppImportException(
        'Could not decode Excel (.xlsx) file.',
        code: 'XLSX_DECODE_ERROR',
        cause: error,
        stackTrace: stackTrace,
      );
    }

    if (workbook.sheets.isEmpty) {
      return const [];
    }

    final firstSheet = workbook.sheets.values.first;
    final rows = <List<String>>[];
    for (final sheetRow in firstSheet.rows) {
      rows.add(
        sheetRow
            .map((cell) => cellValueToString(cell?.value))
            .toList(growable: false),
      );
    }
    return rows;
  }

  /// Generates a 5-row [ImportPreview] from `.xlsx` [bytes].
  static ImportPreview previewBytes(Uint8List bytes, {bool hasHeader = true}) =>
      ImportPreview.fromRows(parseBytes(bytes), hasHeader: hasHeader);

  /// Converts an `excel` [CellValue] into string form without corrupting
  /// integer floats or scientific-notation numbers.
  static String cellValueToString(CellValue? value) {
    if (value == null) {
      return '';
    }
    return switch (value) {
      IntCellValue(:final value) => value.toString(),
      DoubleCellValue(:final value) => _formatDouble(value),
      TextCellValue(:final value) => _expandScientificText(value.toString()),
      FormulaCellValue(:final formula) => formula,
      BoolCellValue(:final value) => value.toString(),
      DateCellValue() ||
      DateTimeCellValue() ||
      TimeCellValue() => value.toString(),
    };
  }

  static String _formatDouble(double value) {
    if (!value.isFinite) {
      return value.toString();
    }
    if (value == value.truncateToDouble()) {
      // Exact IEEE-754 integer range fits all 9-15 digit phone numbers safely.
      if (value.abs() <= 9007199254740992) {
        return value.toInt().toString();
      }
      return value.toStringAsFixed(0);
    }
    return _expandScientificText(value.toString());
  }

  static String _expandScientificText(String raw) {
    final trimmed = raw.trim();
    final match = _scientificPattern.firstMatch(trimmed);
    if (match == null) {
      return raw;
    }

    final sign = match.group(1) ?? '';
    final intPart = match.group(2)!;
    final fracPart = match.group(3) ?? '';
    final exponent = int.tryParse(match.group(4)!);
    if (exponent == null || exponent < 0 || exponent > 30) {
      return raw;
    }

    final digits = '$intPart$fracPart';
    final shift = exponent - fracPart.length;
    if (shift >= 0) {
      return '$sign$digits${'0' * shift}';
    }

    final splitIndex = digits.length + shift;
    if (splitIndex <= 0) {
      return raw;
    }
    final whole = digits.substring(0, splitIndex);
    final remainder = digits.substring(splitIndex);
    if (RegExp(r'^0+$').hasMatch(remainder)) {
      return '$sign$whole';
    }
    return '$sign$whole.$remainder';
  }
}
