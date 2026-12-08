import '../data/local_store.dart';
import '../data/repo.dart';

/// Figures for the extra report tabs (Profit, Trends, Discounts, Slow sellers).
/// Everything is worked out from the report data that is already loaded (and saved for offline)
/// plus the menu kept on this device, so these tabs work wherever the other reports do.

List<Map<String, dynamic>> _l(dynamic v) =>
    ((v as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

double _n(dynamic v) => n(v).toDouble();

Map<String, dynamic> _m(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

const weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

// ---- Profit ----------------------------------------------------------------

class CategoryProfit {
  CategoryProfit(this.name, this.qty, this.sales, this.net, this.cost);
  final String name;
  final double qty, sales, net, cost;
  double get profit => net - cost;
  double get margin => net == 0 ? 0 : profit / net * 100;
}

class ParetoRow {
  ParetoRow(this.name, this.sales, this.share, this.cumulative);
  final String name;
  final double sales, share, cumulative; // shares in percent
}

class ProfitData {
  ProfitData(this.net, this.cost, this.categories, this.pareto, this.itemsFor80, this.soldItems);
  final double net, cost;
  final List<CategoryProfit> categories;
  final List<ParetoRow> pareto;
  final int itemsFor80, soldItems;
  double get profit => net - cost;
  double get margin => net == 0 ? 0 : profit / net * 100;
}

ProfitData profitData(Map<String, dynamic> d) {
  final cats = [
    for (final c in _l(d['categories']))
      CategoryProfit('${c['category']}', _n(c['qty']), _n(c['revenue']), _n(c['net']), _n(c['cost']))
  ]..sort((a, b) => b.profit.compareTo(a.profit));
  var net = 0.0, cost = 0.0;
  for (final c in cats) {
    net += c.net;
    cost += c.cost;
  }
  final prods = _l(d['products'])..sort((a, b) => _n(b['revenue']).compareTo(_n(a['revenue'])));
  final total = prods.fold<double>(0, (s, p) => s + _n(p['revenue']));
  final pareto = <ParetoRow>[];
  var run = 0.0;
  var for80 = 0;
  for (final p in prods) {
    run += _n(p['revenue']);
    final cum = total == 0 ? 0.0 : run / total * 100;
    pareto.add(ParetoRow('${p['name']}', _n(p['revenue']), total == 0 ? 0 : _n(p['revenue']) / total * 100, cum));
    if (for80 == 0 && cum >= 80) for80 = pareto.length;
  }
  return ProfitData(net, cost, cats, pareto, for80, prods.length);
}

// ---- Trends ----------------------------------------------------------------

class WeekdayRow {
  WeekdayRow(this.weekday, this.days, this.orders, this.sales);
  final int weekday; // 1 = Monday
  final int days;
  final double orders, sales;
  String get name => weekdayNames[weekday - 1];
  double get avgSales => days == 0 ? 0 : sales / days;
  double get avgOrders => days == 0 ? 0 : orders / days;
}

class CompareRow {
  CompareRow(this.label, this.now, this.before, {this.isMoney = true});
  final String label;
  final double now;
  final double? before;
  final bool isMoney;
  double? get changePct => before == null || before == 0 ? null : (now - before!) / before! * 100;
}

class TrendsData {
  TrendsData(this.weekdays, this.hours, this.compare, this.bestDay, this.worstDay, this.tradingDays, this.dailyAverage);
  final List<WeekdayRow> weekdays;
  final List<({int hour, double orders, double sales, double avg})> hours;
  final List<CompareRow> compare;
  final Map<String, dynamic>? bestDay, worstDay;
  final int tradingDays;
  final double dailyAverage;
}

TrendsData trendsData(Map<String, dynamic> d) {
  final days = _l(d['by_day']);
  final byWd = <int, List<Map<String, dynamic>>>{};
  for (final r in days) {
    final t = DateTime.tryParse('${r['day']}');
    if (t != null) byWd.putIfAbsent(t.weekday, () => []).add(r);
  }
  final wds = [
    for (var w = 1; w <= 7; w++)
      if (byWd.containsKey(w))
        WeekdayRow(w, byWd[w]!.length, byWd[w]!.fold<double>(0, (s, r) => s + _n(r['orders'])),
            byWd[w]!.fold<double>(0, (s, r) => s + _n(r['total'])))
  ];
  final hours = [
    for (final h in _l(d['by_hour']))
      (
        hour: _n(h['hour']).toInt(),
        orders: _n(h['orders']),
        sales: _n(h['total']),
        avg: _n(h['orders']) == 0 ? 0.0 : _n(h['total']) / _n(h['orders'])
      )
  ];
  final s = _m(d['summary']);
  final p = d['previous'] is Map ? _m(_m(d['previous'])['summary']) : null;
  CompareRow cmp(String label, String key, {bool isMoney = true}) =>
      CompareRow(label, _n(s[key]), p == null ? null : _n(p[key]), isMoney: isMoney);
  final compare = [
    cmp('Sales (incl. VAT)', 'gross'),
    cmp('Sales (excl. VAT)', 'net'),
    cmp('Paid orders', 'orders', isMoney: false),
    cmp('Average order', 'avg_order'),
    cmp('Discounts given', 'discounts'),
    cmp('Tips', 'tips'),
    cmp('VAT collected', 'vat'),
  ];
  Map<String, dynamic>? best, worst;
  for (final r in days) {
    if (best == null || _n(r['total']) > _n(best['total'])) best = r;
    if (worst == null || _n(r['total']) < _n(worst['total'])) worst = r;
  }
  final total = days.fold<double>(0, (a, r) => a + _n(r['total']));
  return TrendsData(wds, hours, compare, best, worst, days.length, days.isEmpty ? 0 : total / days.length);
}

// ---- Discounts, refunds and cancellations ----------------------------------

class Tally {
  Tally(this.name);
  final String name;
  double amount = 0;
  int count = 0;
}

List<Tally> _tally(Iterable<Map<String, dynamic>> rows, String Function(Map<String, dynamic>) key,
    double Function(Map<String, dynamic>) value) {
  final m = <String, Tally>{};
  for (final r in rows) {
    final t = m.putIfAbsent(key(r), () => Tally(key(r)));
    t.amount += value(r);
    t.count += 1;
  }
  return m.values.toList()..sort((a, b) => b.amount.compareTo(a.amount));
}

class DiscountData {
  DiscountData(this.total, this.orders, this.beforeDiscount, this.byStaff, this.byReason, this.biggest, this.refundTotal,
      this.refundsByMethod, this.refundsByReason, this.cancelledTotal, this.cancelledByStaff, this.cancelledByReason);
  final double total, beforeDiscount, refundTotal, cancelledTotal;
  final int orders;
  final List<Tally> byStaff, byReason, refundsByMethod, refundsByReason, cancelledByStaff, cancelledByReason;
  final List<Map<String, dynamic>> biggest;
  double get ofSalesPct => beforeDiscount == 0 ? 0 : total / beforeDiscount * 100;
  double get average => orders == 0 ? 0 : total / orders;
}

DiscountData discountData(Map<String, dynamic> d, Map<String, dynamic>? refunds) {
  final list = _l(d['discount_list']);
  String reason(Map<String, dynamic> r) => '${r['reason'] ?? ''}'.trim().isEmpty ? 'No reason given' : '${r['reason']}'.trim();
  final rf = _l(refunds?['items']);
  final voids = _l(d['voids']);
  final s = _m(d['summary']);
  final biggest = [...list]..sort((a, b) => _n(b['discount']).compareTo(_n(a['discount'])));
  return DiscountData(
    list.fold<double>(0, (a, r) => a + _n(r['discount'])),
    list.length,
    _n(s['before_discount']),
    _tally(list, (r) => '${r['by'] ?? 'Unknown'}', (r) => _n(r['discount'])),
    _tally(list, reason, (r) => _n(r['discount'])),
    biggest.take(10).toList(),
    rf.fold<double>(0, (a, r) => a + _n(r['amount'])),
    _tally(rf, (r) => r['method'] == 'account' ? 'Account credit' : methodLabel(r['method']), (r) => _n(r['amount'])),
    _tally(rf, reason, (r) => _n(r['amount'])),
    voids.fold<double>(0, (a, r) => a + _n(r['total'])),
    _tally(voids, (r) => '${r['by'] ?? ''}'.isEmpty ? 'Unknown' : '${r['by']}', (r) => _n(r['total'])),
    _tally(voids, reason, (r) => _n(r['total'])),
  );
}

// ---- Slow sellers ----------------------------------------------------------

class SlowItem {
  SlowItem(this.name, this.category, this.qty, this.price, {this.sales = 0});
  final String name, category;
  final double qty, price, sales;
}

class SlowData {
  SlowData(this.menuItems, this.notSold, this.slowest, this.notSoldByCategory);
  final int menuItems;
  final List<SlowItem> notSold, slowest;
  final Map<String, int> notSoldByCategory;
  int get sold => menuItems - notSold.length;
  double get notSoldPct => menuItems == 0 ? 0 : notSold.length / menuItems * 100;
}

SlowData slowData(Map<String, dynamic> d) {
  final cats = {for (final c in LocalStore.rows('categories')) c['id']: '${c['name']}'};
  final menu = LocalStore.rows('products').where((p) => p['active'] != false).toList();
  final sold = <String, Map<String, dynamic>>{};
  for (final p in _l(d['products'])) {
    if (p['product_id'] != null) sold['${p['product_id']}'] = p;
    sold['n:${'${p['name']}'.toLowerCase()}'] = p;
  }
  final notSold = <SlowItem>[];
  final sellers = <SlowItem>[];
  for (final p in menu) {
    final hit = sold['${p['id']}'] ?? sold['n:${'${p['name']}'.toLowerCase()}'];
    final cat = cats[p['category_id']] ?? 'Other';
    final price = _n(p['price']);
    if (hit == null) {
      notSold.add(SlowItem('${p['name']}', cat, 0, price));
    } else {
      sellers.add(SlowItem('${p['name']}', cat, _n(hit['qty']), price, sales: _n(hit['revenue'])));
    }
  }
  notSold.sort((a, b) => a.category == b.category ? a.name.compareTo(b.name) : a.category.compareTo(b.category));
  sellers.sort((a, b) => a.qty.compareTo(b.qty));
  final byCat = <String, int>{};
  for (final i in notSold) {
    byCat[i.category] = (byCat[i.category] ?? 0) + 1;
  }
  return SlowData(menu.length, notSold, sellers.take(10).toList(), byCat);
}

// ---- Tables for Excel / PDF ------------------------------------------------

class ExtraTable {
  ExtraTable(this.title, this.headers, this.rows);
  final String title;
  final List<String> headers;
  final List<List<String>> rows;
}

/// [tab]: 7 Profit, 8 Trends, 9 Discounts, 10 Slow sellers.
List<ExtraTable> extraTables(int tab, Map<String, dynamic> d, Map<String, dynamic>? refunds, {required bool pretty}) {
  String m(num v) => pretty ? money(v) : v.toStringAsFixed(2);
  String q(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
  String pc(num v) => '${v.toStringAsFixed(1)}%';
  switch (tab) {
    case 7:
      final p = profitData(d);
      return [
        ExtraTable('Profit summary (excl. VAT)', ['Measure', 'Value'], [
          ['Sales excl. VAT', m(p.net)],
          ['Ingredient cost of what was sold', m(p.cost)],
          ['Gross profit', m(p.profit)],
          ['Margin', pc(p.margin)],
        ]),
        ExtraTable('Profit by category', ['Category', 'Sold', 'Sales excl. VAT', 'Ingredient cost', 'Profit', 'Margin'], [
          for (final c in p.categories) [c.name, q(c.qty), m(c.net), m(c.cost), m(c.profit), pc(c.margin)]
        ]),
        ExtraTable('Products ranked by sales (the 80% rule)', ['Product', 'Sales incl. VAT', 'Share of sales', 'Running total'], [
          for (final r in p.pareto) [r.name, m(r.sales), pc(r.share), pc(r.cumulative)]
        ]),
      ];
    case 8:
      final t = trendsData(d);
      String chg(CompareRow r) => r.changePct == null ? '' : '${r.changePct! >= 0 ? '+' : ''}${r.changePct!.toStringAsFixed(1)}%';
      String val(double v, CompareRow r) => r.isMoney ? m(v) : q(v);
      return [
        ExtraTable('This period compared with the one before', ['Measure', 'This period', 'Previous period', 'Change'], [
          for (final r in t.compare) [r.label, val(r.now, r), r.before == null ? '' : val(r.before!, r), chg(r)]
        ]),
        ExtraTable('Average day of the week', ['Day', 'Days in period', 'Orders', 'Sales', 'Average sales per day'], [
          for (final w in t.weekdays) [w.name, '${w.days}', q(w.orders), m(w.sales), m(w.avgSales)]
        ]),
        ExtraTable('Average spend per order by hour', ['Hour', 'Orders', 'Sales', 'Average order'], [
          for (final h in t.hours) ['${h.hour.toString().padLeft(2, '0')}:00', q(h.orders), m(h.sales), m(h.avg)]
        ]),
      ];
    case 9:
      final x = discountData(d, refunds);
      List<List<String>> tally(List<Tally> l) => [for (final t in l) [t.name, '${t.count}', m(t.amount)]];
      return [
        ExtraTable('Discounts by staff member', ['Staff member', 'Orders', 'Discount given'], tally(x.byStaff)),
        ExtraTable('Discounts by reason', ['Reason', 'Orders', 'Discount given'], tally(x.byReason)),
        ExtraTable('Refunds by method', ['Method', 'Refunds', 'Amount'], tally(x.refundsByMethod)),
        ExtraTable('Refunds by reason', ['Reason', 'Refunds', 'Amount'], tally(x.refundsByReason)),
        ExtraTable('Cancelled orders by staff member', ['Staff member', 'Orders', 'Amount'], tally(x.cancelledByStaff)),
        ExtraTable('Cancelled orders by reason', ['Reason', 'Orders', 'Amount'], tally(x.cancelledByReason)),
      ];
    default:
      final s = slowData(d);
      return [
        ExtraTable('Menu items that did not sell in this period', ['Item', 'Category', 'Price'],
            [for (final i in s.notSold) [i.name, i.category, m(i.price)]]),
        ExtraTable('Slowest sellers (items that did sell)', ['Item', 'Category', 'Sold', 'Sales incl. VAT'],
            [for (final i in s.slowest) [i.name, i.category, q(i.qty), m(i.sales)]]),
      ];
  }
}
