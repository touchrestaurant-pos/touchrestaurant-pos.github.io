import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Reads a spreadsheet the owner made (Excel .xlsx, or .csv saved from Excel or Google Sheets)
/// into rows of text, and writes .csv files Excel opens. No internet needed.
class TableFile {
  TableFile._();

  /// Rows of cells. The first row is normally the headings.
  static List<List<String>> read(Uint8List bytes, String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.xlsx') || (bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B)) {
      return _xlsx(bytes);
    }
    if (lower.endsWith('.xls')) {
      throw const FormatException('Old Excel files (.xls) cannot be read. In Excel use File > Save As > Excel Workbook (.xlsx) or CSV.');
    }
    return parseCsv(_text(bytes));
  }

  static String _text(Uint8List bytes) {
    var b = bytes;
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) b = b.sublist(3);
    try {
      return utf8.decode(b);
    } catch (_) {
      return latin1.decode(b); // Excel on Windows often saves CSV as Windows-1252
    }
  }

  /// CSV with commas or semicolons (whichever the first line uses more), quotes and line breaks in quotes.
  static List<List<String>> parseCsv(String text) {
    final firstLine = text.split('\n').first;
    final sep = ';'.allMatches(firstLine).length > ','.allMatches(firstLine).length
        ? ';'
        : ('\t'.allMatches(firstLine).length > ','.allMatches(firstLine).length ? '\t' : ',');
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (quoted) {
        if (c == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          cell.write(c);
        }
        continue;
      }
      if (c == '"') {
        quoted = true;
      } else if (c == sep) {
        row.add(cell.toString());
        cell.clear();
      } else if (c == '\n' || c == '\r') {
        if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        if (row.any((x) => x.trim().isNotEmpty)) rows.add(row);
        row = <String>[];
      } else {
        cell.write(c);
      }
    }
    row.add(cell.toString());
    if (row.any((x) => x.trim().isNotEmpty)) rows.add(row);
    return rows.map((r) => r.map((x) => x.trim()).toList()).toList();
  }

  static List<List<String>> _xlsx(Uint8List bytes) {
    final zip = ZipDecoder().decodeBytes(bytes);
    String? fileText(String name) {
      final f = zip.findFile(name);
      if (f == null) return null;
      return utf8.decode(f.content as List<int>);
    }

    final shared = <String>[];
    final ss = fileText('xl/sharedStrings.xml');
    if (ss != null) {
      for (final si in XmlDocument.parse(ss).findAllElements('si')) {
        shared.add(si.findAllElements('t').map((t) => t.innerText).join());
      }
    }
    // The first sheet in the workbook.
    var sheetPath = 'xl/worksheets/sheet1.xml';
    final wb = fileText('xl/workbook.xml');
    final rels = fileText('xl/_rels/workbook.xml.rels');
    if (wb != null && rels != null) {
      final first = XmlDocument.parse(wb).findAllElements('sheet').firstOrNull;
      final rid = first?.attributes.where((a) => a.name.local == 'id').firstOrNull?.value;
      if (rid != null) {
        for (final r in XmlDocument.parse(rels).findAllElements('Relationship')) {
          if (r.getAttribute('Id') == rid) {
            final t = r.getAttribute('Target') ?? '';
            sheetPath = t.startsWith('/') ? t.substring(1) : 'xl/$t';
          }
        }
      }
    }
    final sheet = fileText(sheetPath);
    if (sheet == null) throw const FormatException('No worksheet found in this Excel file.');
    final rows = <List<String>>[];
    for (final r in XmlDocument.parse(sheet).findAllElements('row')) {
      final cells = <int, String>{};
      var next = 0;
      for (final c in r.findElements('c')) {
        final ref = c.getAttribute('r');
        final col = ref == null ? next : _colIndex(ref);
        next = col + 1;
        final type = c.getAttribute('t');
        String value;
        if (type == 's') {
          final idx = int.tryParse(c.getElement('v')?.innerText ?? '');
          value = idx != null && idx < shared.length ? shared[idx] : '';
        } else if (type == 'inlineStr') {
          value = c.findAllElements('t').map((t) => t.innerText).join();
        } else {
          value = c.getElement('v')?.innerText ?? '';
          // 12.5 stored as 12.4999999999 by Excel: tidy numbers.
          final d = double.tryParse(value);
          if (d != null && value.contains('.') && value.length > 10) value = _tidy(d);
        }
        cells[col] = value.trim();
      }
      if (cells.isEmpty) continue;
      final width = cells.keys.reduce((a, b) => a > b ? a : b) + 1;
      final list = List<String>.generate(width, (i) => cells[i] ?? '');
      if (list.any((x) => x.isNotEmpty)) rows.add(list);
    }
    return rows;
  }

  static String _tidy(double d) {
    final s = d.toStringAsFixed(4);
    return s.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static int _colIndex(String ref) {
    var n = 0;
    for (final ch in ref.toUpperCase().codeUnits) {
      if (ch < 65 || ch > 90) break;
      n = n * 26 + (ch - 64);
    }
    return n - 1;
  }

  /// A CSV file Excel opens straight away (UTF-8 with a BOM, formulas made harmless).
  static Uint8List csv(List<List<Object?>> rows) {
    String q(Object? v) {
      var s = v == null ? '' : '$v';
      if (RegExp(r'^[=+\-@\t\r]').hasMatch(s) && double.tryParse(s) == null) s = "'$s";
      return '"${s.replaceAll('"', '""')}"';
    }

    final text = rows.map((r) => r.map(q).join(',')).join('\r\n');
    return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode(text)]);
  }
}
