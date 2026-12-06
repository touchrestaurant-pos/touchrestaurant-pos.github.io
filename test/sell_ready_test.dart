import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/data/table_file.dart';
import 'package:restaurant_pos/modules/floor_plan.dart';
import 'package:restaurant_pos/platform/app_updater.dart';
import 'package:restaurant_pos/platform/backup_crypto.dart';

void main() {
  test('update versions compare as numbers', () {
    expect(AppUpdater.compare('2026.12.10', '2026.12.9'), greaterThan(0));
    expect(AppUpdater.compare('2026.12.6', '2026.12.6'), 0);
    expect(AppUpdater.compare('2026.12.6', '2027.1.1'), lessThan(0));
  });

  test('CSV from Excel: quotes, commas in names, semicolons, blank lines', () {
    final rows = TableFile.parseCsv('Category;Name;Price\r\nBurgers;"Cheese, bacon burger";75,50\r\n\r\nDrinks;"Say ""hi""";20\r\n');
    expect(rows.length, 3);
    expect(rows[1], ['Burgers', 'Cheese, bacon burger', '75,50']);
    expect(rows[2][1], 'Say "hi"');
  });

  test('CSV written for Excel opens back the same', () {
    final bytes = TableFile.csv([
      ['Name', 'Price'],
      ['=SUM(A1)', 10],
    ]);
    final rows = TableFile.read(bytes, 'x.csv');
    expect(rows[1][0], "'=SUM(A1)");
    expect(rows[1][1], '10');
  });

  test('encrypted backup opens with the right password only', () {
    final data = Uint8List.fromList(utf8.encode('restopos backup ' * 100));
    final enc = BackupCrypto.encrypt([data, 'Secret123!']);
    expect(enc.length, greaterThan(data.length));
    expect(BackupCrypto.decrypt([enc, 'Secret123!']), data);
    expect(() => BackupCrypto.decrypt([enc, 'wrong']), throwsFormatException);
  });

  test('joined tables: a bill on "4+5" sits at tables 4 and 5', () {
    expect(FloorPlan.tablesOf({'table_no': '4+5'}), ['4', '5']);
    expect(FloorPlan.tablesOf({'table_no': ' Patio 2 '}), ['patio 2']);
    expect(FloorPlan.tablesOf({'table_no': null}), isEmpty);
  });
}
