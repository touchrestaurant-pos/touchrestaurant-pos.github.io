import 'package:flutter/material.dart';

import '../data/repo.dart';
import '../receipt/report_extras_data.dart';
import '../theme.dart';
import 'report_charts.dart';

/// The extra report tabs: Profit, Trends, Discounts and Slow sellers. They use the same loaded data,
/// dates, graph style and saved offline copy as the other reports. Download (Excel/PDF) covers them too.

Widget _tile(String label, String value, {String? sub, Color? color}) => Container(
      width: 190,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(color: Brand.muted, fontSize: 12)),
        const SizedBox(height: 4),
        Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: color ?? Brand.navy)),
        if (sub != null) Text(sub, style: TextStyle(color: Brand.muted, fontSize: 12)),
      ]),
    );

Widget _section(String title, Widget child, {String? note}) => Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          if (note != null)
            Padding(padding: const EdgeInsets.only(top: 2), child: Text(note, style: TextStyle(color: Brand.muted, fontSize: 12))),
          const SizedBox(height: 8),
          child,
        ]),
      ),
    );

Widget _table(List<String> cols, List<List<String>> rows, {Set<int> right = const {}}) {
  if (rows.isEmpty) {
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text('Nothing to show for this period.', style: TextStyle(color: Brand.muted)));
  }
  return SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: DataTable(
      headingRowHeight: 40,
      dataRowMinHeight: 38,
      dataRowMaxHeight: 52,
      columnSpacing: 28,
      columns: [
        for (var i = 0; i < cols.length; i++)
          DataColumn(label: Text(cols[i], style: const TextStyle(fontWeight: FontWeight.w700)), numeric: right.contains(i)),
      ],
      rows: [
        for (final r in rows)
          DataRow(cells: [
            for (var i = 0; i < r.length; i++)
              DataCell(Align(alignment: right.contains(i) ? Alignment.centerRight : Alignment.centerLeft, child: Text(r[i]))),
          ]),
      ],
    ),
  );
}

/// Two charts side by side on a wide screen, stacked on a narrow one.
Widget _pair(Widget a, Widget b) => LayoutBuilder(builder: (context, box) {
      if (box.maxWidth > 1000) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: a),
          const SizedBox(width: 16),
          Expanded(child: b),
        ]);
      }
      return Column(children: [a, b]);
    });

String _pct(double v) => '${v.toStringAsFixed(1)}%';
String _q(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

// ---- Profit ------------------------------------------------------------------

class ProfitReport extends StatelessWidget {
  const ProfitReport({super.key, required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final p = profitData(data);
    final topCats = p.categories.where((c) => c.net > 0 || c.cost > 0).toList();
    return ListView(padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 12, runSpacing: 12, children: [
        _tile('Sales (excl. VAT)', money(p.net)),
        _tile('Ingredient cost', money(p.cost), sub: 'Of what was sold'),
        _tile('Gross profit', money(p.profit), color: p.profit < 0 ? Brand.red : Brand.green),
        _tile('Margin', p.net == 0 ? '-' : _pct(p.margin),
            color: p.net == 0 ? null : (p.margin < 55 ? Brand.red : (p.margin < 65 ? Brand.amber : Brand.green))),
        _tile('Items for 80% of sales', p.itemsFor80 == 0 ? '-' : '${p.itemsFor80}', sub: 'of ${p.soldItems} items sold'),
      ]),
      const SizedBox(height: 4),
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 12),
        child: Text('Profit counts ingredient cost from each item\'s recipe. Items without a recipe count as zero cost, so their margin looks higher than it really is.',
            style: TextStyle(color: Brand.muted, fontSize: 12)),
      ),
      _pair(
        AdaptiveRanked(
          title: 'Profit by category',
          points: [for (final c in topCats) ChartPoint(c.name, c.profit, detail: '${_pct(c.margin)} margin · ${_q(c.qty)} sold')],
          format: (v) => money(v),
          note: 'Money left after ingredient cost, excl. VAT.',
        ),
        AdaptiveBars(
          title: 'Margin by category (%)',
          points: [for (final c in topCats) ChartPoint(c.name, c.margin, detail: '${money(c.profit)} profit')],
          format: (v) => '${v.toStringAsFixed(0)}%',
          color: Brand.green,
          note: 'Under 55% is low, over 65% is healthy.',
        ),
      ),
      AdaptiveLine(
        title: 'Sales share: how fast the menu adds up',
        points: [
          for (var i = 0; i < p.pareto.length && i < 30; i++)
            ChartPoint('${i + 1}', p.pareto[i].cumulative, detail: '${p.pareto[i].name} · ${_pct(p.pareto[i].share)} of sales')
        ],
        format: (v) => '${v.toStringAsFixed(0)}%',
        note: 'Items ranked best seller first (first 30). A line that climbs fast means a few items carry the shop.',
      ),
      _section(
          'Profit by category',
          _table(['Category', 'Sold', 'Sales excl. VAT', 'Ingredient cost', 'Profit', 'Margin'], [
            for (final c in p.categories) [c.name, _q(c.qty), money(c.net), money(c.cost), money(c.profit), _pct(c.margin)]
          ], right: {1, 2, 3, 4, 5})),
      _section(
          'Best sellers and their share of sales',
          _table(['#', 'Product', 'Sales incl. VAT', 'Share', 'Running total'], [
            for (var i = 0; i < p.pareto.length && i < 20; i++)
              ['${i + 1}', p.pareto[i].name, money(p.pareto[i].sales), _pct(p.pareto[i].share), _pct(p.pareto[i].cumulative)]
          ], right: {2, 3, 4}),
          note: 'Top 20. Download the report for the full list.'),
    ]);
  }
}

// ---- Trends ------------------------------------------------------------------

class TrendsReport extends StatelessWidget {
  const TrendsReport({super.key, required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final t = trendsData(data);
    String dayText(Map<String, dynamic>? r) => r == null ? '-' : '${r['day']}'.length >= 10 ? '${r['day']}'.substring(5, 10) : '${r['day']}';
    final hasPrev = t.compare.any((r) => r.before != null);
    String change(CompareRow r) {
      final c = r.changePct;
      if (c == null) return r.before == null ? '' : (r.now == 0 ? '' : 'New');
      return '${c >= 0 ? '+' : ''}${c.toStringAsFixed(1)}%';
    }

    String val(double v, CompareRow r) => r.isMoney ? money(v) : _q(v);
    final sales = t.compare.first;
    final orders = t.compare[2];
    final avg = t.compare[3];
    return ListView(padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 12, runSpacing: 12, children: [
        _tile('Trading days', '${t.tradingDays}', sub: 'Days with sales'),
        _tile('Average per day', money(t.dailyAverage)),
        _tile('Best day', t.bestDay == null ? '-' : money(n(t.bestDay!['total'])), sub: dayText(t.bestDay), color: Brand.green),
        _tile('Quietest day', t.worstDay == null ? '-' : money(n(t.worstDay!['total'])), sub: dayText(t.worstDay)),
      ]),
      const SizedBox(height: 16),
      if (hasPrev) ...[
        _pair(
          AdaptiveBars(
            title: 'Sales: this period and the one before',
            points: [
              ChartPoint('Previous', sales.before ?? 0),
              ChartPoint('This period', sales.now, detail: change(sales)),
            ],
            format: (v) => money(v),
          ),
          AdaptiveBars(
            title: 'Paid orders: this period and the one before',
            points: [
              ChartPoint('Previous', orders.before ?? 0),
              ChartPoint('This period', orders.now, detail: change(orders)),
            ],
            format: (v) => v.toStringAsFixed(0),
            color: const Color(0xFF2C7BE5),
          ),
        ),
        _section(
            'This period compared with the one before',
            _table(['Measure', 'This period', 'Previous period', 'Change'], [
              for (final r in t.compare) [r.label, val(r.now, r), r.before == null ? '' : val(r.before!, r), change(r)]
            ], right: {1, 2, 3}),
            note: 'The previous period is the same number of days straight before the dates you chose. Average order: ${val(avg.now, avg)}.'),
      ] else
        _section('Compared with the period before',
            Text('No figures for the previous period are on this device yet. Press Refresh while connected.', style: TextStyle(color: Brand.muted))),
      _pair(
        AdaptiveBars(
          title: 'Average sales by day of the week',
          points: [for (final w in t.weekdays) ChartPoint(w.name.substring(0, 3), w.avgSales, detail: '${w.days} ${w.name}${w.days == 1 ? '' : 's'} · ${_q(w.avgOrders)} orders a day')],
          format: (v) => money(v),
          note: 'Average takings on each weekday in the chosen dates. Pick 30 days for a fairer picture.',
        ),
        AdaptiveBars(
          title: 'Average spend per order by hour',
          points: [for (final h in t.hours) ChartPoint('${h.hour}h', h.avg, detail: '${_q(h.orders)} orders')],
          format: (v) => money(v),
          color: const Color(0xFF2C7BE5),
          note: 'When customers spend the most per visit.',
        ),
      ),
      _section(
          'Average day of the week',
          _table(['Day', 'Days', 'Orders', 'Sales', 'Average per day'], [
            for (final w in t.weekdays) [w.name, '${w.days}', _q(w.orders), money(w.sales), money(w.avgSales)]
          ], right: {1, 2, 3, 4})),
      _section(
          'Average spend per order by hour',
          _table(['Hour', 'Orders', 'Sales', 'Average order'], [
            for (final h in t.hours) ['${h.hour.toString().padLeft(2, '0')}:00', _q(h.orders), money(h.sales), money(h.avg)]
          ], right: {1, 2, 3})),
    ]);
  }
}

// ---- Discounts, refunds and cancellations -------------------------------------

class DiscountsReport extends StatelessWidget {
  const DiscountsReport({super.key, required this.data, required this.refunds});
  final Map<String, dynamic> data;
  final Map<String, dynamic>? refunds;

  @override
  Widget build(BuildContext context) {
    final x = discountData(data, refunds);
    List<ChartPoint> pts(List<Tally> l) => [for (final t in l) ChartPoint(t.name, t.amount, detail: '${t.count} order${t.count == 1 ? '' : 's'}')];
    List<List<String>> rows(List<Tally> l) => [for (final t in l) [t.name, '${t.count}', money(t.amount)]];
    return ListView(padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 12, runSpacing: 12, children: [
        _tile('Discounts given', money(x.total), sub: '${x.orders} orders', color: x.total > 0 ? Brand.amber : null),
        _tile('Share of sales', x.beforeDiscount == 0 ? '-' : _pct(x.ofSalesPct), sub: 'Before discounts'),
        _tile('Average discount', money(x.average)),
        _tile('Refunds given', money(x.refundTotal), color: x.refundTotal > 0 ? Brand.red : null),
        _tile('Cancelled orders', money(x.cancelledTotal), color: x.cancelledTotal > 0 ? Brand.red : null),
      ]),
      const SizedBox(height: 16),
      _pair(
        AdaptiveRanked(title: 'Discounts by staff member', points: pts(x.byStaff), format: (v) => money(v), note: 'Who gives discounts, and how much.'),
        AdaptivePie(title: 'Discounts by reason', slices: pts(x.byReason), format: (v) => money(v)),
      ),
      _pair(
        AdaptivePie(title: 'Refunds by method', slices: pts(x.refundsByMethod), format: (v) => money(v)),
        AdaptiveRanked(title: 'Cancelled orders by staff member', points: pts(x.cancelledByStaff), format: (v) => money(v), note: 'Amount of the orders that were cancelled.'),
      ),
      _section(
          'Biggest discounts',
          _table(['Order', 'Invoice', 'Discount', 'Reason', 'By'], [
            for (final d in x.biggest)
              ['#${d['ref']}', d['invoice'] == null ? '' : '${d['invoice']}', money(n(d['discount'])), '${d['reason'] ?? ''}', '${d['by']}']
          ], right: {2}),
          note: 'The 10 largest. The Sales tab lists every discount.'),
      _section('Discounts by staff member', _table(['Staff member', 'Orders', 'Discount given'], rows(x.byStaff), right: {1, 2})),
      _section('Refunds by reason', _table(['Reason', 'Refunds', 'Amount'], rows(x.refundsByReason), right: {1, 2})),
      _section('Cancelled orders by reason', _table(['Reason', 'Orders', 'Amount'], rows(x.cancelledByReason), right: {1, 2})),
    ]);
  }
}

// ---- Slow sellers ------------------------------------------------------------

class SlowSellersReport extends StatelessWidget {
  const SlowSellersReport({super.key, required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final s = slowData(data);
    return ListView(padding: const EdgeInsets.all(20), children: [
      Wrap(spacing: 12, runSpacing: 12, children: [
        _tile('Items on the menu', '${s.menuItems}', sub: 'Switched on'),
        _tile('Sold in this period', '${s.sold}'),
        _tile('Did not sell', '${s.notSold.length}', sub: s.menuItems == 0 ? null : '${_pct(s.notSoldPct)} of the menu',
            color: s.notSold.isNotEmpty ? Brand.amber : Brand.green),
      ]),
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 12),
        child: Text('Use a longer period (for example Last 30 days) before dropping an item: a quiet week can be normal.',
            style: TextStyle(color: Brand.muted, fontSize: 12)),
      ),
      _pair(
        AdaptiveRanked(
          title: 'Slowest sellers (items that did sell)',
          points: [for (final i in s.slowest) ChartPoint(i.name, i.qty, detail: '${i.category} · ${money(i.sales)}')],
          format: (v) => _q(v),
          note: 'Fewest sold first.',
        ),
        AdaptiveBars(
          title: 'Items that did not sell, by category',
          points: [for (final e in s.notSoldByCategory.entries) ChartPoint(e.key, e.value.toDouble())],
          format: (v) => v.toStringAsFixed(0),
          color: Brand.amber,
        ),
      ),
      _section(
          'Menu items that did not sell',
          _table(['Item', 'Category', 'Price'], [for (final i in s.notSold) [i.name, i.category, money(i.price)]], right: {2}),
          note: 'You can switch these off or delete them under Menu.'),
      _section(
          'Slowest sellers',
          _table(['Item', 'Category', 'Sold', 'Sales incl. VAT'], [
            for (final i in s.slowest) [i.name, i.category, _q(i.qty), money(i.sales)]
          ], right: {2, 3})),
    ]);
  }
}
