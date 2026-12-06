import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../platform/auto_backup.dart';
import '../theme.dart';
import 'loyalty.dart';
import 'modules.dart';
import 'owner_summary.dart';
import 'delivery.dart';
import 'menu_extras_screens.dart';
import 'accounting_export.dart';
import 'head_office.dart';

/// Units counted in whole pieces (the "Whole units" module keeps these free of fractions).
const pieceUnits = {'pc', 'pcs', 'piece', 'pieces', 'each', 'ea', 'unit', 'units'};
bool isPieceUnit(dynamic unit) => pieceUnits.contains('${unit ?? ''}'.trim().toLowerCase());

/// Settings > Modules: optional features an admin can switch on or off. Everything here works
/// offline on a store database; the few parts that need the internet say so.
class ModulesTab extends StatefulWidget {
  const ModulesTab({super.key});

  @override
  State<ModulesTab> createState() => _ModulesTabState();
}

class _ModulesTabState extends State<ModulesTab> {
  String? _msg;
  bool _err = false;

  // One text box controller per setting, kept while the tab is open (typing is never reset).
  final Map<String, TextEditingController> _ctrls = {};
  TextEditingController _ctrl(String key, String value) {
    final c = _ctrls.putIfAbsent(key, () => TextEditingController(text: value));
    return c;
  }

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _set(Map<String, dynamic> v) async {
    if (!Modules.available) {
      _say('This database has not had the modules update yet, so switches cannot be saved. '
          'Open RestoPOS on the server PC once (store database) or apply the update (cloud).', error: true);
      return;
    }
    // Switching staff hours off: offer to end the shifts that are still open.
    if (v[Modules.staffHours] == false) {
      final open = LocalStore.rows('staff_shifts').where((s) => s['clock_out'] == null).toList();
      if (open.isNotEmpty && mounted) {
        final close = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('${open.length} ${open.length == 1 ? 'person is' : 'people are'} still clocked in'),
            content: const Text('Clock them out now? Otherwise their shifts stay open until the module is on again.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Leave them open')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clock them out')),
            ],
          ),
        );
        if (close == true) {
          final now = DateTime.now().toUtc().toIso8601String();
          for (final sh in open) {
            await LocalStore.patch('staff_shifts', sh['id'], {'clock_out': now});
          }
        }
      }
    }
    await Modules.set(v);
    if (mounted) setState(() {});
  }

  void _say(String m, {bool error = false}) => setState(() {
        _msg = m;
        _err = error;
      });

  Widget _module({
    required String key,
    required IconData icon,
    required String title,
    required String text,
    List<Widget> settings = const [],
    String? note,
  }) {
    final on = Modules.on(key);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: on ? Brand.navy : const Color(0xFFE9EDF5), borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: on ? Brand.gold : Brand.muted),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(text, style: const TextStyle(color: Brand.muted)),
                if (note != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(note, style: const TextStyle(color: Brand.amber, fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                if (!Modules.licensed(key))
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text('Not included in this store\'s licence. Ask your RestoPOS supplier to add it.',
                        style: TextStyle(color: Brand.red, fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
              ]),
            ),
            Switch(value: on, onChanged: Modules.licensed(key) ? (v) => _set({key: v}) : null),
          ]),
          if (on && settings.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 54, top: 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: settings),
            ),
        ]),
      ),
    );
  }

  Widget _switch(String key, String label, {bool fallback = false, String? help}) => SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        value: Modules.value<bool>(key, fallback),
        onChanged: (v) => _set({key: v}),
        title: Text(label),
        subtitle: help == null ? null : Text(help),
      );

  Widget _number(String key, String label, num fallback, {String prefix = '', String? help, bool decimals = false}) {
    final c = _ctrl(key, '${Modules.value<num>(key, fallback)}');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        width: 320,
        child: TextField(
          controller: c,
          keyboardType: TextInputType.numberWithOptions(decimal: decimals),
          decoration: InputDecoration(labelText: label, prefixText: prefix, helperText: help, helperMaxLines: 3, isDense: true),
          onSubmitted: (v) {
            final x = decimals ? double.tryParse(v.replaceAll(',', '.')) : int.tryParse(v);
            if (x != null && x >= 0) _set({key: x});
          },
          onTapOutside: (_) {
            final x = decimals ? double.tryParse(c.text.replaceAll(',', '.')) : int.tryParse(c.text);
            if (x != null && x >= 0 && x != Modules.value<num>(key, fallback)) _set({key: x});
          },
        ),
      ),
    );
  }

  Widget _text(String key, String label, String fallback, {String? help}) {
    final c = _ctrl(key, Modules.value<String>(key, fallback));
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        width: 420,
        child: TextField(
          controller: c,
          decoration: InputDecoration(labelText: label, helperText: help, helperMaxLines: 3, isDense: true),
          onSubmitted: (v) => _set({key: v.trim()}),
          onTapOutside: (_) {
            if (c.text.trim() != Modules.value<String>(key, fallback)) _set({key: c.text.trim()});
          },
        ),
      ),
    );
  }

  /// Kitchen module: keep a whole category (e.g. Drinks) off the kitchen screen in one go.
  Widget _kitchenCategories() {
    final cats = LocalStore.rows('categories').toList()..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    final products = LocalStore.rows('products');
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final c in cats)
        Builder(builder: (_) {
          final inCat = products.where((p) => p['category_id'] == c['id']).toList();
          if (inCat.isEmpty) return const SizedBox.shrink();
          final off = inCat.where((p) => p['send_to_kitchen'] == false).length;
          final allOff = off == inCat.length;
          return FilterChip(
            label: Text('${c['name']}${off > 0 && !allOff ? ' ($off of ${inCat.length} off)' : ''}'),
            selected: !allOff,
            avatar: Icon(allOff ? Icons.no_food_outlined : Icons.restaurant, size: 18),
            onSelected: (kitchen) async {
              for (final p in inCat) {
                if ((p['send_to_kitchen'] != false) != kitchen) {
                  await LocalStore.patch('products', p['id'], {'send_to_kitchen': kitchen});
                }
              }
              SyncService.instance.syncNow();
              if (mounted) setState(() {});
            },
          );
        }),
    ]);
  }

  /// Whole units module: piece items whose stock is a fraction, and a one-tap fix.
  List<Map<String, dynamic>> get _fractional => LocalStore.rows('stock_items')
      .where((s) => s['active'] != false && isPieceUnit(s['unit']))
      .where((s) => (n(s['qty_on_hand']) - n(s['qty_on_hand']).round()).abs() > 0.0001)
      .toList();

  /// Recipes that use part of a piece, or waste % on a piece item: these are what make stock drift.
  List<String> get _fractionalRecipes {
    final out = <String>{};
    for (final r in LocalStore.rows('recipe_lines')) {
      final s = LocalStore.row('stock_items', r['stock_item_id']);
      if (s == null || !isPieceUnit(s['unit'])) continue;
      final q = n(r['qty']).toDouble();
      if (q != q.roundToDouble() || n(r['waste_pct']) > 0) {
        out.add('${LocalStore.row('products', r['product_id'])?['name'] ?? '?'} (${s['name']})');
      }
    }
    return out.toList()..sort();
  }

  Future<void> _roundPieces() async {
    final list = _fractional;
    if (list.isEmpty) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Round ${list.length} item${list.length == 1 ? '' : 's'} to whole pieces?'),
        content: Text([
          for (final s in list.take(12))
            '${s['name']}: ${n(s['qty_on_hand']).toStringAsFixed(2)} → ${n(s['qty_on_hand']).round()} ${s['unit']}',
          if (list.length > 12) '... and ${list.length - 12} more',
          '',
          'Each change is saved as a stock correction with the reason "Rounded to whole pieces".',
        ].join('\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Round them')),
        ],
      ),
    );
    if (go != true) return;
    var done = 0;
    try {
      for (final s in list) {
        // Each item is read fresh from the database first, so a sale made a moment ago (or a
        // second press of the button) never rounds the same item twice.
        final fresh = await AppDb.timed(
            AppDb.from('stock_items').select('id,qty_on_hand').eq('id', s['id']).maybeSingle());
        if (fresh == null) continue;
        final q = n((fresh as Map)['qty_on_hand']).toDouble();
        final delta = double.parse((q.round() - q).toStringAsFixed(4));
        if (delta == 0) continue;
        await AppDb.timed(AppDb.from('stock_movements').insert({
          'stock_item_id': s['id'],
          'qty_change': delta,
          'reason': 'adjustment',
          'note': 'Rounded to whole pieces',
        }));
        done++;
      }
      _say('Rounded $done item${done == 1 ? '' : 's'} to whole pieces.');
    } catch (e) {
      _say('Rounding needs the database connection${done > 0 ? ' ($done rounded before it stopped)' : ''}. '
          'Try again when the till is connected.', error: true);
    }
    // Refresh this till's stock either way, so the list above is right.
    try {
      await SyncService.instance.syncAllNow();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// Loyalty: the list of cards that went below zero, with a way to put one back to zero.
  Future<void> _cardsBelowZero() async {
    final rows = await Loyalty.belowZero();
    if (!mounted) return;
    if (rows == null) {
      _say('The list needs the database connection. Try again when the till is connected.', error: true);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Loyalty cards below zero'),
          content: SizedBox(
            width: 460,
            child: rows.isEmpty
                ? const Text('No card is below zero.')
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final r in List.of(rows))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('${r['customer_name'] ?? 'No name'} · +${r['phone']}'),
                        subtitle: Text('${r['stamps']} stamps · last used ${'${r['last_at'] ?? ''}'.split('T').first.split(' ').first}'),
                        trailing: TextButton(
                          child: const Text('Set to 0'),
                          onPressed: () async {
                            await Loyalty.setToZero('${r['phone']}', n(r['stamps']).toInt(), r['customer_name'] as String?);
                            setD(() => rows.remove(r));
                          },
                        ),
                      ),
                  ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final frac = _fractional;
    return ListView(padding: const EdgeInsets.fromLTRB(24, 16, 24, 24), children: [
      const Text(
          'Switch on only what this business needs. Each module is off until you switch it on, and switching it off '
          'again just hides it - nothing already saved is deleted. Modules apply to every till and work offline.',
          style: TextStyle(color: Brand.muted)),
      if (!Modules.available)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
              'This database has not had the modules update yet, so modules cannot be switched on. On a store database, '
              'open RestoPOS on the server PC once and it updates itself. A cloud database needs the update applied.',
              style: TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
        ),
      if (_msg != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(_msg!, style: TextStyle(color: _err ? Brand.red : Brand.green, fontWeight: FontWeight.w700)),
        ),
      const SizedBox(height: 12),
      _module(
        key: Modules.blindCashup,
        icon: Icons.visibility_off_outlined,
        title: 'Blind cash-up',
        text: 'Staff count the drawer without seeing what it should hold, before or after saving, so a short count '
            'cannot be "adjusted" to match. Only admins see the expected amount and the difference (and the cash '
            'takings on the dashboard).',
        settings: [
          _switch('blind_cashup_admins', 'Admins count blind too',
              help: 'On: an admin who counts sees the result only after saving. Off: admins see the expected amount while counting.'),
        ],
      ),
      _module(
        key: Modules.kitchenItems,
        icon: Icons.soup_kitchen_outlined,
        title: 'Kitchen or not, per item',
        text: 'Choose which menu items go to the kitchen. Items such as drinks then stay off the kitchen screen and '
            'kitchen slip, and an order with only those items skips the kitchen.',
        settings: [
          const Text('Tap a category to keep it off (or on) the kitchen in one go. Single items: Menu > Edit > '
              '"Goes to the kitchen".', style: TextStyle(color: Brand.muted, fontSize: 12)),
          const SizedBox(height: 8),
          _kitchenCategories(),
        ],
      ),
      _module(
        key: Modules.busyTables,
        icon: Icons.table_restaurant_outlined,
        title: 'Busy tables and open orders',
        text: 'The table picker shows which tables have an open order, for how long and how much. Picking a busy '
            'table offers to add to its order. Open orders show the table, customer, kitchen progress and waiting time.',
      ),
      _module(
        key: Modules.dashboard,
        icon: Icons.insights_outlined,
        title: 'Fuller dashboard',
        text: 'Today against the same day last week, sales by hour, top sellers, low stock and unpaid orders on the '
            'dashboard.',
      ),
      _module(
        key: Modules.poSuggestions,
        icon: Icons.playlist_add_check_outlined,
        title: 'Purchase order suggestions',
        text: 'One tap fills a purchase order for a supplier: what was used recently plus the minimum level, less '
            'what is on hand.',
        settings: [
          _number('po_days', 'Days of sales to cover', 7, help: 'Usually the days until the next delivery.'),
        ],
      ),
      _module(
        key: Modules.backup,
        icon: Icons.backup_outlined,
        title: 'Nightly backup',
        text: 'A full copy of the store database every night, into a folder such as a USB stick or second drive, '
            'with a warning on every till when backups stop.',
        settings: [
          Text(
              AutoBackup.instance.supported
                  ? 'Choose the folder and time under Settings > Backups & tools on the server PC.'
                  : 'Set it up on the server PC (the Windows PC with PostgreSQL) under Settings > Backups & tools.',
              style: const TextStyle(color: Brand.muted, fontSize: 12)),
        ],
      ),
      _module(
        key: Modules.staffHours,
        icon: Icons.punch_clock_outlined,
        title: 'Staff clock-in and hours',
        text: 'Staff clock in and out on the till. Staff > Hours shows hours per person for any dates, works out '
            'wages from each person\'s hourly rate, and can add them as a wages expense in Finance.',
        settings: [
          _switch('clock_prompt', 'Ask staff to clock in when they sign in', fallback: true),
        ],
      ),
      _module(
        key: Modules.cardMachine,
        icon: Icons.credit_card_outlined,
        title: 'Card machine details',
        text: 'The card amount is filled in for the cashier, and the slip number, card type and last 4 digits from '
            'the card machine slip are saved with the payment, so card payments can be matched to the machine.',
        note: 'A direct link to the machine (sending the amount automatically) needs the machine maker\'s app and your '
            'merchant details (e.g. Yoco or your bank\'s Speedpoint) and an internet connection on the machine.',
        settings: [
          _text('card_machine_name', 'Card machine name', 'card machine', help: 'Shown to the cashier, e.g. Yoco or Speedpoint.'),
          _switch('card_slip_required', 'The slip number must be filled in', fallback: true),
          _switch('card_brand_ask', 'Ask the card type and last 4 digits', fallback: false),
        ],
      ),
      _module(
        key: Modules.wholeUnits,
        icon: Icons.exposure_zero_outlined,
        title: 'Whole units for pieces',
        text: 'Items counted in pieces (pc, each) stay whole numbers: recipes must use whole pieces, and stock that '
            'drifted into fractions can be rounded in one tap.',
        settings: [
          Text(frac.isEmpty
              ? 'All piece items are whole numbers.'
              : '${frac.length} piece item${frac.length == 1 ? ' has' : 's have'} a fraction, e.g. '
                  '${frac.first['name']} ${n(frac.first['qty_on_hand']).toStringAsFixed(2)} ${frac.first['unit']}.'),
          const SizedBox(height: 6),
          if (frac.isNotEmpty)
            FilledButton.tonal(onPressed: _roundPieces, child: const Text('Round them to whole pieces')),
          Builder(builder: (_) {
            final recipes = _fractionalRecipes;
            if (recipes.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                  'Recipes that use part of a piece or a waste % (fix these under Menu > recipe, or stock will drift again): '
                  '${recipes.take(6).join(', ')}${recipes.length > 6 ? ' and ${recipes.length - 6} more' : ''}.',
                  style: const TextStyle(color: Brand.red, fontSize: 12)),
            );
          }),
        ],
      ),
      _module(
        key: Modules.receiptsLoyalty,
        icon: Icons.loyalty_outlined,
        title: 'WhatsApp receipts and loyalty card',
        text: 'Send the receipt to the customer\'s WhatsApp, and give a stamp for each order with the customer\'s '
            'phone number. After enough stamps the customer gets a reward off an order.',
        note: 'Sending by WhatsApp needs internet at that moment. Stamps and rewards work offline.',
        settings: [
          _switch('whatsapp_receipts', 'Show "WhatsApp" on receipts', fallback: true),
          _text('phone_country_code', 'Country code for cell numbers', '27',
              help: 'Numbers typed as 082... are sent as +27 82... (South Africa is 27).'),
          _switch('loyalty_on', 'Loyalty stamp card', fallback: true),
          if (Modules.value<bool>('loyalty_on', true)) ...[
            _number('loyalty_needed', 'Stamps for a reward', 10),
            _number('loyalty_min_spend', 'Spend for a stamp', 50, prefix: 'R ', decimals: true,
                help: 'Orders below this amount get no stamp.'),
            _number('loyalty_reward', 'Reward value', 50, prefix: 'R ', decimals: true,
                help: 'Taken off the order when the customer uses the reward.'),
            _text('loyalty_reward_name', 'Reward description', 'R50 off your order'),
            OutlinedButton.icon(
              icon: const Icon(Icons.warning_amber_rounded),
              label: const Text('Cards below zero'),
              onPressed: _cardsBelowZero,
            ),
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                  'If two tills without a connection both let a customer use the same reward, the card goes below zero '
                  'and the next reward waits until enough stamps are earned again.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
            ),
          ],
        ],
      ),
      _module(
        key: 'floor_plan',
        icon: Icons.table_restaurant_outlined,
        title: 'Floor plan and table management',
        text: 'A live floor plan on the till: guests, waiter, bill value, time at the table and status for every table. '
            'Transfer and join tables, combine bills, split a bill or move items between bills. Draw the plan under '
            'Settings > Floor plan.',
      ),
      _module(
        key: OwnerSummary.key,
        icon: Icons.summarize_outlined,
        title: 'Owner\'s daily summary',
        text: 'The day\'s sales, payments, cash short or over, cancellations, refunds and top sellers, sent to the owner '
            'by WhatsApp (ready to send at closing) or by email automatically at a set time.',
        note: 'WhatsApp and email need internet at that moment; the email waits and tries again until it has gone.',
        settings: const [OwnerSummarySettings()],
      ),
      _module(
        key: 'menu_extras',
        icon: Icons.fastfood_outlined,
        title: 'Meal deals, happy hour, gift vouchers and service charge',
        text: 'Meal deals with choices (set up per item under Menu), prices that change by day and time, gift vouchers '
            'sold and spent at the till, and a service charge for bigger tables.',
        settings: [
          _number('service_charge_pct', 'Service charge', 0, prefix: '', decimals: true,
              help: 'Percent added to table bills (asked when the bill is printed or paid). 0 = no service charge.'),
          _number('service_charge_guests', 'Service charge from this many guests', 8),
          _number('voucher_months', 'Gift vouchers are valid for (months, 0 = no expiry)', 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PriceRulesScreen())),
              icon: const Icon(Icons.schedule),
              label: const Text('Happy hour and time-based prices'),
            ),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VouchersScreen())),
              icon: const Icon(Icons.card_giftcard),
              label: const Text('Gift vouchers sold'),
            ),
          ]),
        ],
      ),
      _module(
        key: 'barcodes',
        icon: Icons.qr_code_scanner,
        title: 'Barcodes and items sold by weight',
        text: 'Scan a barcode to add the item (any USB barcode scanner). Items sold by weight ask the weight and charge '
            'the price per kg. Set the barcode and "Sold by weight" per item under Menu.',
      ),
      _module(
        key: Delivery.key,
        icon: Icons.delivery_dining,
        title: 'Delivery apps (Uber Eats, Mr D, Bolt Food)',
        text: 'Mark an order as coming from a delivery app: it uses that app\'s prices, is paid "in the app", and the '
            'report shows each app\'s sales, commission and what it owes you.',
        settings: const [DeliverySettings()],
      ),
      _module(
        key: 'reservations',
        icon: Icons.event_seat_outlined,
        title: 'Reservations',
        text: 'Book tables for a day and time. Today\'s bookings show on the floor plan, and a booking is seated in one tap.',
        settings: [
          _number('reservation_minutes', 'A booking lasts (minutes)', 90),
        ],
      ),
      _module(
        key: HeadOffice.key,
        icon: Icons.apartment,
        title: 'Head office for several stores',
        text: 'Each store\'s server PC sends its day figures to head office whenever it has internet. The owner sees every '
            'store side by side, sends price changes to all stores, and stores send stock to each other.',
        note: 'Needs a head office cloud database and internet for the figures; selling never waits for it.',
        settings: const [HeadOfficeSettings()],
      ),
      _module(
        key: 'accounting_export',
        icon: Icons.account_balance_outlined,
        title: 'Sage and Xero export',
        text: 'Download the sales, VAT and payments per day as a journal file Sage Business Cloud or Xero can import. '
            'Set your account codes once.',
        settings: const [AccountingSettings()],
      ),
    ]);
  }
}
