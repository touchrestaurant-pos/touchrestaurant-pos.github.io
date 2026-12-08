import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/receipt/report_export.dart';
import 'package:restaurant_pos/receipt/report_extras_data.dart';

Map<String, dynamic> sample() => {
      'summary': {'gross': 1150, 'net': 1000, 'orders': 10, 'avg_order': 115, 'discounts': 50, 'before_discount': 1200, 'tips': 20, 'vat': 150},
      'by_day': [
        {'day': '2026-12-01', 'orders': 4, 'total': 400}, // Tuesday
        {'day': '2026-12-08', 'orders': 6, 'total': 750}, // Tuesday
        {'day': '2026-12-05', 'orders': 0, 'total': 0}, // Saturday
      ],
      'by_hour': [
        {'hour': 12, 'orders': 5, 'total': 500},
        {'hour': 18, 'orders': 5, 'total': 650},
      ],
      'categories': [
        {'category': 'Drinks', 'qty': 10, 'revenue': 460, 'net': 400, 'cost': 100},
        {'category': 'Food', 'qty': 20, 'revenue': 690, 'net': 600, 'cost': 350},
      ],
      'products': [
        {'product_id': 'a', 'name': 'Burger', 'category': 'Food', 'qty': 15, 'revenue': 690, 'net': 600, 'cost': 300},
        {'product_id': 'b', 'name': 'Cola', 'category': 'Drinks', 'qty': 10, 'revenue': 460, 'net': 400, 'cost': 100},
      ],
      'discount_list': [
        {'ref': '1', 'discount': 30, 'reason': 'Staff', 'by': 'Ann'},
        {'ref': '2', 'discount': 20, 'reason': '', 'by': 'Bob'},
      ],
      'voids': [
        {'ref': '3', 'total': 80, 'reason': 'Mistake', 'by': 'Ann'}
      ],
      'previous': {
        'summary': {'gross': 920, 'net': 800, 'orders': 8, 'avg_order': 115, 'discounts': 10, 'tips': 0, 'vat': 120}
      },
    };

void main() {
  test('profit: margin, categories and the 80% rule', () {
    final p = profitData(sample());
    expect(p.net, 1000);
    expect(p.cost, 450);
    expect(p.margin, closeTo(55, 0.001));
    expect(p.categories.first.name, 'Drinks'); // 300 profit beats 250
    expect(p.pareto.first.name, 'Burger');
    expect(p.pareto.last.cumulative, closeTo(100, 0.001));
    expect(p.itemsFor80, 2);
  });

  test('trends: weekdays average over the days that had that weekday, and compare with before', () {
    final t = trendsData(sample());
    final tue = t.weekdays.firstWhere((w) => w.weekday == 2);
    expect(tue.days, 2);
    expect(tue.avgSales, closeTo(575, 0.001));
    expect(t.hours.last.avg, closeTo(130, 0.001));
    final sales = t.compare.first;
    expect(sales.changePct, closeTo(25, 0.001));
    expect(t.bestDay!['day'], '2026-12-08');
  });

  test('trends: no previous period means no change figure', () {
    final d = sample()..remove('previous');
    expect(trendsData(d).compare.first.changePct, isNull);
  });

  test('discounts: by staff, by reason, refunds and cancellations', () {
    final x = discountData(sample(), {
      'items': [
        {'amount': 25, 'method': 'cash', 'reason': 'Cold'},
        {'amount': 15, 'method': 'account', 'reason': ''},
      ]
    });
    expect(x.total, 50);
    expect(x.byStaff.first.name, 'Ann');
    expect(x.byReason.map((t) => t.name), containsAll(['Staff', 'No reason given']));
    expect(x.ofSalesPct, closeTo(50 / 1200 * 100, 0.001));
    expect(x.refundTotal, 40);
    expect(x.refundsByMethod.any((t) => t.name == 'Account credit'), isTrue);
    expect(x.cancelledByStaff.single.amount, 80);
  });

  test('download tables exist for the new report tabs', () {
    for (var tab = 7; tab <= 9; tab++) {
      expect(reportTables(tab, sample(), null, pretty: false), isNotEmpty);
      expect(reportCsv(tab, '2026-12-01', sample(), null), isNotEmpty);
    }
    expect(reportTabNames.length, 11);
  });
}
