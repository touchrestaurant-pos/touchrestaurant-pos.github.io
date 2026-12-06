import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'modules.dart';

/// Delivery apps module: orders that come in from Uber Eats, Mr D or Bolt Food (typed in on the
/// till), each app with its own menu prices and commission, paid "in the app", and a report of what
/// each app owes after commission. Works offline; the apps themselves need their own tablet/internet.
class Delivery {
  Delivery._();

  static const key = 'delivery_channels';
  static bool get enabled => Modules.on(key);

  static const names = {'uber_eats': 'Uber Eats', 'mr_d': 'Mr D', 'bolt_food': 'Bolt Food', 'own': 'Own delivery'};

  static bool isOn(String c) => Modules.value<bool>('delivery_${c}_on', c != 'own');
  static double commission(String c) => Modules.value<double>('delivery_${c}_pct', 0);
  static List<String> get channels => names.keys.where(isOn).toList();
  static String label(String? c) => c == null || c.isEmpty ? 'In store' : (names[c] ?? c);

  /// Sales per app for a period, with commission and what the app should pay over.
  static Future<List<Map<String, dynamic>>> report(DateTime from, DateTime to) async {
    final res = await AppDb.timed(
        AppDb.rpc('channel_report', params: {
          'p_from': from.toUtc().toIso8601String(),
          'p_to': to.toUtc().toIso8601String(),
        }),
        seconds: 10);
    final list = (res is List ? res : const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    for (final r in list) {
      final c = '${r['channel'] ?? ''}';
      final pct = c.isEmpty ? 0.0 : commission(c);
      r['commission'] = round2(n(r['total']) * pct / 100);
      r['net'] = round2(n(r['total']) - n(r['commission']));
      r['pct'] = pct;
    }
    return list;
  }
}

/// Settings: each app on or off, its commission, and its own prices.
class DeliverySettings extends StatefulWidget {
  const DeliverySettings({super.key});

  @override
  State<DeliverySettings> createState() => _DeliverySettingsState();
}

class _DeliverySettingsState extends State<DeliverySettings> {
  final Map<String, TextEditingController> _pct = {
    for (final c in Delivery.names.keys) c: TextEditingController(text: Delivery.commission(c).toStringAsFixed(1)),
  };
  String? _msg;

  @override
  void dispose() {
    for (final c in _pct.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final changes = <String, dynamic>{};
    for (final e in _pct.entries) {
      final v = double.tryParse(e.value.text.replaceAll(',', '.'));
      if (v == null || v < 0 || v > 60) {
        setState(() => _msg = 'Commission for ${Delivery.names[e.key]} must be between 0 and 60%.');
        return;
      }
      changes['delivery_${e.key}_pct'] = v;
    }
    await Modules.set(changes);
    setState(() => _msg = 'Saved.');
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final c in Delivery.names.keys)
        Row(children: [
          SizedBox(
            width: 220,
            child: CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: Delivery.isOn(c),
              onChanged: (v) => Modules.set({'delivery_${c}_on': v == true}).then((_) => setState(() {})),
              title: Text(Delivery.names[c]!),
            ),
          ),
          SizedBox(
            width: 140,
            child: TextField(
              controller: _pct[c],
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Commission', suffixText: '%', isDense: true),
            ),
          ),
        ]),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonal(onPressed: _save, child: const Text('Save')),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ChannelPricesScreen())),
          icon: const Icon(Icons.price_change_outlined),
          label: const Text('Delivery app prices'),
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DeliveryReportScreen())),
          icon: const Icon(Icons.bar_chart),
          label: const Text('What each app owes'),
        ),
      ]),
      if (_msg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_msg!, style: const TextStyle(fontWeight: FontWeight.w700))),
      const Text('Leave a price empty to use the normal menu price for that app.', style: TextStyle(color: Brand.muted, fontSize: 12)),
    ]);
  }
}

/// Each menu item's price on each delivery app (empty = the normal price).
class ChannelPricesScreen extends StatefulWidget {
  const ChannelPricesScreen({super.key});

  @override
  State<ChannelPricesScreen> createState() => _ChannelPricesScreenState();
}

class _ChannelPricesScreenState extends State<ChannelPricesScreen> {
  final Map<String, TextEditingController> _c = {};
  final _markup = TextEditingController(text: '20');
  String _search = '';
  bool _dirty = false;

  TextEditingController _ctl(Map<String, dynamic> p, String ch) {
    return _c.putIfAbsent('${p['id']}|$ch', () {
      final cp = p['channel_prices'];
      final v = cp is Map ? cp[ch] : null;
      return TextEditingController(text: v == null ? '' : n(v).toStringAsFixed(2));
    });
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    _markup.dispose();
    super.dispose();
  }

  Future<void> _save(List<Map<String, dynamic>> products, List<String> channels) async {
    var changed = 0;
    for (final p in products) {
      final old = p['channel_prices'] is Map ? Map<String, dynamic>.from(p['channel_prices'] as Map) : <String, dynamic>{};
      final next = Map<String, dynamic>.from(old);
      for (final ch in channels) {
        final t = _ctl(p, ch).text.trim().replaceAll(',', '.');
        final v = double.tryParse(t);
        if (t.isEmpty || v == null || v <= 0) {
          next.remove(ch);
        } else {
          next[ch] = round2(v);
        }
      }
      if (next.toString() != old.toString()) {
        await LocalStore.patch('products', p['id'], {'channel_prices': next});
        changed++;
      }
    }
    SyncService.instance.syncNow();
    setState(() => _dirty = false);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$changed items saved.')));
  }

  void _fill(List<Map<String, dynamic>> products, String ch) {
    final pct = double.tryParse(_markup.text.replaceAll(',', '.')) ?? 0;
    setState(() {
      for (final p in products) {
        // Rounded up to the next 50c.
        final v = (n(p['price']) * (1 + pct / 100) * 2).ceil() / 2;
        _ctl(p, ch).text = v.toStringAsFixed(2);
      }
      _dirty = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final channels = Delivery.channels.where((c) => c != 'own').toList();
    final products = Catalog.products(null)
        .where((p) => _search.isEmpty || '${p['name']}'.toLowerCase().contains(_search.toLowerCase()))
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Delivery app prices'), actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: FilledButton(onPressed: _dirty ? () => _save(products, channels) : null, child: const Text('Save')),
        ),
      ]),
      body: channels.isEmpty
          ? const Center(child: Text('Switch on at least one delivery app first.'))
          : ListView(padding: const EdgeInsets.all(16), children: [
              Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SizedBox(
                  width: 240,
                  child: TextField(
                    onChanged: (v) => setState(() => _search = v),
                    decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find an item', isDense: true),
                  ),
                ),
                SizedBox(
                  width: 120,
                  child: TextField(
                      controller: _markup,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Mark-up', suffixText: '%', isDense: true)),
                ),
                for (final ch in channels)
                  OutlinedButton(onPressed: () => _fill(products, ch), child: Text('Fill ${Delivery.names[ch]} = menu + mark-up')),
              ]),
              const SizedBox(height: 12),
              Card(
                child: Column(children: [
                  for (final p in products)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: Row(children: [
                        Expanded(child: Text('${p['name']}', style: const TextStyle(fontWeight: FontWeight.w600))),
                        SizedBox(width: 90, child: Text(money(n(p['price'])), style: const TextStyle(color: Brand.muted))),
                        for (final ch in channels)
                          Padding(
                            padding: const EdgeInsets.only(left: 8),
                            child: SizedBox(
                              width: 110,
                              child: TextField(
                                controller: _ctl(p, ch),
                                onChanged: (_) => setState(() => _dirty = true),
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(labelText: Delivery.names[ch], isDense: true, prefixText: 'R '),
                              ),
                            ),
                          ),
                      ]),
                    ),
                ]),
              ),
            ]),
    );
  }
}

/// Sales per delivery app, the commission and what each app should pay over.
class DeliveryReportScreen extends StatefulWidget {
  const DeliveryReportScreen({super.key});

  @override
  State<DeliveryReportScreen> createState() => _DeliveryReportScreenState();
}

class _DeliveryReportScreenState extends State<DeliveryReportScreen> {
  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  List<Map<String, dynamic>>? _rows;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _rows = null;
      _err = null;
    });
    try {
      final r = await Delivery.report(DateTime(_from.year, _from.month, _from.day), DateTime(_to.year, _to.month, _to.day + 1));
      if (mounted) setState(() => _rows = r);
    } catch (e) {
      if (mounted) setState(() => _err = 'This report needs the store server: $e');
    }
  }

  String _d(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Delivery apps')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          OutlinedButton(
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: _from, firstDate: DateTime(2024), lastDate: DateTime.now());
              if (d != null) {
                _from = d;
                _load();
              }
            },
            child: Text('From ${_d(_from)}'),
          ),
          OutlinedButton(
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: _to, firstDate: DateTime(2024), lastDate: DateTime.now());
              if (d != null) {
                _to = d;
                _load();
              }
            },
            child: Text('To ${_d(_to)}'),
          ),
        ]),
        const SizedBox(height: 12),
        if (_err != null) Text(_err!, style: const TextStyle(color: Brand.red)),
        if (_rows == null && _err == null) const LinearProgressIndicator(),
        if (_rows != null)
          Card(
            child: DataTable(columns: const [
              DataColumn(label: Text('Channel')),
              DataColumn(label: Text('Orders'), numeric: true),
              DataColumn(label: Text('Sales'), numeric: true),
              DataColumn(label: Text('Commission'), numeric: true),
              DataColumn(label: Text('To receive'), numeric: true),
            ], rows: [
              for (final r in _rows!)
                DataRow(cells: [
                  DataCell(Text(Delivery.label(r['channel'] as String?))),
                  DataCell(Text('${r['orders']}')),
                  DataCell(Text(money(n(r['total'])))),
                  DataCell(Text(n(r['pct']) > 0 ? '${money(n(r['commission']))} (${n(r['pct']).toStringAsFixed(1)}%)' : '-')),
                  DataCell(Text(money(n(r['net'])))),
                ]),
            ]),
          ),
      ]),
    );
  }
}
