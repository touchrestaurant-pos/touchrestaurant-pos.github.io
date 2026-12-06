import 'package:flutter/material.dart';

import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'menu_extras.dart';

/// Meal deal set-up for one menu item: groups of choices ("Choose a side", "Choose a drink"),
/// each with the items to choose from and any extra charge.
class ComboEditor extends StatefulWidget {
  const ComboEditor({super.key, required this.product});
  final Map<String, dynamic> product;

  @override
  State<ComboEditor> createState() => _ComboEditorState();
}

class _ComboEditorState extends State<ComboEditor> {
  String get _pid => widget.product['id'] as String;

  Future<void> _addGroup() async {
    final name = TextEditingController(text: 'Choose a drink');
    int max = 1;
    bool optional = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('New group of choices'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Name, e.g. Choose a side')),
            Row(children: [
              const Text('Customer chooses up to'),
              const SizedBox(width: 8),
              DropdownButton<int>(
                value: max,
                items: [for (var i = 1; i <= 6; i++) DropdownMenuItem(value: i, child: Text('$i'))],
                onChanged: (v) => set(() => max = v ?? 1),
              ),
            ]),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: optional,
              onChanged: (v) => set(() => optional = v == true),
              title: const Text('Optional (may choose nothing)'),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
          ],
        ),
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    await LocalStore.insert('combo_groups', {
      'id': LocalStore.newId(),
      'product_id': _pid,
      'name': name.text.trim(),
      'min_choices': optional ? 0 : 1,
      'max_choices': max,
      'sort_order': MenuExtras.comboGroups(_pid).length + 1,
    });
    SyncService.instance.syncNow();
    setState(() {});
  }

  Future<void> _addOptions(Map<String, dynamic> g) async {
    final have = {for (final o in MenuExtras.comboOptions(g['id'] as String)) o['product_id']};
    final products = Catalog.products(null).where((p) => p['id'] != _pid && !have.contains(p['id'])).toList();
    final picked = <String>{};
    String search = '';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        final shown = products.where((p) => search.isEmpty || '${p['name']}'.toLowerCase().contains(search)).toList();
        return AlertDialog(
          title: Text('Items to choose from: ${g['name']}'),
          content: SizedBox(
            width: 480,
            height: 460,
            child: Column(children: [
              TextField(
                onChanged: (v) => set(() => search = v.toLowerCase()),
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Find an item', isDense: true),
              ),
              Expanded(
                child: ListView(children: [
                  for (final p in shown)
                    CheckboxListTile(
                      dense: true,
                      value: picked.contains(p['id']),
                      onChanged: (v) => set(() => v == true ? picked.add(p['id'] as String) : picked.remove(p['id'])),
                      title: Text('${p['name']}'),
                      subtitle: Text(money(n(p['price']))),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Add ${picked.length}')),
          ],
        );
      }),
    );
    if (ok != true) return;
    var order = MenuExtras.comboOptions(g['id'] as String).length;
    for (final id in picked) {
      await LocalStore.insert('combo_options', {
        'id': LocalStore.newId(),
        'group_id': g['id'],
        'product_id': id,
        'extra_price': 0,
        'sort_order': ++order,
      });
    }
    SyncService.instance.syncNow();
    setState(() {});
  }

  Future<void> _extra(Map<String, dynamic> o) async {
    final c = TextEditingController(text: n(o['extra_price']).toStringAsFixed(2));
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Extra charge for this choice'),
        content: TextField(
            controller: c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(prefixText: 'R ', helperText: '0 = included in the meal price')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, double.tryParse(c.text.replaceAll(',', '.'))), child: const Text('Save')),
        ],
      ),
    );
    if (v == null || v < 0) return;
    await LocalStore.patch('combo_options', o['id'], {'extra_price': round2(v)});
    SyncService.instance.syncNow();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final groups = MenuExtras.comboGroups(_pid);
    final products = {for (final p in LocalStore.rows('products')) p['id']: p};
    return Scaffold(
      appBar: AppBar(title: Text('Meal deal: ${widget.product['name']}')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _addGroup, icon: const Icon(Icons.add), label: const Text('Group of choices')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('When ${widget.product['name']} (${money(n(widget.product['price']))}) is tapped on the till, the cashier picks '
            'one item from each group below. The chosen items go to the kitchen and take their own stock; the customer '
            'pays the meal price plus any extra charge.', style: const TextStyle(color: Brand.muted)),
        if (groups.isEmpty) const Padding(padding: EdgeInsets.only(top: 24), child: Text('No groups yet. Add "Choose a side" and "Choose a drink", for example.')),
        for (final g in groups)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                    child: Text('${g['name']} · ${n(g['min_choices']) == 0 ? 'optional' : 'required'} · up to ${g['max_choices']}',
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  TextButton.icon(onPressed: () => _addOptions(g), icon: const Icon(Icons.add), label: const Text('Items')),
                  IconButton(
                    tooltip: 'Remove this group',
                    icon: const Icon(Icons.delete_outline, color: Brand.red),
                    onPressed: () async {
                      for (final o in MenuExtras.comboOptions(g['id'] as String)) {
                        await LocalStore.delete('combo_options', o['id']);
                      }
                      await LocalStore.delete('combo_groups', g['id']);
                      SyncService.instance.syncNow();
                      setState(() {});
                    },
                  ),
                ]),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final o in MenuExtras.comboOptions(g['id'] as String))
                    InputChip(
                      label: Text('${products[o['product_id']]?['name'] ?? '?'}'
                          '${n(o['extra_price']) > 0 ? ' +${money(n(o['extra_price']))}' : ''}'),
                      onPressed: () => _extra(o),
                      onDeleted: () async {
                        await LocalStore.delete('combo_options', o['id']);
                        SyncService.instance.syncNow();
                        setState(() {});
                      },
                    ),
                ]),
              ]),
            ),
          ),
      ]),
    );
  }
}

/// Time-based prices: happy hour, lunch specials, early-bird.
class PriceRulesScreen extends StatefulWidget {
  const PriceRulesScreen({super.key});

  @override
  State<PriceRulesScreen> createState() => _PriceRulesScreenState();
}

class _PriceRulesScreenState extends State<PriceRulesScreen> {
  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  Future<void> _edit(Map<String, dynamic>? r) async {
    final name = TextEditingController(text: '${r?['name'] ?? 'Happy hour'}');
    final value = TextEditingController(text: r == null ? '20' : n(r['value']).toStringAsFixed(n(r['value']) % 1 == 0 ? 0 : 2));
    final days = <int>{...(r?['days'] is List ? (r!['days'] as List).map((e) => n(e).toInt()) : [1, 2, 3, 4, 5])};
    var from = TimeOfDay(hour: int.parse('${r?['start_time'] ?? '16:00'}'.substring(0, 2)), minute: int.parse('${r?['start_time'] ?? '16:00'}'.substring(3, 5)));
    var to = TimeOfDay(hour: int.parse('${r?['end_time'] ?? '18:00'}'.substring(0, 2)), minute: int.parse('${r?['end_time'] ?? '18:00'}'.substring(3, 5)));
    var kind = '${r?['kind'] ?? 'percent'}';
    String? cat = r?['category_id'] as String?;
    String? prod = r?['product_id'] as String?;
    var active = r?['active'] != false;
    final cats = Catalog.categories();
    final products = Catalog.products(null);
    String hm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(r == null ? 'New time-based price' : 'Edit ${r['name']}'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(controller: name, decoration: const InputDecoration(labelText: 'Name (shown on the till)')),
                const SizedBox(height: 8),
                Wrap(spacing: 6, children: [
                  for (var i = 1; i <= 7; i++)
                    FilterChip(label: Text(_days[i - 1]), selected: days.contains(i), onSelected: (v) => set(() => v ? days.add(i) : days.remove(i))),
                ]),
                const SizedBox(height: 8),
                Row(children: [
                  OutlinedButton(
                    onPressed: () async {
                      final t = await showTimePicker(context: ctx, initialTime: from);
                      if (t != null) set(() => from = t);
                    },
                    child: Text('From ${hm(from)}'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () async {
                      final t = await showTimePicker(context: ctx, initialTime: to);
                      if (t != null) set(() => to = t);
                    },
                    child: Text('To ${hm(to)}'),
                  ),
                ]),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'percent', label: Text('% off')),
                    ButtonSegment(value: 'price', label: Text('Fixed price')),
                  ],
                  selected: {kind},
                  onSelectionChanged: (v) => set(() => kind = v.first),
                ),
                TextField(
                  controller: value,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: kind == 'percent' ? 'Percent off' : 'Price', suffixText: kind == 'percent' ? '%' : null, prefixText: kind == 'price' ? 'R ' : null),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String?>(
                  value: prod,
                  decoration: const InputDecoration(labelText: 'One item (optional)'),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('- a whole category or everything -')),
                    for (final p in products) DropdownMenuItem<String?>(value: p['id'] as String, child: Text('${p['name']}')),
                  ],
                  onChanged: (v) => set(() => prod = v),
                ),
                if (prod == null)
                  DropdownButtonFormField<String?>(
                    value: cat,
                    decoration: const InputDecoration(labelText: 'Category'),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Everything on the menu')),
                      for (final c in cats) DropdownMenuItem<String?>(value: c['id'] as String, child: Text('${c['name']}')),
                    ],
                    onChanged: (v) => set(() => cat = v),
                  ),
                SwitchListTile(contentPadding: EdgeInsets.zero, value: active, onChanged: (v) => set(() => active = v), title: const Text('On')),
              ]),
            ),
          ),
          actions: [
            if (r != null)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Brand.red),
                onPressed: () async {
                  await LocalStore.delete('price_rules', r['id']);
                  if (ctx.mounted) Navigator.pop(ctx, false);
                },
                child: const Text('Delete'),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    final v = double.tryParse(value.text.replaceAll(',', '.'));
    if (ok == true && v != null && v >= 0 && (kind == 'price' || v <= 100) && days.isNotEmpty && name.text.trim().isNotEmpty) {
      final row = {
        'name': name.text.trim(),
        'days': (days.toList()..sort()),
        'start_time': hm(from),
        'end_time': hm(to),
        'kind': kind,
        'value': round2(v),
        'category_id': prod == null ? cat : null,
        'product_id': prod,
        'active': active,
      };
      if (r == null) {
        await LocalStore.insert('price_rules', {'id': LocalStore.newId(), ...row});
      } else {
        await LocalStore.patch('price_rules', r['id'], row);
      }
    }
    SyncService.instance.syncNow();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final rules = LocalStore.rows('price_rules')..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    final cats = {for (final c in LocalStore.rows('categories')) c['id']: c['name']};
    final prods = {for (final p in LocalStore.rows('products')) p['id']: p['name']};
    return Scaffold(
      appBar: AppBar(title: const Text('Time-based prices (happy hour)')),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _edit(null), icon: const Icon(Icons.add), label: const Text('New')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Prices change by themselves on the days and times set. The cheapest matching price is used; delivery app '
            'orders keep their own prices. Works without internet (the till\'s own clock).', style: TextStyle(color: Brand.muted)),
        for (final r in rules)
          Card(
            child: ListTile(
              onTap: () => _edit(r),
              leading: Icon(Icons.schedule, color: r['active'] == false ? Brand.muted : Brand.green),
              title: Text('${r['name']}${r['active'] == false ? ' (off)' : ''}'),
              subtitle: Text([
                (r['days'] is List ? (r['days'] as List).map((d) => _days[(n(d).toInt() - 1).clamp(0, 6)]).join(' ') : ''),
                '${'${r['start_time']}'.substring(0, 5)}-${'${r['end_time']}'.substring(0, 5)}',
                r['kind'] == 'price' ? money(n(r['value'])) : '${n(r['value']).toStringAsFixed(0)}% off',
                r['product_id'] != null ? '${prods[r['product_id']] ?? ''}' : (r['category_id'] != null ? '${cats[r['category_id']] ?? ''}' : 'everything'),
              ].join(' · ')),
            ),
          ),
      ]),
    );
  }
}

/// Gift vouchers sold: balance, who for, expiry; cancel one or find the ones below zero.
class VouchersScreen extends StatefulWidget {
  const VouchersScreen({super.key});

  @override
  State<VouchersScreen> createState() => _VouchersScreenState();
}

class _VouchersScreenState extends State<VouchersScreen> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final list = LocalStore.rows('vouchers')
        .where((v) => _q.isEmpty || '${v['code']} ${v['customer_name'] ?? ''} ${v['customer_phone'] ?? ''}'.toLowerCase().contains(_q))
        .toList()
      ..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
    final open = list.where((v) => v['active'] != false).fold<double>(0, (s, v) => s + n(v['balance']).toDouble());
    return Scaffold(
      appBar: AppBar(title: const Text('Gift vouchers')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Still to be spent: ${money(open)} (money already received; VAT is charged when a voucher is spent).',
            style: const TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        TextField(
          onChanged: (v) => setState(() => _q = v.toLowerCase()),
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Code, name or cell', isDense: true),
        ),
        const SizedBox(height: 8),
        for (final v in list)
          Card(
            child: ListTile(
              leading: Icon(Icons.card_giftcard, color: n(v['balance']) < 0 ? Brand.red : (v['active'] == false ? Brand.muted : Brand.green)),
              title: Text('${v['code']} · ${money(n(v['balance']))} of ${money(n(v['amount']))}'),
              subtitle: Text([
                if ('${v['customer_name'] ?? ''}'.isNotEmpty) '${v['customer_name']}',
                if ('${v['customer_phone'] ?? ''}'.isNotEmpty) '${v['customer_phone']}',
                if (v['expires_on'] != null) 'expires ${'${v['expires_on']}'.substring(0, 10)}',
                if (v['active'] == false) 'cancelled',
                if (n(v['balance']) < 0) 'BELOW ZERO (used twice offline)',
              ].join(' · ')),
              trailing: v['active'] == false
                  ? null
                  : TextButton(
                      onPressed: () async {
                        await LocalStore.patch('vouchers', v['id'], {'active': false});
                        SyncService.instance.syncNow();
                        setState(() {});
                      },
                      child: const Text('Cancel it'),
                    ),
            ),
          ),
      ]),
    );
  }
}
