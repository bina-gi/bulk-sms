import 'dart:convert';
import 'dart:typed_data';

import 'package:bulk_sms/core/errors/app_exception.dart';
import 'package:bulk_sms/features/contacts/services/csv_parser.dart';
import 'package:bulk_sms/features/contacts/services/excel_parser.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _buildXlsxWithCells(
  List<List<CellValue?>> sheet1Rows, {
  List<List<CellValue?>>? sheet2Rows,
}) {
  final excel = Excel.createExcel();
  final defaultSheet = excel.getDefaultSheet()!;
  final s1 = excel[defaultSheet];
  for (final row in sheet1Rows) {
    s1.appendRow(row);
  }
  if (sheet2Rows != null) {
    final s2 = excel['SecondSheet'];
    for (final row in sheet2Rows) {
      s2.appendRow(row);
    }
  }
  return Uint8List.fromList(excel.encode()!);
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      final mask = -(crc & 1);
      crc = (crc >>> 1) ^ (0xEDB88320 & mask);
    }
  }
  return ~crc & 0xFFFFFFFF;
}

/// Builds a valid uncompressed (STORED) `.xlsx` ZIP archive from raw XML entries.
Uint8List _buildStoredZip(Map<String, String> entries) {
  final out = BytesBuilder();
  final centralDir = BytesBuilder();
  var offset = 0;

  void writeUint16(BytesBuilder b, int v) {
    b.addByte(v & 0xFF);
    b.addByte((v >> 8) & 0xFF);
  }

  void writeUint32(BytesBuilder b, int v) {
    b.addByte(v & 0xFF);
    b.addByte((v >> 8) & 0xFF);
    b.addByte((v >> 16) & 0xFF);
    b.addByte((v >> 24) & 0xFF);
  }

  for (final entry in entries.entries) {
    final nameBytes = utf8.encode(entry.key);
    final dataBytes = utf8.encode(entry.value);
    final crc = _crc32(dataBytes);
    final size = dataBytes.length;

    // Local file header
    writeUint32(out, 0x04034B50);
    writeUint16(out, 20);
    writeUint16(out, 0);
    writeUint16(out, 0);
    writeUint16(out, 0);
    writeUint16(out, 0);
    writeUint32(out, crc);
    writeUint32(out, size);
    writeUint32(out, size);
    writeUint16(out, nameBytes.length);
    writeUint16(out, 0);
    out.add(nameBytes);
    out.add(dataBytes);

    // Central directory header
    writeUint32(centralDir, 0x02014B50);
    writeUint16(centralDir, 20);
    writeUint16(centralDir, 20);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint32(centralDir, crc);
    writeUint32(centralDir, size);
    writeUint32(centralDir, size);
    writeUint16(centralDir, nameBytes.length);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint16(centralDir, 0);
    writeUint32(centralDir, 0);
    writeUint32(centralDir, offset);
    centralDir.add(nameBytes);

    offset += 30 + nameBytes.length + size;
  }

  final cdBytes = centralDir.toBytes();
  out.add(cdBytes);

  // End of central directory
  writeUint32(out, 0x06054B50);
  writeUint16(out, 0);
  writeUint16(out, 0);
  writeUint16(out, entries.length);
  writeUint16(out, entries.length);
  writeUint32(out, cdBytes.length);
  writeUint32(out, offset);
  writeUint16(out, 0);

  return out.toBytes();
}

Uint8List _buildRawScientificXlsx() {
  return _buildStoredZip({
    '[Content_Types].xml':
        '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>'''
            .trim(),
    '_rels/.rels':
        '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>'''
            .trim(),
    'xl/workbook.xml':
        '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="Sheet1" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>'''
            .trim(),
    'xl/_rels/workbook.xml.rels':
        '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>'''
            .trim(),
    'xl/styles.xml':
        '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <numFmts count="0"/>
  <fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>
  <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
  <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
  <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
  <cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>
</styleSheet>'''
            .trim(),
    'xl/worksheets/sheet1.xml':
        '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1">
      <c r="A1" t="inlineStr"><is><t>Phone</t></is></c>
      <c r="B1" t="inlineStr"><is><t>Name</t></is></c>
    </row>
    <row r="2">
      <c r="A2" t="n"><v>2.51911223344E11</v></c>
      <c r="B2" t="inlineStr"><is><t>Abebe</t></is></c>
    </row>
    <row r="3">
      <c r="A3" t="n"><v>911223344.0</v></c>
      <c r="B3" t="inlineStr"><is><t>Hana</t></is></c>
    </row>
    <row r="4">
      <c r="A4" t="inlineStr"><is><t>9.12345678E8</t></is></c>
      <c r="B4" t="inlineStr"><is><t>Dawit</t></is></c>
    </row>
  </sheetData>
</worksheet>'''
            .trim(),
  });
}

void main() {
  group('CsvParser', () {
    test('handles UTF-8 BOM, quotes, commas, escaped quotes, and CRLF', () {
      const csv =
          '\uFEFF"Phone","Name","Tag"\r\n'
          '"0911223344","Abebe, ""The Boss""","VIP, Addis"\r\n'
          '911223345.0,Sara,"Line1\nLine2"\r\n';
      final bytes = Uint8List.fromList(utf8.encode(csv));

      final rows = CsvParser.parseBytes(bytes);
      expect(rows, hasLength(3));
      expect(rows[0], ['Phone', 'Name', 'Tag']);
      expect(rows[1], ['0911223344', 'Abebe, "The Boss"', 'VIP, Addis']);
      expect(rows[2], ['911223345.0', 'Sara', 'Line1\nLine2']);
    });

    test('builds 5-row preview and supports header toggle', () {
      final lines = [
        'phone,name,tag',
        for (var i = 1; i <= 8; i++) '091122330$i,User $i,BatchA',
      ].join('\n');
      final bytes = Uint8List.fromList(utf8.encode(lines));

      final withHeader = CsvParser.previewBytes(bytes, hasHeader: true);
      expect(withHeader.headers, ['phone', 'name', 'tag']);
      expect(withHeader.rows, hasLength(5));
      expect(withHeader.rows.first.first, '0911223301');

      final withoutHeader = CsvParser.previewBytes(bytes, hasHeader: false);
      expect(withoutHeader.headers, ['Column 1', 'Column 2', 'Column 3']);
      expect(withoutHeader.rows, hasLength(5));
      expect(withoutHeader.rows.first.first, 'phone');
    });

    test('throws AppImportException on malformed UTF-8', () {
      final invalid = Uint8List.fromList([0xFF, 0xFE, 0xFD]);
      expect(
        () => CsvParser.parseBytes(invalid),
        throwsA(isA<AppImportException>()),
      );
    });
  });

  group('ExcelParser', () {
    test('reads only the first sheet and builds 5-row preview', () {
      final bytes = _buildXlsxWithCells(
        [
          [TextCellValue('Phone'), TextCellValue('Name')],
          for (var i = 1; i <= 7; i++)
            [DoubleCellValue(911223300.0 + i), TextCellValue('User $i')],
        ],
        sheet2Rows: [
          [TextCellValue('Phone'), TextCellValue('Name')],
          [TextCellValue('0999999999'), TextCellValue('Ignored Sheet 2')],
        ],
      );

      final rows = ExcelParser.parseBytes(bytes);
      expect(rows, hasLength(8));
      expect(rows[1], ['911223301', 'User 1']);

      final preview = ExcelParser.previewBytes(bytes, hasHeader: true);
      expect(preview.headers, ['Phone', 'Name']);
      expect(preview.rows, hasLength(5));
      expect(preview.rows.last, ['911223305', 'User 5']);
    });

    test(
      'preserves numeric, .0 float, and scientific-notation phone numbers',
      () {
        final bytes = _buildRawScientificXlsx();
        final rows = ExcelParser.parseBytes(bytes);

        expect(rows[0], ['Phone', 'Name']);
        expect(rows[1], ['251911223344', 'Abebe']);
        expect(rows[2], ['911223344', 'Hana']);
        expect(rows[3], ['912345678', 'Dawit']);
      },
    );

    test('throws AppImportException on invalid xlsx bytes', () {
      expect(
        () => ExcelParser.parseBytes(Uint8List.fromList([1, 2, 3, 4])),
        throwsA(isA<AppImportException>()),
      );
    });
  });
}
