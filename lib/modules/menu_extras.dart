import 'dart:math';

import 'package:flutter/material.dart';

import '../auth/auth_service.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'modules.dart';

/// Menu extras module: combos (meal deals), time-based prices (happy hour), gift vouchers and a
/// service charge. Barcodes and items sold by weight belong to the Barcodes module. All of it is
/// worked out on the till from synced tables, so it works offline.
class MenuExtras {
  MenuExtras._();

  static const key = 'menu_extras';
  static const barcodesKey = 'barcodes';
  static bool get enabled => Modules.on(key);
  static bool get barcodes => Modules.on(barcodesKey);

  static const allergenList = [
    'gluten', 'dairy', 'eggs', 'peanuts', 'tree nuts', 'soy', 'fish', 'shellfish', 'sesame', 'celery', 'mustard', 'sulphites',
  ];

  static List<String> allergensOf(Map<String, dynamic> p) {
    final v = p['allergens'];
    return v is List ? v.map((e) => '$e').where((e) => e.isNotEmpty).toList() : const [];
  }

  // ── time-based prices ─────────────────────────────────────────────────

  static String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  static bool _ruleOn(Map<String, dynamic> r, DateTime now) {
    if (r['active'] == false) return false;
    final days = r['days'] is List ? (r['days'] as List).map((e) => n(e).toInt()).toSet() : {1, 2, 3, 4, 5, 6, 7};
    if (!days.contains(now.weekday)) return false;
    final from = '${r['start_time'] ?? '00:00'}'.substring(0, 5);
    final to = '${r['end_time'] ?? '23:59'}'.substring(0, 5);
    final t = _hm(now);
    // A rule over midnight (22:00-02:00) is on before "to" or after "from".
    return from.compareTo(to) <= 0 ? (t.compareTo(from) >= 0 && t.compareTo(to) <= 0) : (t.compareTo(from) >= 0 || t.compareTo(to) <= 0);
  }

  /// The price to charge now: the delivery app's own price, else the best happy-hour price.
  /// Returns (price, rule name or null).
  static (double, String?) priceFor(Map<String, dynamic> p, {String? channel, DateTime? at}) {
    final base = n(p['price']).toDouble();
    if (channel != null && channel.isNotEmpty) {
      final cp = p['channel_prices'];
      if (cp is Map && cp[channel] != null && n(cp[channel]) > 0) return (round2(n(cp[channel])), 'channel:$channel');
      return (base, null);
    }
    if (!enabled) return (base, null);
    final now = at ?? DateTime.now();
    double best = base;
    String? name;
    for (final r in LocalStore.rows('price_rules')) {
      if (!_ruleOn(r, now)) continue;
      if (r['product_id'] != null && r['product_id'] != p['id']) continue;
      if (r['product_id'] == null && r['category_id'] != null && r['category_id'] != p['category_id']) continue;
      final v = n(r['value']).toDouble();
      final price = r['kind'] == 'price' ? v : base * (1 - v / 100);
      if (price >= 0 && price < best - 0.004) {
        best = round2(price);
        name = '${r['name']}';
      }
    }
    return (best, name);
  }

  /// Happy-hour rules on right now (for a banner on the till).
  static List<String> rulesOnNow() =>
      enabled ? LocalStore.rows('price_rules').where((r) => _ruleOn(r, DateTime.now())).map((r) => '${r['name']}').toList() : const [];

  // ── combos ────────────────────────────────────────────────────────────

  static List<Map<String, dynamic>> comboGroups(String productId) =>
      LocalStore.rows('combo_groups').where((g) => g['product_id'] == productId).toList()
        ..sort((a, b) => n(a['sort_order']).compareTo(n(b['sort_order'])));

  static List<Map<String, dynamic>> comboOptions(String groupId) =>
      LocalStore.rows('combo_options').where((o) => o['group_id'] == groupId).toList()
        ..sort((a, b) => n(a['sort_order']).compareTo(n(b['sort_order'])));

  static bool isCombo(String productId) => enabled && comboGroups(productId).isNotEmpty;

  /// Asks for the combo's choices. Returns the chosen options (option rows with the product), or null.
  static Future<List<Map<String, dynamic>>?> pickCombo(BuildContext context, Map<String, dynamic> combo) async {
    final groups = comboGroups(combo['id'] as String);
    final products = {for (final p in LocalStore.rows('products')) p['id']: p};
    final chosen = <String, List<String>>{for (final g in groups) g['id'] as String: <String>[]};
    return showDialog<List<Map<String, dynamic>>>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        String? missing;
        for (final g in groups) {
          if (chosen[g['id']]!.length < n(g['min_choices']).toInt()) {
            missing ??= g['name'] as String;
          }
        }
        return AlertDialog(
          title: Text('${combo['name']}'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final g in groups) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 10, bottom: 6),
                    child: Text('${g['name']}${n(g['max_choices']) > 1 ? ' (up to ${g['max_choices']})' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final o in comboOptions(g['id'] as String))
                      if (products[o['product_id']] != null && products[o['product_id']]!['active'] != false)
                        ChoiceChip(
                          label: Text('${products[o['product_id']]!['name']}'
                              '${n(o['extra_price']) > 0 ? ' +${money(n(o['extra_price']))}' : ''}'),
                          selected: chosen[g['id']]!.contains(o['id']),
                          onSelected: (on) => set(() {
                            final list = chosen[g['id']]!;
                            if (on) {
                              if (n(g['max_choices']).toInt() <= 1) list.clear();
                              if (list.length < n(g['max_choices']).toInt()) list.add(o['id'] as String);
                            } else {
                              list.remove(o['id']);
                            }
                          }),
                        ),
                  ]),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: missing != null
                  ? null
                  : () {
                      final out = <Map<String, dynamic>>[];
                      for (final g in groups) {
                        for (final id in chosen[g['id']]!) {
                          final o = LocalStore.row('combo_options', id)!;
                          out.add({...o, 'product': products[o['product_id']]});
                        }
                      }
                      Navigator.pop(ctx, out);
                    },
              child: Text(missing != null ? 'Choose: $missing' : 'Add to order'),
            ),
          ],
        );
      }),
    );
  }

  // ── items sold by weight ──────────────────────────────────────────────

  static Future<double?> askWeight(BuildContext context, Map<String, dynamic> p) async {
    final c = TextEditingController();
    return showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${p['name']} - weight'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Weight in kg (e.g. 0.350)',
            helperText: '${money(n(p['price']))} per kg',
            suffixText: 'kg',
          ),
          onSubmitted: (v) {
            final kg = double.tryParse(v.replaceAll(',', '.'));
            if (kg != null && kg > 0 && kg < 1000) Navigator.pop(ctx, kg);
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final kg = double.tryParse(c.text.replaceAll(',', '.'));
              if (kg != null && kg > 0 && kg < 1000) Navigator.pop(ctx, kg);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }

  static Map<String, dynamic>? productByBarcode(String code) {
    final c = code.trim();
    if (c.isEmpty) return null;
    for (final p in LocalStore.rows('products')) {
      if (p['active'] != false && '${p['barcode'] ?? ''}'.trim() == c) return p;
    }
    return null;
  }

  // ── service charge ────────────────────────────────────────────────────

  static double get servicePct => Modules.value<double>('service_charge_pct', 0);
  static int get serviceMinGuests => Modules.value<int>('service_charge_guests', 8);

  /// Adds the service charge line to a table bill when the setting asks for it (asks first).
  static Future<void> maybeAddServiceCharge(BuildContext context, String orderId) async {
    if (!enabled || servicePct <= 0 || !dbHas('order_items', 'kind')) return;
    final o = LocalStore.row('orders', orderId);
    if (o == null || o['order_type'] != 'eat_in' || o['paid'] == true) return;
    final items = OrderRepo.liveItemsFor(orderId);
    if (items.any((i) => i['kind'] == 'service_charge')) return;
    final guests = n(o['guests']).toInt();
    if (guests < serviceMinGuests) return;
    final food = items.fold<double>(0, (s, i) => s + n(i['qty']) * n(i['unit_price']).toDouble());
    final amount = round2(food * servicePct / 100);
    if (amount <= 0) return;
    final add = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add the service charge?'),
        content: Text('$guests guests: ${servicePct.toStringAsFixed(servicePct % 1 == 0 ? 0 : 1)}% service charge = ${money(amount)}.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add it')),
        ],
      ),
    );
    if (add != true) return;
    await LocalStore.insert('order_items', {
      'id': LocalStore.newId(),
      'order_id': orderId,
      'product_id': null,
      'name': 'Service charge ${servicePct.toStringAsFixed(servicePct % 1 == 0 ? 0 : 1)}%',
      'qty': 1,
      'unit_price': amount,
      'modifier_ids': <String>[],
      'vat_type': 'standard',
      'done': true,
      'voided': false,
      'added_later': true,
      'kind': 'service_charge',
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    await OrderRepo.recalc(orderId);
    SyncService.instance.syncNow();
  }

  // ── gift vouchers ─────────────────────────────────────────────────────

  static String newVoucherCode() {
    const letters = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return 'GV-${List.generate(4, (_) => letters[r.nextInt(letters.length)]).join()}-'
        '${List.generate(4, (_) => letters[r.nextInt(letters.length)]).join()}';
  }

  static Map<String, dynamic>? voucherByCode(String code) {
    final c = code.trim().toUpperCase();
    for (final v in LocalStore.rows('vouchers')) {
      if ('${v['code']}'.toUpperCase() == c) return v;
    }
    return null;
  }

  /// Balance as this till knows it: the server's balance less voucher payments not sent yet.
  static double voucherBalance(Map<String, dynamic> v) {
    var b = n(v['balance']).toDouble();
    for (final e in LocalStore.pending()) {
      final it = e.value;
      if (it['table'] != 'payments' || it['op'] != 'insert') continue;
      final row = it['row'] as Map;
      if (row['method'] == 'voucher' && '${row['reference'] ?? ''}'.toUpperCase() == '${v['code']}'.toUpperCase()) {
        b -= n(row['amount']).toDouble();
      }
    }
    return round2(b);
  }

  /// Asks for a voucher code and returns a voucher payment for up to [due], or null.
  static Future<Map<String, dynamic>?> voucherPayment(BuildContext context, double due) async {
    final c = TextEditingController();
    String? err;
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        void use() {
          final v = voucherByCode(c.text);
          if (v == null) return set(() => err = 'No voucher with that code on this till. Check the code (or sync).');
          if (v['active'] == false) return set(() => err = 'That voucher has been cancelled.');
          final exp = v['expires_on'] == null ? null : DateTime.tryParse('${v['expires_on']}');
          if (exp != null && exp.isBefore(DateTime.now().subtract(const Duration(days: 1)))) {
            return set(() => err = 'That voucher expired on ${'${v['expires_on']}'.substring(0, 10)}.');
          }
          final bal = voucherBalance(v);
          if (bal <= 0.004) return set(() => err = 'That voucher has nothing left on it.');
          final amount = round2(min(bal, due));
          Navigator.pop(ctx, {'method': 'voucher', 'amount': amount, 'tip': 0.0, 'reference': '${v['code']}'});
        }

        return AlertDialog(
          title: const Text('Pay with a gift voucher'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(labelText: 'Voucher code', hintText: 'GV-XXXX-XXXX'),
              onSubmitted: (_) => use(),
            ),
            if (err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: const TextStyle(color: Brand.red))),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: use, child: const Text('Use voucher')),
          ],
        );
      }),
    );
  }

  /// Sells a gift voucher: makes the voucher and returns the order line for it (no VAT: VAT is
  /// charged when the voucher is spent), or null.
  static Future<CartLine?> sellVoucher(BuildContext context) async {
    final amount = TextEditingController(text: '200');
    final name = TextEditingController();
    final phone = TextEditingController();
    final months = Modules.value<int>('voucher_months', 12);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sell a gift voucher'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: amount, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Value', prefixText: 'R ')),
          TextField(controller: name, decoration: const InputDecoration(labelText: 'For (name, optional)')),
          TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Cell (optional)')),
          const SizedBox(height: 8),
          Text(months > 0 ? 'Valid for $months months.' : 'Does not expire.', style: const TextStyle(color: Brand.muted)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add to order')),
        ],
      ),
    );
    final value = double.tryParse(amount.text.replaceAll(',', '.'));
    if (ok != true || value == null || value <= 0 || value > 100000) return null;
    final code = newVoucherCode();
    final now = DateTime.now();
    await LocalStore.insert('vouchers', {
      'id': LocalStore.newId(),
      'code': code,
      'amount': round2(value),
      'balance': round2(value),
      'customer_name': name.text.trim().isEmpty ? null : name.text.trim(),
      'customer_phone': phone.text.trim().isEmpty ? null : phone.text.trim(),
      if (months > 0) 'expires_on': DateTime(now.year, now.month + months, now.day).toIso8601String().substring(0, 10),
      'active': true,
      'created_by': AuthService.instance.currentUserId,
    });
    return CartLine(productId: '', name: 'Gift voucher $code', price: round2(value), vatType: 'exempt', kind: 'voucher');
  }
}
