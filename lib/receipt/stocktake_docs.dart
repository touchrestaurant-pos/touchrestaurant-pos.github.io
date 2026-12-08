import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../data/repo.dart';

/// One line on a printed count sheet.
class SheetRow {
  SheetRow(this.category, this.name, this.unit, this.system);
  final String category, name, unit, system;
}

String _company() {
  final c = companyRow() ?? const {};
  final t = '${c['trading_name'] ?? ''}'.trim();
  return t.isNotEmpty ? t : '${c['company_name'] ?? ''}'.trim();
}

/// A sheet to count stock by hand: items grouped by category with an empty box for the count.
/// [withValues] also prints what the system expects ("System"); leave it off for a blind count.
Future<Uint8List> stocktakeSheetPdf({
  PdfPageFormat? format,
  required String batch,
  required List<SheetRow> rows,
  required bool withValues,
}) async {
  const grid = pw.TableBorder(
    horizontalInside: pw.BorderSide(color: PdfColors.grey500, width: 0.5),
    verticalInside: pw.BorderSide(color: PdfColors.grey500, width: 0.5),
    left: pw.BorderSide(color: PdfColors.grey500, width: 0.5),
    right: pw.BorderSide(color: PdfColors.grey500, width: 0.5),
    top: pw.BorderSide(color: PdfColors.grey500, width: 0.5),
    bottom: pw.BorderSide(color: PdfColors.grey500, width: 0.5),
  );
  final now = DateTime.now();
  final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  final byCat = <String, List<SheetRow>>{};
  for (final r in rows) {
    byCat.putIfAbsent(r.category, () => []).add(r);
  }
  final doc = pw.Document(title: 'Stock count sheet $day', author: _company());
  final head = pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9);
  doc.addPage(pw.MultiPage(
    pageFormat: format ?? PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(28),
    footer: (c) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('${_company()}  ·  Stock count sheet  ·  $day', style: const pw.TextStyle(fontSize: 8)),
      pw.Text('Page ${c.pageNumber} of ${c.pagesCount}', style: const pw.TextStyle(fontSize: 8)),
    ]),
    build: (_) => [
      pw.Text('Stock count sheet', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 2),
      pw.Text(_company(), style: const pw.TextStyle(fontSize: 10)),
      pw.Text('Batch: $batch  ·  Printed $day${withValues ? '' : '  ·  Blind count (no system quantities)'}',
          style: const pw.TextStyle(fontSize: 9)),
      pw.SizedBox(height: 6),
      pw.Row(children: [
        pw.Expanded(child: pw.Text('Counted by: ________________', style: const pw.TextStyle(fontSize: 10))),
        pw.Expanded(child: pw.Text('Date: ____________', style: const pw.TextStyle(fontSize: 10))),
        pw.Expanded(child: pw.Text('Checked by: ______________', style: const pw.TextStyle(fontSize: 10))),
      ]),
      pw.Divider(),
      for (final e in byCat.entries) ...[
        pw.SizedBox(height: 8),
        pw.Text(e.key, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 3),
        pw.TableHelper.fromTextArray(
          border: grid,
          headerStyle: head,
          cellStyle: const pw.TextStyle(fontSize: 10),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
          cellHeight: 24,
          headerAlignment: pw.Alignment.center,
          cellAlignments: {
            for (var i = 1; i < (withValues ? 4 : 3); i++) i: pw.Alignment.center,
          },
          columnWidths: {
            0: const pw.FlexColumnWidth(4),
            1: const pw.FlexColumnWidth(1),
            if (withValues) 2: const pw.FlexColumnWidth(1.3),
            (withValues ? 3 : 2): const pw.FlexColumnWidth(1.8),
          },
          headers: ['Item', 'Unit', if (withValues) 'System', 'Counted'],
          data: [
            for (final r in e.value) [r.name, r.unit, if (withValues) r.system, ''],
          ],
        ),
      ],
    ],
  ));
  return doc.save();
}


/// One line of the posted stock-take report.
class ReportRow {
  ReportRow(this.category, this.name, this.unit, this.expected, this.counted, this.difference, this.value);
  final String category, name, unit, expected, counted, difference, value;
}

/// A posted stock-take on paper: system quantity, counted quantity and the difference per item.
Future<Uint8List> stocktakeReportPdf({
  PdfPageFormat? format,
  required String batch,
  required String date,
  required List<ReportRow> rows,
  required String summary,
}) async {
  const grid = pw.TableBorder(
    horizontalInside: pw.BorderSide(color: PdfColors.grey500, width: 0.4),
    verticalInside: pw.BorderSide(color: PdfColors.grey500, width: 0.4),
    left: pw.BorderSide(color: PdfColors.grey500, width: 0.4),
    right: pw.BorderSide(color: PdfColors.grey500, width: 0.4),
    top: pw.BorderSide(color: PdfColors.grey500, width: 0.4),
    bottom: pw.BorderSide(color: PdfColors.grey500, width: 0.4),
  );
  final byCat = <String, List<ReportRow>>{};
  for (final r in rows) {
    byCat.putIfAbsent(r.category, () => []).add(r);
  }
  final doc = pw.Document(title: 'Stock-take report $date', author: _company());
  doc.addPage(pw.MultiPage(
    pageFormat: format ?? PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(28),
    footer: (c) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('${_company()}  ·  Stock-take report  ·  $date', style: const pw.TextStyle(fontSize: 8)),
      pw.Text('Page ${c.pageNumber} of ${c.pagesCount}', style: const pw.TextStyle(fontSize: 8)),
    ]),
    build: (_) => [
      pw.Text('Stock-take report', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
      pw.Text(_company(), style: const pw.TextStyle(fontSize: 10)),
      pw.Text('Batch: $batch  ·  Taken $date', style: const pw.TextStyle(fontSize: 9)),
      pw.SizedBox(height: 4),
      pw.Text(summary, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
      pw.Divider(),
      for (final e in byCat.entries) ...[
        pw.SizedBox(height: 8),
        pw.Text(e.key, style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 3),
        pw.TableHelper.fromTextArray(
          border: grid,
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
          cellStyle: const pw.TextStyle(fontSize: 9.5),
          headerDecoration: const pw.BoxDecoration(color: PdfColors.grey300),
          cellHeight: 20,
          headerAlignment: pw.Alignment.center,
          cellAlignments: {for (var i = 1; i < 6; i++) i: pw.Alignment.center, 5: pw.Alignment.centerRight},
          columnWidths: {
            0: const pw.FlexColumnWidth(3.6),
            1: const pw.FlexColumnWidth(0.8),
            2: const pw.FlexColumnWidth(1.3),
            3: const pw.FlexColumnWidth(1.3),
            4: const pw.FlexColumnWidth(1.2),
            5: const pw.FlexColumnWidth(1.5),
          },
          headers: ['Item', 'Unit', 'System', 'Counted', 'Difference', 'Value'],
          data: [for (final r in e.value) [r.name, r.unit, r.expected, r.counted.isEmpty ? 'not counted' : r.counted, r.difference, r.value]],
        ),
      ],
    ],
  ));
  return doc.save();
}
