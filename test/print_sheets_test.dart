import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:restaurant_pos/data/local_store.dart';
import 'package:restaurant_pos/receipt/ledger.dart';
import 'package:restaurant_pos/receipt/stocktake_docs.dart';

/// Printed lists must fit the page they are printed on, and the stock count sheet must build.
void main() {
  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('pdf_test');
    await LocalStore.initAt(dir.path);
    await Directory('build/test_pdfs').create(recursive: true);
  });

  test('supplier list builds upright and sideways', () async {
    for (final f in [PdfPageFormat.a4, PdfPageFormat.a4.landscape]) {
      final bytes = await partyListPdf(
        format: f,
        title: 'Suppliers (creditors)',
        headers: const ['Supplier', 'Contact', 'Terms', 'Bought', 'Paid', 'We owe'],
        rows: [
          for (var i = 0; i < 40; i++)
            ['Supplier number $i trading as a very long name', 'Priya Govender · 031 555 0192', '30 days', 'R12 345.67', 'R10 000.00', 'R2 345.67']
        ],
        totals: const ['Total', '', '', '', '', 'R93 826.80'],
      );
      expect(bytes.length, greaterThan(1000));
      await File('build/test_pdfs/suppliers_${f.width.round()}.pdf').writeAsBytes(bytes);
    }
  });

  test('stock count sheet builds with and without system quantities', () async {
    final rows = [
      for (var i = 0; i < 60; i++) SheetRow(i < 30 ? 'Dairy' : 'Other', 'Item $i', i.isEven ? 'g' : 'ml', '${i * 10}'),
    ];
    for (final v in [false, true]) {
      final bytes = await stocktakeSheetPdf(batch: 'Dairy, Other', rows: rows, withValues: v);
      expect(bytes.length, greaterThan(1000));
      await File('build/test_pdfs/count_${v ? 'values' : 'blank'}.pdf').writeAsBytes(bytes);
    }
  });
}
