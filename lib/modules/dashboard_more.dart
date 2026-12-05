import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../theme.dart';

/// Fuller dashboard module: today against the same day last week, sales by hour, top sellers,
/// low stock and unpaid orders. Today's figures come from this till's own copy of the data (so
/// they work offline); last week comes from the database when it can be reached.
class DashboardMore extends StatefulWidget {
  const DashboardMore({super.key});

  @override
  State<DashboardMore> createState() => _DashboardMoreState();
}

class _DashboardMoreState extends State<DashboardMore> {
  List<Map<String, dynamic>>? _lastWeek; // paid orders on the same weekday last week
  bool _lastWeekFailed = false;

  @override
  void initState() {
    super.initState();
    _loadLastWeek();
  }

  Future<void> _loadLastWeek() async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 7));
    final end = start.add(const Duration(days: 1));
    try {
      final rows = await AppDb.timed(AppDb.from('orders')
          .select('created_at,total,paid,status')
          .gte('created_at', start.toUtc().toIso8601String())
          .lt('created_at', end.toUtc().toIso8601String()), seconds: 6);
      _lastWeek = (rows as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .where((o) => o['paid'] == true && o['status'] != 'void')
          .toList();
    } catch (_) {
      _lastWeekFailed = true;
    }
    if (mounted) setState(() {});
  }

  bool _today(DateTime? t) {
    final d = DateTime.now();
    return t != null && t.year == d.year && t.month == d.month && t.day == d.day;
  }

  Widget _card(String title, Widget child, {double width = 420}) => SizedBox(
        width: width,
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Brand.navy)),
              const SizedBox(height: 10),
              child,
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final paidToday = LocalStore.rows('orders')
        .where((o) => o['paid'] == true && o['status'] != 'void' && _today(parseTime(o['created_at'])))
        .toList();
    final todayTotal = paidToday.fold<double>(0, (s, o) => s + n(o['total']).toDouble());

    // By hour, today and last week.
    final hours = <int, double>{};
    final hoursLw = <int, double>{};
    for (final o in paidToday) {
      final h = parseTime(o['created_at'])!.hour;
      hours[h] = (hours[h] ?? 0) + n(o['total']).toDouble();
    }
    double lwSoFar = 0, lwTotal = 0;
    for (final o in _lastWeek ?? const <Map<String, dynamic>>[]) {
      final t = parseTime(o['created_at']);
      if (t == null) continue;
      final v = n(o['total']).toDouble();
      hoursLw[t.hour] = (hoursLw[t.hour] ?? 0) + v;
      lwTotal += v;
      if (t.hour < now.hour || (t.hour == now.hour && t.minute <= now.minute)) lwSoFar += v;
    }
    final allHours = {...hours.keys, ...hoursLw.keys};
    final first = allHours.isEmpty ? 8 : allHours.reduce((a, b) => a < b ? a : b).clamp(0, 23);
    final last = allHours.isEmpty ? 21 : allHours.reduce((a, b) => a > b ? a : b).clamp(0, 23);
    final peak = [...hours.values, ...hoursLw.values, 1.0].reduce((a, b) => a > b ? a : b);

    // Top sellers today.
    final ids = paidToday.map((o) => o['id']).toSet();
    final sold = <String, List<double>>{};
    for (final i in LocalStore.rows('order_items')) {
      if (!ids.contains(i['order_id']) || i['voided'] == true) continue;
      final k = '${i['name']}';
      final q = n(i['qty']).toDouble();
      final e = sold.putIfAbsent(k, () => [0, 0]);
      e[0] += q;
      e[1] += q * n(i['unit_price']).toDouble();
    }
    final top = sold.entries.toList()..sort((a, b) => b.value[0].compareTo(a.value[0]));

    final low = LocalStore.rows('stock_items')
        .where((s) => s['active'] != false && n(s['qty_on_hand']) < n(s['min_level']))
        .toList()
      ..sort((a, b) => (n(a['qty_on_hand']) / (n(a['min_level']) == 0 ? 1 : n(a['min_level'])))
          .compareTo(n(b['qty_on_hand']) / (n(b['min_level']) == 0 ? 1 : n(b['min_level']))));
    final unpaid = LocalStore.rows('orders').where((o) => o['paid'] != true && o['status'] != 'void').toList()
      ..sort((a, b) => '${a['created_at']}'.compareTo('${b['created_at']}'));

    String diffText() {
      if (_lastWeekFailed) return 'Last week is not available right now (no connection to the database).';
      if (_lastWeek == null) return 'Loading last week...';
      if (lwSoFar <= 0) return 'No sales by this time last week (${money(lwTotal)} for the whole day).';
      final pct = (todayTotal - lwSoFar) / lwSoFar * 100;
      return '${pct >= 0 ? 'Up' : 'Down'} ${pct.abs().toStringAsFixed(0)}% on this time last week '
          '(${money(lwSoFar)}; ${money(lwTotal)} for the whole day).';
    }

    return Wrap(spacing: 16, runSpacing: 16, children: [
      _card(
        'Today against last ${const ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][now.weekday - 1]}',
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(money(todayTotal), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: Brand.navy)),
          Text('${paidToday.length} paid orders today', style: const TextStyle(color: Brand.muted)),
          const SizedBox(height: 6),
          Text(diffText(),
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: _lastWeek == null || lwSoFar <= 0
                      ? Brand.muted
                      : (todayTotal >= lwSoFar ? Brand.green : Brand.red))),
        ]),
      ),
      _card(
        'Sales by hour',
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            height: 130,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (var h = first; h <= last; h++)
                Expanded(
                  child: Tooltip(
                    message: '$h:00  today ${money(hours[h] ?? 0)} · last week ${money(hoursLw[h] ?? 0)}',
                    child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                        Expanded(
                            child: Container(
                                height: 110 * (hoursLw[h] ?? 0) / peak,
                                margin: const EdgeInsets.only(right: 1),
                                color: const Color(0xFFC9D2E6))),
                        Expanded(
                            child: Container(
                                height: 110 * (hours[h] ?? 0) / peak,
                                margin: const EdgeInsets.only(right: 2),
                                color: h == now.hour ? Brand.gold : Brand.navy)),
                      ]),
                      const SizedBox(height: 4),
                      Text('$h', style: const TextStyle(fontSize: 10, color: Brand.muted)),
                    ]),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 6),
          const Row(children: [
            _Key(Brand.navy, 'Today'),
            SizedBox(width: 14),
            _Key(Color(0xFFC9D2E6), 'Same day last week'),
          ]),
        ]),
      ),
      _card(
        'Top sellers today',
        top.isEmpty
            ? const Text('Nothing sold yet today.', style: TextStyle(color: Brand.muted))
            : Column(children: [
                for (final e in top.take(6))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      SizedBox(
                          width: 44,
                          child: Text('${e.value[0] == e.value[0].roundToDouble() ? e.value[0].toInt() : e.value[0]}×',
                              style: const TextStyle(fontWeight: FontWeight.w800, color: Brand.navy))),
                      Expanded(child: Text(e.key, overflow: TextOverflow.ellipsis)),
                      Text(money(e.value[1]), style: const TextStyle(color: Brand.muted)),
                    ]),
                  ),
              ]),
      ),
      _card(
        'Low stock',
        low.isEmpty
            ? const Text('Nothing below its minimum level.', style: TextStyle(color: Brand.green, fontWeight: FontWeight.w700))
            : Column(children: [
                for (final s in low.take(6))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Expanded(child: Text('${s['name']}', overflow: TextOverflow.ellipsis)),
                      Text('${_q(s['qty_on_hand'])} of min ${_q(s['min_level'])} ${s['unit']}',
                          style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                if (low.length > 6) Text('... and ${low.length - 6} more', style: const TextStyle(color: Brand.muted)),
              ]),
      ),
      _card(
        'Unpaid orders',
        unpaid.isEmpty
            ? const Text('Every order is paid.', style: TextStyle(color: Brand.green, fontWeight: FontWeight.w700))
            : Column(children: [
                for (final o in unpaid.take(6))
                  Builder(builder: (_) {
                    final t = parseTime(o['created_at']);
                    final mins = t == null ? 0 : DateTime.now().difference(t).inMinutes;
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(children: [
                        Expanded(
                          child: Text(
                              '#${o['order_ref']}${o['table_no'] != null ? ' · Table ${o['table_no']}' : ''}'
                              '${'${o['customer_name'] ?? ''}'.trim().isNotEmpty ? ' · ${o['customer_name']}' : ''}',
                              overflow: TextOverflow.ellipsis),
                        ),
                        Text(mins < 60 ? '$mins min  ' : '${mins ~/ 60}h ${mins % 60}m  ',
                            style: TextStyle(color: mins >= 30 ? Brand.red : Brand.muted)),
                        Text(money(OrderRepo.balance(o['id'] as String)), style: const TextStyle(fontWeight: FontWeight.w800)),
                      ]),
                    );
                  }),
                if (unpaid.length > 6) Text('... and ${unpaid.length - 6} more', style: const TextStyle(color: Brand.muted)),
              ]),
      ),
    ]);
  }

  static String _q(dynamic v) {
    final x = n(v);
    return x == x.roundToDouble() ? '${x.toInt()}' : x.toStringAsFixed(1);
  }
}

class _Key extends StatelessWidget {
  const _Key(this.color, this.label);
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 12, height: 12, color: color),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12, color: Brand.muted)),
      ]);
}
