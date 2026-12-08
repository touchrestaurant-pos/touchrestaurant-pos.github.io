import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../modules/modules.dart';
import '../modules/loyalty.dart';
import '../auth/auth_service.dart';
import '../auth/permissions.dart';
import '../data/local_store.dart';
import '../data/media_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../receipt/receipt_service.dart';
import '../theme.dart';
import '../modules/floor_plan.dart';
import '../modules/floor_plan_view.dart';
import '../modules/menu_extras.dart';
import '../modules/delivery.dart';
import '../widgets/payment_dialog.dart';
import '../customer_display/display_link.dart';
import '../data/app_db.dart';
import '../data/db_error.dart';

bool get _isManager => const ['admin', 'supervisor'].contains(AuthService.instance.role);

/// Cashiers may give up to this much discount; supervisors and admins any amount.
// The limit is now set per cashier (Staff > Permissions); see Perms.maxDiscountPct.

/// Take an order: pick items, add special requests, discount, pay now (or split
/// the bill), or send it and pay later. Also tables and open orders.
class CashierScreen extends StatefulWidget {
  const CashierScreen({super.key});

  @override
  State<CashierScreen> createState() => _CashierScreenState();
}

class _CashierScreenState extends State<CashierScreen> {
  String? _catId;
  final List<CartLine> _cart = [];
  String _type = 'take_away'; // most orders are take away; Table and Delivery are a tap away
  final _table = TextEditingController();
  final _custName = TextEditingController();
  final _custPhone = TextEditingController();
  final _custAddress = TextEditingController();
  String _view = 'menu'; // menu, tables
  double _discount = 0;
  String _discountReason = '';
  String? _discountApproval;
  bool _rewardUsed = false; // loyalty module: the customer's reward is on this order

  /// Floor plan module: guests at the table being opened.
  int? _guests;

  /// Delivery apps module: the app this order came from (null = in the store).
  String? _channel;

  /// Barcodes module: characters typed very fast (a scanner), finished by Enter.
  final _scan = StringBuffer();
  DateTime _scanAt = DateTime(2000);

  /// When set, the cart adds items to this unpaid order instead of a new one.
  String? _editingOrderId;

  /// Quick find on the menu (F2). Searches every category.
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _cartScroll = ScrollController();

  /// The menu item tapped last, highlighted in the order so the cashier sees where it went.
  String? _lastProductId;

  double get _itemsTotal => round2(_cart.fold<double>(0.0, (s, l) => s + l.total));
  Totals get _totals => Totals(_itemsTotal, _discount, vatRate(),
      standardTotal: _cart.where((l) => l.vatType == 'standard').fold<double>(0.0, (s, l) => s + l.total));
  int get _count => _cart.fold<int>(0, (s, l) => s + l.qty);
  Map<String, dynamic>? get _editingOrder =>
      _editingOrderId == null ? null : LocalStore.row('orders', _editingOrderId);

  /// Tells the customer display (if this PC has one) what is on the order now.
  void _pushDisplay() {
    final d = CustomerDisplay.instance;
    if (!d.enabled) return;
    final t = _totals;
    d.showOrder(
      lines: [
        for (final l in _cart)
          {'name': l.name, 'qty': l.qty, 'unit': l.unitPrice, 'total': l.total, 'notes': l.notes},
      ],
      total: t.total,
      discount: _discount,
      vat: t.vat,
      orderType: _type,
      table: _type == 'eat_in' ? _table.text : null,
    );
  }

  /// A phone-sized screen (a waiter's phone), not a till or tablet.
  bool get _phoneSized {
    final v = WidgetsBinding.instance.platformDispatcher.views;
    if (v.isEmpty) return false;
    return v.first.physicalSize.width / v.first.devicePixelRatio < 700;
  }

  /// True when an admin has already closed today at the cash-up. Sales are still
  /// accepted (a till must never refuse a customer), but they will not be in the
  /// frozen day-end summary, so the cashier is told.
  bool _dayClosed = false;
  Timer? _closedTimer;

  @override
  void initState() {
    super.initState();
    _checkDayClosed();
    _closedTimer = Timer.periodic(const Duration(minutes: 1), (_) => _checkDayClosed());
    // The till always opens on the menu. Only a phone set up as a Waiter device opens on the tables.
    if (FloorPlan.enabled && waiterPhone && _phoneSized) _view = 'tables';
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  Future<void> _checkDayClosed() async {
    try {
      final t = DateTime.now();
      final d = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
      final rows = (await AppDb.from('day_closes').select('business_date').eq('business_date', d)) as List;
      if (mounted && rows.isNotEmpty != _dayClosed) setState(() => _dayClosed = rows.isNotEmpty);
    } catch (_) {
      // offline or not allowed to read it: no banner
    }
  }

  Widget _closedBanner() => Material(
        color: Brand.amber,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(children: [
            Icon(Icons.lock_clock, size: 20, color: Brand.navy),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                  'Today has been closed at the cash-up. New sales will not be in today\'s day-end summary. Ask an admin to reopen the day.',
                  style: TextStyle(color: Brand.navy, fontWeight: FontWeight.w600)),
            ),
          ]),
        ),
      );

  @override
  void dispose() {
    _closedTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    _search.dispose();
    _searchFocus.dispose();
    _cartScroll.dispose();
    CustomerDisplay.instance.showIdle();
    _table.dispose();
    _custName.dispose();
    _custPhone.dispose();
    _custAddress.dispose();
    super.dispose();
  }

  Future<void> _add(Map<String, dynamic> p, int left, {int qty = 1}) async {
    // Menu extras: a combo asks for its choices. Barcodes: an item sold by weight asks the weight.
    if (MenuExtras.isCombo(p['id'] as String)) {
      for (var i = 0; i < qty; i++) {
        if (!await _addCombo(p)) break;
      }
      return;
    }
    if (MenuExtras.barcodes && p['sold_by_weight'] == true) {
      final kg = await MenuExtras.askWeight(context, p);
      if (kg == null || !mounted) return;
      setState(() {
        _cart.add(CartLine(
            productId: p['id'] as String,
            name: '${p['name']} ${kg.toStringAsFixed(3)} kg',
            price: round2(n(p['price']) * kg),
            vatType: '${p['vat_type'] ?? 'standard'}',
            weight: kg));
        _lastProductId = p['id'] as String;
      });
      _scrollCartTo(p['id'] as String);
      return;
    }
    final (price, rule) = MenuExtras.priceFor(p, channel: _channel);
    if (left < qty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(left <= 0 ? '${p['name']} shows as out of stock' : 'Only $left ${p['name']} left in stock'),
          content: const Text(
              'The stock count says there is not enough to make this. If you can still make it, sell it anyway and ask the stock person to do a stock count.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Don\'t sell')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sell anyway')),
          ],
        ),
      );
      if (go != true) return;
    }
    setState(() {
      final i = _cart.indexWhere((l) =>
          l.productId == p['id'] && l.notes.isEmpty && l.modifierIds.isEmpty && l.priceRule == rule &&
          l.weight == null && l.parentKey == null && l.kind == null);
      if (i >= 0) {
        _cart[i].qty += qty;
      } else {
        _cart.add(CartLine(
            productId: p['id'] as String,
            name: p['name'] as String,
            qty: qty,
            price: price,
            vatType: '${p['vat_type'] ?? 'standard'}',
            priceRule: rule));
      }
      _lastProductId = p['id'] as String;
    });
    _scrollCartTo(p['id'] as String);
  }

  /// Menu extras: a combo line and its choices (the choices follow the combo's quantity).
  Future<bool> _addCombo(Map<String, dynamic> p) async {
    final picks = await MenuExtras.pickCombo(context, p);
    if (picks == null || !mounted) return false;
    final (price, rule) = MenuExtras.priceFor(p, channel: _channel);
    final main = CartLine(
        productId: p['id'] as String,
        name: p['name'] as String,
        price: price,
        vatType: '${p['vat_type'] ?? 'standard'}',
        priceRule: rule ?? 'combo');
    setState(() {
      _cart.add(main);
      for (final o in picks) {
        final c = o['product'] as Map<String, dynamic>;
        _cart.add(CartLine(
            productId: c['id'] as String,
            name: '  + ${c['name']}',
            price: n(o['extra_price']).toDouble(),
            vatType: '${c['vat_type'] ?? 'standard'}',
            priceRule: 'combo',
            parentKey: main.lineId));
      }
      _lastProductId = p['id'] as String;
    });
    _scrollCartTo(p['id'] as String);
    return true;
  }

  /// After a cart line's quantity changed (or it was removed): its combo choices follow.
  void _syncChildren(CartLine l) {
    final kids = _cart.where((c) => c.parentKey == l.lineId).toList();
    if (kids.isEmpty) return;
    if (!_cart.contains(l)) {
      _cart.removeWhere((c) => c.parentKey == l.lineId);
      return;
    }
    for (final c in kids) {
      c.qty = l.qty;
    }
  }

  /// Delivery apps module: the cart's prices follow the app chosen.
  void _setChannel(String? c) {
    _channel = c;
    if (c != null && c != 'own') _type = 'take_away';
    if (c == 'own') _type = 'delivery';
    final products = {for (final p in LocalStore.rows('products')) p['id']: p};
    for (var i = 0; i < _cart.length; i++) {
      final l = _cart[i];
      final p = products[l.productId];
      if (p == null || l.parentKey != null || l.weight != null || l.kind != null) continue;
      if (MenuExtras.isCombo(l.productId)) continue;
      final (price, rule) = MenuExtras.priceFor(p, channel: c);
      _cart[i] = CartLine(
          productId: l.productId,
          name: l.name,
          price: price,
          qty: l.qty,
          notes: l.notes,
          extra: l.extra,
          vatType: l.vatType,
          modifierIds: l.modifierIds,
          priceRule: rule);
    }
  }

  /// Barcodes module: a scanned code adds its item.
  void _scanned(String code) {
    final p = MenuExtras.productByBarcode(code);
    if (p == null) {
      _toast('No menu item has the barcode $code. Add it under Menu > the item > Barcode.');
      return;
    }
    if (_search.text.trim() == code) setState(() => _search.clear());
    final inCart = _cart.where((l) => l.productId == p['id']).fold<int>(0, (s, l) => s + l.qty);
    _add(p, (Catalog.canMakeAll()[p['id']] ?? 9999) - inCart);
  }

  Future<void> _sellVoucher() async {
    final line = await MenuExtras.sellVoucher(context);
    if (line == null || !mounted) return;
    setState(() => _cart.add(line));
  }

  /// Keeps the line just added in view in a long order.
  void _scrollCartTo(String productId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_cartScroll.hasClients) return;
      final i = _cart.indexWhere((l) => l.productId == productId);
      if (i < 0) return;
      final target = i >= _cart.length - 1 ? _cartScroll.position.maxScrollExtent : (i * 72.0);
      _cartScroll.animateTo(target.clamp(0, _cartScroll.position.maxScrollExtent),
          duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  /// Long-press on a menu item: add several at once, or one with a special request.
  Future<void> _itemOptions(Map<String, dynamic> p, int left) async {
    final pick = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${p['name']}'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (MenuExtras.allergensOf(p).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text('Contains: ${MenuExtras.allergensOf(p).join(', ')}',
                    style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w800)),
              ),
            if ('${p['description'] ?? ''}'.trim().isNotEmpty)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('${p['description']}')),
            Text('How many?', style: TextStyle(color: Brand.muted)),
            const SizedBox(height: 10),
            GridView.count(
              shrinkWrap: true,
              crossAxisCount: 4,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.5,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (final q in const [1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 24])
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(padding: EdgeInsets.zero, textStyle: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                    onPressed: () => Navigator.pop(ctx, q),
                    child: Text('$q'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              onPressed: () => Navigator.pop(ctx, -1),
              icon: const Icon(Icons.edit_note),
              label: const Text('Add one with a special request'),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
    if (pick == null || !mounted) return;
    if (pick > 0) {
      await _add(p, left, qty: pick);
      return;
    }
    if (left <= 0) {
      await _add(p, left); // asks "sell anyway?" first
      if (!_cart.any((l) => l.productId == p['id'])) return;
      final added = _cart.lastWhere((l) => l.productId == p['id']);
      if (added.qty > 1) {
        added.qty--;
      } else {
        _cart.remove(added);
      }
    }
    final line = CartLine(
        productId: p['id'] as String,
        name: p['name'] as String,
        price: n(p['price']).toDouble(),
        vatType: '${p['vat_type'] ?? 'standard'}');
    setState(() {
      _cart.add(line);
      _lastProductId = line.productId;
    });
    _scrollCartTo(line.productId);
    await _editNotes(line, () => setState(() {}));
  }

  /// Big table buttons instead of typing a number; busy tables are marked.
  Future<void> _pickTable(VoidCallback refresh) async {
    final count = n(companyRow()?['table_count'] ?? 12).toInt();
    final busy = {
      for (final o in _openOrders())
        if (o['order_type'] == 'eat_in' && o['table_no'] != null) '${o['table_no']}'.trim()
    };
    // Busy tables module: how long each table has been open and what it owes.
    final more = Modules.on(Modules.busyTables);
    final byTable = <String, Map<String, dynamic>>{
      for (final o in _openOrders().reversed)
        if (o['order_type'] == 'eat_in' && o['table_no'] != null) '${o['table_no']}'.trim(): o
    };
    String since(Map<String, dynamic> o) {
      final t = parseTime(o['created_at']);
      if (t == null) return '';
      final m = DateTime.now().difference(t).inMinutes;
      return m < 60 ? '$m min' : '${m ~/ 60}h ${m % 60}m';
    }
    final other = TextEditingController(text: _table.text);
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Which table?'),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (count > 0)
              Flexible(
                child: GridView.count(
                  shrinkWrap: true,
                  crossAxisCount: 5,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 1.2,
                  children: [
                    for (var i = 1; i <= count; i++)
                      Material(
                        color: busy.contains('$i') ? const Color(0xFFFFF4D6) : (_table.text.trim() == '$i' ? Brand.navy : Colors.white),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: busy.contains('$i') ? Brand.gold : Brand.border, width: busy.contains('$i') ? 2 : 1)),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => Navigator.pop(ctx, '$i'),
                          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Text('$i',
                                style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    color: _table.text.trim() == '$i' && !busy.contains('$i') ? Colors.white : Brand.navy)),
                            if (busy.contains('$i') && !more)
                              const Text('open order', style: TextStyle(fontSize: 10, color: Color(0xFF7A4B00))),
                            if (busy.contains('$i') && more && byTable['$i'] != null)
                              Text('${since(byTable['$i']!)} · ${money(OrderRepo.balance(byTable['$i']!['id'] as String))}',
                                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Color(0xFF7A4B00))),
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: other,
                  autofocus: count == 0,
                  decoration: const InputDecoration(labelText: 'Other table / name (e.g. Patio 2)', isDense: true),
                  onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => Navigator.pop(ctx, other.text.trim()), child: const Text('Use')),
            ]),
          ]),
        ),
        actions: [
          if (_table.text.trim().isNotEmpty) TextButton(onPressed: () => Navigator.pop(ctx, ''), child: const Text('No table')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
    if (picked == null) return;
    // Busy tables module: a table that already has an open order can be added to instead.
    final open = more && _editingOrderId == null ? byTable[picked.trim()] : null;
    if (open != null && mounted) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Table ${picked.trim()} already has an order'),
          content: Text('#${open['order_ref']} · open ${since(open)} · ${money(OrderRepo.balance(open['id'] as String))} to pay.\n\n'
              'Add these items to that order, or start a separate order for the table?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            OutlinedButton(onPressed: () => Navigator.pop(ctx, 'new'), child: const Text('Separate order')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'add'), child: const Text('Add to that order')),
          ],
        ),
      );
      if (choice == null) return;
      if (choice == 'add') {
        final keep = List<CartLine>.from(_cart);
        final hadDiscount = _discount > 0;
        _startAdding(open['id'] as String);
        setState(() => _cart.addAll(keep));
        refresh();
        if (hadDiscount) {
          _toast('The discount on these items was not carried over. Add it to the bill when paying, if it still applies.');
        }
        return;
      }
    }
    _table.text = picked;
    refresh();
  }

  /// Clears the order but offers Undo for a few seconds (a mis-tap must not lose a big order).
  void _clearWithUndo(VoidCallback refresh) {
    final lines = _cart
        .map((l) => CartLine(
            productId: l.productId,
            name: l.name,
            price: l.price,
            qty: l.qty,
            notes: l.notes,
            extra: l.extra,
            vatType: l.vatType,
            modifierIds: List<String>.from(l.modifierIds)))
        .toList();
    final saved = (
      type: _type,
      table: _table.text,
      name: _custName.text,
      phone: _custPhone.text,
      address: _custAddress.text,
      discount: _discount,
      reason: _discountReason,
      approval: _discountApproval,
    );
    _clear();
    refresh();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(_bar(
        'Order cleared (${lines.fold<int>(0, (s, l) => s + l.qty)} items)',
        duration: const Duration(seconds: 10),
        action: SnackBarAction(
          label: 'UNDO',
          onPressed: () {
            if (!mounted) return;
            setState(() {
              _cart
                ..clear()
                ..addAll(lines);
              _type = saved.type;
              _table.text = saved.table;
              _custName.text = saved.name;
              _custPhone.text = saved.phone;
              _custAddress.text = saved.address;
              _discount = saved.discount;
              _discountReason = saved.reason;
              _discountApproval = saved.approval;
            });
          },
        ),
      ));
  }

  void _clear() => setState(() {
        // Floor plan module: after a table's order, back to the floor plan for the next table.
        if (FloorPlan.enabled && (_type == 'eat_in' || (waiterPhone && _phoneSized))) _view = 'tables';
        _guests = null;
        _channel = null;
        _cart.clear();
        _type = 'take_away'; // back to the usual order type for the next customer
        _table.clear();
        _custName.clear();
        _custPhone.clear();
        _custAddress.clear();
        _discount = 0;
        _discountReason = '';
        _discountApproval = null;
        _rewardUsed = false;
        _editingOrderId = null;
      });

  Future<void> _editNotes(CartLine line, VoidCallback refresh) async {
    // Two of the same burger, only one "no onion": ask first, then split the line.
    var target = line;
    if (line.qty > 1) {
      final which = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${line.qty} × ${line.name}'),
          content: const Text('Is the special request for one of them, or for all of them?'),
          actionsAlignment: MainAxisAlignment.spaceBetween,
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(130, 52)),
                onPressed: () => Navigator.pop(ctx, 'one'),
                child: const Text('Just one')),
            FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(130, 52)),
                onPressed: () => Navigator.pop(ctx, 'all'),
                child: Text('All ${line.qty}')),
          ],
        ),
      );
      if (which == null) return;
      if (which == 'one') {
        target = CartLine(
            productId: line.productId,
            name: line.name,
            price: line.price,
            notes: line.notes,
            extra: line.extra,
            vatType: line.vatType,
            modifierIds: List<String>.from(line.modifierIds));
      }
    }
    if (!mounted) return;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _NotesDialog(
          initial: line.notes,
          pickedIds: line.modifierIds,
          item: line.name,
          categoryId: LocalStore.row('products', line.productId)?['category_id'] as String?),
    );
    if (result == null) return;
    target.notes = result['notes'] as String;
    target.extra = (result['extra'] as num).toDouble();
    target.modifierIds = (result['modifier_ids'] as List).cast<String>();
    if (!identical(target, line)) {
      // Take one off the original line and put the changed one right under it.
      line.qty--;
      _cart.insert(_cart.indexOf(line) + 1, target);
    }
    refresh();
  }

  Future<void> _editDiscount(VoidCallback refresh) async {
    final res = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _DiscountDialog(itemsTotal: _itemsTotal, current: _discount, reason: _discountReason),
    );
    if (res != null) {
      _discount = (res['amount'] as num).toDouble();
      _discountReason = res['reason'] as String;
      _discountApproval = res['approval'] as String?;
      _rewardUsed = _rewardUsed && _discountReason == Loyalty.reason;
      refresh();
    }
  }

  void _toast(String msg, {String? orderId}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(_bar(msg,
          action: orderId == null
              ? null
              : SnackBarAction(label: 'Receipt', onPressed: () => showReceiptDialog(context, orderId))));
  }

  Future<void> _submit({required bool payNow}) async {
    if (_cart.isEmpty) return;
    if (_type == 'delivery' && (_custAddress.text.trim().isEmpty || _custPhone.text.trim().isEmpty)) {
      _toast('A delivery needs the customer\'s phone number and address.');
      return;
    }
    final t = _totals;
    var payments = <Map<String, dynamic>>[];
    if (payNow && t.total > 0) {
      final taken = await collectPayments(context, t.total);
      if (taken == null) return;
      payments = taken;
    }
    final lines = List<CartLine>.from(_cart);
    // Loyalty module: the phone number is kept for eat-in orders too, for the stamp card.
    final keepPhone = _type != 'eat_in' || Loyalty.enabled;
    final phone = _custPhone.text, name = _custName.text;
    final redeem = Loyalty.enabled && _rewardUsed && _discountReason == Loyalty.reason && _discount > 0 && Loyalty.valid(phone);
    final id = await OrderRepo.create(
      lines: lines,
      type: _type,
      table: _type == 'eat_in' ? _table.text : null,
      customerName: _custName.text,
      customerPhone: keepPhone ? _custPhone.text : null,
      deliveryAddress: _type == 'delivery' ? _custAddress.text : null,
      discount: _discount,
      discountReason: _discountReason,
      discountApproval: _discountApproval,
      payments: payments,
      guests: _type == 'eat_in' ? _guests : null,
      channel: Delivery.enabled ? _channel : null,
    );
    // Kitchen module: nothing for the kitchen (e.g. only drinks), so the order is handed over now.
    final skipsKitchen = Modules.on(Modules.kitchenItems) && !OrderRepo.itemsFor(id).any(Modules.forKitchen);
    if (skipsKitchen) await OrderRepo.setStatus(id, 'collected');
    if (redeem) await Loyalty.redeemFor(id, phone, name);
    final stamps = await Loyalty.earnFor(id);
    SyncService.instance.syncNow();
    if (!mounted) return;
    _clear();
    final o = LocalStore.row('orders', id);
    final change = payments.fold<double>(0.0, (s, p) => s + n(p['change_given']).toDouble());
    final balance = OrderRepo.balance(id);
    if (payments.isNotEmpty && balance <= 0.005) CustomerDisplay.instance.showThanks(total: t.total, change: change);
    final msg = StringBuffer(skipsKitchen ? 'Order #${o?['order_ref']} done (nothing for the kitchen)' : 'Order #${o?['order_ref']} sent to the kitchen');
    if (payments.isEmpty) {
      msg.write(' · not paid yet');
    } else if (balance > 0.005) {
      msg.write(' · ${money(balance)} still to pay');
    }
    if (change > 0) msg.write(' · change ${money(change)}');
    if (stamps != null) msg.write(' · loyalty stamp ${stamps.clamp(0, 9999)} of ${Loyalty.needed}');
    _toast(msg.toString(), orderId: id);
    if (balance <= 0.005 && payments.isNotEmpty) await maybeAutoPrint(id);
    maybePrintKitchenTicket(id);
  }

  Future<void> _submitAdded() async {
    final id = _editingOrderId;
    if (id == null || _cart.isEmpty) return;
    final ref = _editingOrder?['order_ref'];
    final before = OrderRepo.itemsFor(id).map((i) => i['id']).toSet();
    await OrderRepo.addItems(id, List<CartLine>.from(_cart));
    final added = OrderRepo.itemsFor(id).where((i) => !before.contains(i['id'])).toList();
    maybePrintKitchenTicket(id, onlyItemIds: added.map((i) => i['id']).toSet());
    SyncService.instance.syncNow();
    if (!mounted) return;
    _clear();
    _toast(added.any(Modules.forKitchen)
        ? 'Items added to order #$ref and sent to the kitchen'
        : 'Items added to order #$ref (nothing for the kitchen)', orderId: id);
  }

  void _startAdding(String orderId) {
    final o = LocalStore.row('orders', orderId);
    setState(() {
      _cart.clear();
      _discount = 0;
      _discountReason = '';
      _discountApproval = null;
      _rewardUsed = false;
      _editingOrderId = orderId;
      _view = 'menu';
      if (o != null) {
        _type = '${o['order_type']}';
        _table.text = '${o['table_no'] ?? ''}';
      }
    });
  }

  Future<void> _showOpenOrders({String? table}) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _OpenOrdersDialog(table: table, onAddItems: _startAdding),
    );
    if (mounted) setState(() {});
  }

  Future<void> _showCancel() async {
    await showDialog<void>(context: context, builder: (_) => const _CancelDialog());
    if (mounted) setState(() {});
  }

  /// Keyboard shortcuts for tills with a keyboard: F2 find an item, F9 send and pay
  /// later, F12 (or Ctrl+Enter) pay, Esc clears the search. Listened for on the
  /// whole window (not only when something on this screen has focus), and ignored
  /// while a dialog is open.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final k = e.logicalKey;
    // Barcodes module: a scanner types the code very fast and ends with Enter.
    if (MenuExtras.barcodes && !_searchFocus.hasFocus) {
      final now = DateTime.now();
      final ch = e.character;
      if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
        final code = _scan.toString();
        _scan.clear();
        if (code.length >= 4 && now.difference(_scanAt).inMilliseconds < 150) {
          _scanned(code);
          return true;
        }
      } else if (ch != null && ch.length == 1 && RegExp(r'[0-9A-Za-z-]').hasMatch(ch)) {
        if (now.difference(_scanAt).inMilliseconds > 150) _scan.clear();
        _scan.write(ch);
        _scanAt = now;
      }
    }
    if (k == LogicalKeyboardKey.f2) {
      setState(() => _view = 'menu');
      _searchFocus.requestFocus();
      return true;
    }
    if (k == LogicalKeyboardKey.f9) {
      if (_cart.isNotEmpty && _editingOrderId == null) _submit(payNow: false);
      return true;
    }
    if (k == LogicalKeyboardKey.f12 ||
        (k == LogicalKeyboardKey.enter && HardwareKeyboard.instance.isControlPressed)) {
      _payShortcut();
      return true;
    }
    if (k == LogicalKeyboardKey.escape && _searchFocus.hasFocus) {
      if (_search.text.isNotEmpty) {
        setState(() => _search.clear());
      } else {
        _searchFocus.unfocus();
      }
      return true;
    }
    return false;
  }

  void _payShortcut() {
    if (_cart.isEmpty) return;
    if (_editingOrderId != null) {
      _submitAdded();
    } else {
      _submit(payNow: true);
    }
  }

  /// Messages float over the menu side, so they never cover the Pay button.
  SnackBar _bar(String text, {SnackBarAction? action, Duration duration = const Duration(seconds: 8)}) {
    final body = MediaQuery.sizeOf(context).width - 90; // minus the side menu
    final wide = body >= 900;
    final cart = body >= 1200 ? 420.0 : 380.0;
    return SnackBar(
      content: Text(text, style: const TextStyle(fontSize: 15)),
      duration: duration,
      action: action,
      behavior: SnackBarBehavior.floating,
      margin: wide ? EdgeInsets.only(left: 16, right: cart + 16, bottom: 16) : const EdgeInsets.fromLTRB(12, 0, 12, 84),
    );
  }

  @override
  Widget build(BuildContext context) {
    _pushDisplay();
    return _body(context);
  }

  Widget _body(BuildContext context) {
    return ListenableBuilder(
      listenable: SyncService.instance,
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 900;
          final left = _view == 'tables' ? _tables() : _products();
          if (wide) {
            return Row(
              children: [
                Expanded(child: Column(children: [if (_dayClosed) _closedBanner(), _viewSwitch(), Expanded(child: left)])),
                SizedBox(
                  width: box.maxWidth >= 1200 ? 420 : 380,
                  child: Material(
                      color: Colors.white,
                      elevation: 4,
                      child: _cartPanel(() => setState(() {}))),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_dayClosed) _closedBanner(),
              _viewSwitch(),
              Expanded(child: left),
              Material(
                color: Colors.white,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(60),
                          textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      onPressed: _cart.isEmpty && _editingOrderId == null ? null : _openCartSheet,
                      icon: const Icon(Icons.receipt_long),
                      label: Text(_cart.isEmpty
                          ? (_editingOrderId != null ? 'Adding to an order · no items yet' : 'No items yet')
                          : 'View order · $_count item${_count == 1 ? '' : 's'} · ${money(_totals.total)}'),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _viewSwitch() {
    final tables = FloorPlan.enabled ? FloorPlan.tables().length : n(companyRow()?['table_count'] ?? 12).toInt();
    final open = _openOrders().length;
    final compact = MediaQuery.sizeOf(context).width < 700;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Row(children: [
        SegmentedButton<String>(
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(minimumSize: const Size(0, 48), textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          segments: [
            ButtonSegment(
                value: 'menu', icon: const Icon(Icons.restaurant_menu, size: 20), label: compact ? null : const Text('Menu'), tooltip: 'Menu'),
            if (tables > 0)
              ButtonSegment(
                  value: 'tables',
                  icon: const Icon(Icons.table_restaurant, size: 20),
                  label: compact ? null : const Text('Tables'),
                  tooltip: 'Tables'),
          ],
          selected: {tables > 0 ? _view : 'menu'},
          onSelectionChanged: (s) => setState(() => _view = s.first),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: _view == 'menu'
              ? SizedBox(
                  height: 48,
                  child: TextField(
                    controller: _search,
                    focusNode: _searchFocus,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) {
                      // Enter adds the item when the search leaves exactly one.
                      final hits = _searchHits();
                      if (hits.length == 1) {
                        final p = hits.first;
                        final inCart = _cart.where((l) => l.productId == p['id']).fold<int>(0, (s, l) => s + l.qty);
                        _add(p, (Catalog.canMakeAll()[p['id']] ?? 9999) - inCart);
                        setState(() => _search.clear());
                      }
                      _searchFocus.requestFocus();
                    },
                    decoration: InputDecoration(
                      hintText: 'Find an item (F2)',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close),
                              onPressed: () => setState(() => _search.clear())),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    ),
                  ),
                )
              : const SizedBox(),
        ),
        const SizedBox(width: 12),
        if (compact)
          IconButton.filledTonal(
            tooltip: 'Open orders',
            onPressed: () => _showOpenOrders(),
            icon: Badge(
              isLabelVisible: open > 0,
              label: Text('$open'),
              child: const Icon(Icons.receipt_long),
            ),
          )
        else
        SizedBox(
          height: 48,
          child: open > 0
              ? FilledButton.tonalIcon(
                  onPressed: () => _showOpenOrders(),
                  icon: const Icon(Icons.receipt_long, size: 20),
                  label: Text('Open orders · $open'))
              : OutlinedButton.icon(
                  onPressed: () => _showOpenOrders(),
                  icon: const Icon(Icons.receipt_long, size: 20),
                  label: const Text('Open orders')),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: 'Cancel an order',
          onPressed: _showCancel,
          icon: const Icon(Icons.cancel_outlined, color: Brand.red),
        ),
        if (MenuExtras.enabled)
          IconButton(
            tooltip: 'Sell a gift voucher',
            onPressed: _sellVoucher,
            icon: Icon(Icons.card_giftcard, color: Brand.navy),
          ),
      ]),
    );
  }

  /// Menu items matching the search box (every category), or null when not searching.
  List<Map<String, dynamic>> _searchHits() {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return const [];
    if (MenuExtras.barcodes) {
      final byCode = MenuExtras.productByBarcode(q);
      if (byCode != null) return [byCode];
    }
    final words = q.split(RegExp(r'\s+'));
    return Catalog.products(null).where((p) {
      final name = '${p['name']} ${p['description'] ?? ''}'.toLowerCase();
      return words.every(name.contains);
    }).toList();
  }

  static List<Map<String, dynamic>> _openOrders() => LocalStore.rows('orders')
      .where((o) => o['paid'] != true && o['status'] != 'void')
      .toList()
    ..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));

  Widget _tables() {
    if (FloorPlan.enabled) {
      return FloorPlanView(
        onOpenTable: (t, g) => setState(() {
          _editingOrderId = null;
          _type = 'eat_in';
          _table.text = t;
          _guests = g;
          _view = 'menu';
        }),
        onAddItems: _startAdding,
        onShowOrders: (t) => _showOpenOrders(table: t),
      );
    }
    final count = n(companyRow()?['table_count'] ?? 12).toInt();
    final open = _openOrders().where((o) => o['order_type'] == 'eat_in' && o['table_no'] != null).toList();
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 170, mainAxisExtent: 110, crossAxisSpacing: 12, mainAxisSpacing: 12),
      itemCount: count,
      itemBuilder: (context, i) {
        final t = '${i + 1}';
        final orders = open.where((o) => '${o['table_no']}'.trim() == t).toList();
        final busy = orders.isNotEmpty;
        final due = orders.fold<double>(0.0, (s, o) => s + OrderRepo.balance(o['id'] as String));
        final since = orders
            .map((o) => parseTime(o['created_at']))
            .whereType<DateTime>()
            .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
        return Material(
          color: busy ? const Color(0xFFFFF4D6) : Colors.white,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: busy ? Brand.gold : Brand.border, width: busy ? 2 : 1)),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () {
              if (busy) {
                _showOpenOrders(table: t);
              } else {
                setState(() {
                  _editingOrderId = null;
                  _type = 'eat_in';
                  _table.text = t;
                  _view = 'menu';
                });
              }
            },
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Table $t', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: Brand.navy)),
                const Spacer(),
                if (busy) ...[
                  Text(money(due), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                  Text(
                      '${orders.length} order${orders.length == 1 ? '' : 's'}'
                      '${since == null ? '' : ' · ${DateTime.now().difference(since).inMinutes} min'}',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                ] else
                  const Text('Free', style: TextStyle(color: Brand.green, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        );
      },
    );
  }

  void _openCartSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheet) => SizedBox(
          height: MediaQuery.of(context).size.height * 0.88,
          child: _cartPanel(() {
            setState(() {});
            setSheet(() {});
          }, onDone: () => Navigator.of(sheetContext).pop()),
        ),
      ),
    );
  }

  Widget _products() {
    final cats = Catalog.categories();
    final searching = _search.text.trim().isNotEmpty;
    final products = searching ? _searchHits() : Catalog.products(_catId);
    final canMake = Catalog.canMakeAll();
    final grid = products.isEmpty
        ? Center(
            child: Text(searching ? 'No menu item matches "${_search.text.trim()}"' : 'No menu items yet',
                style: TextStyle(color: Brand.muted, fontSize: 16)))
        : ListenableBuilder(
            listenable: MediaStore.instance,
            builder: (context, _) {
              // Pictures on the buttons only when switched on in Settings and at least one item has one.
              final pics = companyRow()?['show_item_images'] == true &&
                  products.any((p) => MediaStore.instance.imageMeta('products', p['id']) != null);
              return GridView.builder(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210,
                    mainAxisExtent: pics ? 206 : 112,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10),
                itemCount: products.length,
                itemBuilder: (context, i) {
                  final p = products[i];
                  final inCart = _cart.where((l) => l.productId == p['id']).fold<int>(0, (s, l) => s + l.qty);
                  final left = (canMake[p['id']] ?? 9999) - inCart;
                  return _ProductTile(
                    name: p['name'] as String,
                    description: (p['description'] ?? '') as String,
                    price: n(p['price']),
                    left: left,
                    inCart: inCart,
                    showPicture: pics,
                    picture: pics ? MediaStore.instance.imageFor('products', p['id']) : null,
                    onTap: () => _add(p, left),
                    onLongPress: () => _itemOptions(p, left),
                  );
                },
              );
            },
          );

    void pickCat(String? id) => setState(() {
          _catId = id;
          _search.clear();
        });

    return LayoutBuilder(builder: (context, box) {
      // Wide screens: categories as a tall column of big buttons, all visible at once
      // (a sideways strip hides the ones that do not fit).
      if (box.maxWidth >= 640) {
        return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            width: 150,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
              children: [
                _CategoryButton(label: 'All', selected: _catId == null && !searching, onTap: () => pickCat(null)),
                for (final c in cats)
                  _CategoryButton(
                    label: c['name'] as String,
                    selected: _catId == c['id'] && !searching,
                    onTap: () => pickCat(c['id'] as String),
                  ),
              ],
            ),
          ),
          Expanded(child: grid),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: 64,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                    label: const Text('All'),
                    labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    selected: _catId == null && !searching,
                    onSelected: (_) => pickCat(null)),
              ),
              for (final c in cats)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(c['name'] as String),
                    labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                    selected: _catId == c['id'] && !searching,
                    onSelected: (_) => pickCat(c['id'] as String),
                  ),
                ),
            ],
          ),
        ),
        Expanded(child: grid),
      ]);
    });
  }

  Widget _cartPanel(VoidCallback refresh, {VoidCallback? onDone}) {
    final editing = _editingOrder;
    final t = _totals;
    final count = _count;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (editing != null)
          Container(
            color: const Color(0xFFFFF4D6),
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(children: [
              const Icon(Icons.playlist_add, color: Color(0xFF7A4B00)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                    'Adding items to order #${editing['order_ref']}'
                    '${editing['table_no'] != null ? ' · Table ${editing['table_no']}' : ''}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
              TextButton(
                  onPressed: () {
                    _clear();
                    refresh();
                  },
                  child: const Text('Stop')),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(editing != null ? 'Items to add' : 'Current order',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  const SizedBox(width: 8),
                  if (count > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(10)),
                      child: Text('$count item${count == 1 ? '' : 's'}',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12)),
                    ),
                ],
              ),
              if (editing == null) ...[
                const SizedBox(height: 10),
                Row(children: [
                  for (final e in const [
                    ('take_away', 'Take away', Icons.shopping_bag_outlined),
                    ('eat_in', 'Table', Icons.table_restaurant),
                    ('delivery', 'Delivery', Icons.delivery_dining),
                  ])
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: e.$1 == 'delivery' ? 0 : 6),
                        child: _TypeButton(
                          label: e.$2,
                          icon: e.$3,
                          selected: _type == e.$1,
                          onTap: () {
                            _type = e.$1;
                            refresh();
                            // Table chosen: ask which one straight away.
                            if (e.$1 == 'eat_in' && _table.text.trim().isEmpty) _pickTable(refresh);
                          },
                        ),
                      ),
                    ),
                ]),
                if (Delivery.enabled && Delivery.channels.isNotEmpty && _type != 'eat_in') ...[
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    ChoiceChip(
                      label: const Text('In store'),
                      selected: _channel == null,
                      onSelected: (_) {
                        _setChannel(null);
                        refresh();
                      },
                    ),
                    for (final c in Delivery.channels)
                      ChoiceChip(
                        label: Text(Delivery.names[c]!),
                        selected: _channel == c,
                        onSelected: (_) {
                          _setChannel(c);
                          refresh();
                        },
                      ),
                  ]),
                ],
                if (MenuExtras.rulesOnNow().isNotEmpty && _channel == null) ...[
                  const SizedBox(height: 6),
                  Text('Now on: ${MenuExtras.rulesOnNow().join(', ')}',
                      style: const TextStyle(color: Brand.green, fontWeight: FontWeight.w800)),
                ],
                if (_type == 'eat_in') ...[
                  const SizedBox(height: 8),
                  // A gentle reminder, not a block: the order can still be sent without a table.
                  SizedBox(
                    height: 48,
                    child: _table.text.trim().isEmpty
                        ? OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFF7A4B00),
                                backgroundColor: const Color(0xFFFFF4D6),
                                side: BorderSide(color: Brand.gold, width: 1.5)),
                            onPressed: () => _pickTable(refresh),
                            icon: const Icon(Icons.table_restaurant),
                            label: const Text('Choose a table', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                          )
                        : OutlinedButton.icon(
                            onPressed: () => _pickTable(refresh),
                            icon: const Icon(Icons.table_restaurant),
                            label: Text(
                                int.tryParse(_table.text.trim()) != null ? 'Table ${_table.text.trim()}' : _table.text.trim(),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                          ),
                  ),
                ],
                if (_type != 'eat_in' || (Loyalty.enabled && _editingOrderId == null)) ...[
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(
                        child: TextField(
                            controller: _custName,
                            textCapitalization: TextCapitalization.words,
                            decoration: const InputDecoration(labelText: 'Customer name', isDense: true))),
                    const SizedBox(width: 8),
                    Expanded(
                        child: TextField(
                            controller: _custPhone,
                            keyboardType: TextInputType.phone,
                            onChanged: (_) {
                              // A reward belongs to one phone number: changing the number takes it off.
                              if (_rewardUsed) {
                                _rewardUsed = false;
                                if (_discountReason == Loyalty.reason) {
                                  _discount = 0;
                                  _discountReason = '';
                                }
                              }
                              refresh();
                            },
                            decoration: InputDecoration(
                                labelText: _type == 'delivery' ? 'Phone (required)' : 'Phone', isDense: true))),
                  ]),
                  if (Loyalty.enabled && _editingOrderId == null)
                    LoyaltyLine(
                      phone: _custPhone.text,
                      rewardUsed: _rewardUsed,
                      onUseReward: () {
                        if (_itemsTotal <= 0) {
                          _toast('Add the items first, then use the reward.');
                          return;
                        }
                        _discount = Loyalty.reward > _itemsTotal ? _itemsTotal : Loyalty.reward;
                        _discountReason = Loyalty.reason;
                        _discountApproval = null;
                        _rewardUsed = true;
                        refresh();
                      },
                    ),
                ],
                if (_type == 'delivery') ...[
                  const SizedBox(height: 8),
                  TextField(
                      controller: _custAddress,
                      onChanged: (_) => refresh(),
                      decoration: const InputDecoration(labelText: 'Delivery address (required)', isDense: true)),
                ],
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _cart.isEmpty
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.touch_app_outlined, size: 40, color: Brand.line),
                  SizedBox(height: 8),
                  Text('Tap items to add them', style: TextStyle(color: Brand.muted, fontSize: 15)),
                  SizedBox(height: 4),
                  Text('Hold an item for more than one or a special request',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                ]))
              : ListView.separated(
                  controller: _cartScroll,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: _cart.length,
                  separatorBuilder: (_, __) => const Divider(height: 1, indent: 16, endIndent: 16),
                  itemBuilder: (context, i) {
                    final l = _cart[i];
                    final last = l.productId == _lastProductId;
                    return Dismissible(
                      key: ObjectKey(l),
                      direction: DismissDirection.endToStart,
                      background: Container(
                        color: Brand.red,
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        child: const Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.delete_outline, color: Colors.white),
                          SizedBox(width: 6),
                          Text('Remove', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                        ]),
                      ),
                      onDismissed: (_) {
                        _cart.remove(l);
                        _syncChildren(l);
                        if (_discount > _itemsTotal) _discount = _itemsTotal;
                        refresh();
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        color: last ? Brand.tint : Colors.transparent,
                        padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                _QtyButton(
                                  icon: l.qty <= 1 ? Icons.delete_outline : Icons.remove,
                                  label: l.qty <= 1 ? 'Remove' : 'One less',
                                  danger: l.qty <= 1,
                                  onTap: () {
                                    l.qty--;
                                    if (l.qty <= 0) _cart.remove(l);
                                    _syncChildren(l);
                                    if (_discount > _itemsTotal) _discount = _itemsTotal;
                                    refresh();
                                  },
                                ),
                                SizedBox(
                                  width: 36,
                                  child: Text('${l.qty}',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
                                ),
                                _QtyButton(
                                  icon: Icons.add,
                                  label: 'One more',
                                  onTap: () {
                                    l.qty++;
                                    _syncChildren(l);
                                    _lastProductId = l.productId;
                                    refresh();
                                  },
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: InkWell(
                                    onTap: () => _editNotes(l, refresh),
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Text(l.name,
                                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis),
                                      if (l.qty > 1 || l.extra > 0)
                                        Text('${l.qty} × ${money(l.unitPrice)}',
                                            style: TextStyle(color: Brand.muted, fontSize: 12)),
                                    ]),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(money(l.total), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                              ],
                            ),
                            Padding(
                              padding: const EdgeInsets.only(left: 132, top: 2),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => _editNotes(l, refresh),
                                child: l.notes.isEmpty
                                    ? Padding(
                                        padding: EdgeInsets.symmetric(vertical: 6),
                                        child: Text('+ Special request',
                                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Brand.navyLight)),
                                      )
                                    : Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                        decoration: BoxDecoration(
                                            color: const Color(0xFFFBE3A6), borderRadius: BorderRadius.circular(6)),
                                        child: Text(l.notes.toUpperCase(),
                                            style: const TextStyle(
                                                fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFF4A2F00))),
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          decoration: BoxDecoration(
            color: Brand.tint,
            border: Border(top: BorderSide(color: Brand.border)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (editing == null) ...[
                  Row(children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                          onPressed: _cart.isEmpty ? null : () => _editDiscount(refresh),
                          icon: const Icon(Icons.local_offer_outlined, size: 16),
                          label: Text(_discount > 0 ? 'Discount: $_discountReason' : 'Add discount',
                              overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ),
                    if (_discount > 0) ...[
                      Text('${money(_itemsTotal)}  ', style: TextStyle(color: Brand.muted, decoration: TextDecoration.lineThrough)),
                      Text('-${money(_discount)}', style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
                    ],
                  ]),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(editing != null ? 'Added (incl. VAT)' : 'Total (incl. VAT)',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text(money(editing != null ? _itemsTotal : t.total),
                        style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: Brand.navy)),
                  ],
                ),
                const SizedBox(height: 8),
                if (editing != null)
                  FilledButton(
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(60), textStyle: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                    onPressed: _cart.isEmpty
                        ? null
                        : () async {
                            await _submitAdded();
                            onDone?.call();
                          },
                    child: Text('Add to order #${editing['order_ref']}'),
                  )
                else ...[
                  Row(
                    children: [
                      SizedBox(
                        height: 52,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(foregroundColor: Brand.red),
                          onPressed: _cart.isEmpty ? null : () => _clearWithUndo(refresh),
                          icon: const Icon(Icons.delete_sweep_outlined),
                          label: const Text('Clear'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SizedBox(
                          height: 52,
                          child: Tooltip(
                            message: 'F9',
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                              onPressed: _cart.isNotEmpty
                                  ? () async {
                                      await _submit(payNow: false);
                                      onDone?.call();
                                    }
                                  : null,
                              icon: const Icon(Icons.soup_kitchen_outlined),
                              label: const Text('Send, pay later'),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Tooltip(
                    message: 'F12',
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(64),
                          textStyle: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                      onPressed: _cart.isNotEmpty
                          ? () async {
                              await _submit(payNow: true);
                              onDone?.call();
                            }
                          : null,
                      icon: const Icon(Icons.payments_outlined, size: 26),
                      label: Text(_cart.isEmpty ? 'Pay' : 'Pay ${money(t.total)}'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _TypeButton extends StatelessWidget {
  const _TypeButton({required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: selected ? Brand.navy : Colors.white,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12), side: BorderSide(color: selected ? Brand.navy : Brand.border, width: 1.5)),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          canRequestFocus: false,
          child: SizedBox(
            height: 54,
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(icon, size: 22, color: selected ? Brand.gold : Brand.navy),
              const SizedBox(height: 2),
              Text(label,
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800, color: selected ? Colors.white : Brand.navy)),
            ]),
          ),
        ),
      );
}

class _CategoryButton extends StatelessWidget {
  const _CategoryButton({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: selected ? Brand.navy : Colors.white,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12), side: BorderSide(color: selected ? Brand.navy : Brand.border)),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            canRequestFocus: false,
            child: Container(
              constraints: const BoxConstraints(minHeight: 54),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Text(label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w800, color: selected ? Colors.white : Brand.navy)),
            ),
          ),
        ),
      );
}

class _ProductTile extends StatelessWidget {
  const _ProductTile({
    required this.name,
    required this.description,
    required this.price,
    required this.left,
    required this.inCart,
    required this.onTap,
    this.onLongPress,
    this.showPicture = false,
    this.picture,
  });
  final String name;
  final String description;
  final num price;
  final int left;
  final int inCart;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool showPicture;
  final Uint8List? picture;

  @override
  Widget build(BuildContext context) {
    final out = left <= 0;
    final low = !out && left < 10;
    final selected = inCart > 0;
    return Material(
      color: out ? Brand.border : (selected ? Brand.tint : Colors.white),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: selected ? Brand.navy : Brand.border, width: selected ? 2 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        onLongPress: onLongPress,
        // Tapped, never keyboard-focused: a stray Space/Enter must not add an item.
        canRequestFocus: false,
        onSecondaryTap: onLongPress, // right-click with a mouse does the same as a long press
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (showPicture)
            SizedBox(
              height: 92,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
                child: picture == null
                    ? Container(
                        color: Brand.tint,
                        child: Icon(Icons.restaurant, color: Brand.line, size: 34))
                    : Opacity(
                        opacity: out ? 0.45 : 1,
                        child: Image.memory(picture!, fit: BoxFit.cover, gaplessPlayback: true, cacheWidth: 460)),
              ),
            ),
          Expanded(
            child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, height: 1.15, color: out ? Brand.muted : Brand.navy)),
                  ),
                  if (selected)
                    Container(
                      constraints: const BoxConstraints(minWidth: 30),
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: Brand.gold, borderRadius: BorderRadius.circular(15)),
                      child: Text('$inCart',
                          style: TextStyle(color: Brand.navy, fontWeight: FontWeight.w900, fontSize: 15)),
                    ),
                ],
              ),
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(money(price),
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: out ? Brand.muted : Brand.navy)),
                  // How many can still be made, small so the name and price stay the focus.
                  if (out)
                    _Badge('Out of stock', Brand.muted, Colors.white)
                  else if (low)
                    _Badge('$left left', const Color(0xFFFBE3A6), const Color(0xFF7A4B00))
                  else if (left < 9000)
                    Text('$left left',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: Brand.green)),
                ],
              ),
            ],
          ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text, this.background, this.foreground);
  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(6)),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: foreground)),
      );
}

class _QtyButton extends StatelessWidget {
  const _QtyButton({required this.icon, required this.label, required this.onTap, this.danger = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 44,
        height: 44,
        child: IconButton(
          tooltip: label,
          padding: EdgeInsets.zero,
          style: IconButton.styleFrom(
            foregroundColor: danger ? Brand.red : Brand.navy,
            side: BorderSide(color: danger ? const Color(0xFFF0B4B4) : Brand.line),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          icon: Icon(icon, size: 22),
          onPressed: onTap,
        ),
      );
}

class _DiscountDialog extends StatefulWidget {
  const _DiscountDialog({required this.itemsTotal, required this.current, required this.reason});
  final double itemsTotal;
  final double current;
  final String reason;

  @override
  State<_DiscountDialog> createState() => _DiscountDialogState();
}

class _DiscountDialogState extends State<_DiscountDialog> {
  String _mode = 'pct';
  late final TextEditingController _value;
  late final TextEditingController _reason;
  final _pin = TextEditingController();
  String? _approvedBy;
  String? _approvalId;
  double _approvedUpTo = 0;
  String? _pinError;
  bool _checking = false;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _approve() async {
    setState(() {
      _checking = true;
      _pinError = null;
    });
    try {
      final r = await AppDb.rpc('approve_discount', params: {
        'p_pin': _pin.text.trim(),
        'p_amount': _amount,
        'p_detail': '${_pct.toStringAsFixed(1)}% - ${_reason.text.trim()}',
      });
      if (r == null) {
        _pinError = 'That PIN is not right.';
      } else {
        _approvedBy = '${r['by']}';
        _approvalId = '${r['id']}';
        _approvedUpTo = _amount;
        _pin.clear();
      }
    } on PostgrestException catch (e) {
      _pinError = e.message;
    } catch (e) {
      _pinError = dbErrorText(e, 'Approval needs an internet connection. Ask a supervisor to log in instead.');
    }
    if (mounted) setState(() => _checking = false);
  }

  @override
  void initState() {
    super.initState();
    _mode = widget.current > 0 ? 'amount' : 'pct';
    _value = TextEditingController(text: widget.current > 0 ? widget.current.toStringAsFixed(2) : '');
    _reason = TextEditingController(text: widget.reason);
  }

  double get _amount {
    final v = double.tryParse(_value.text.replaceAll(',', '.')) ?? 0;
    final a = _mode == 'pct' ? widget.itemsTotal * v / 100 : v;
    return round2(a.clamp(0, widget.itemsTotal).toDouble());
  }

  double get _pct => widget.itemsTotal <= 0 ? 0 : _amount / widget.itemsTotal * 100;

  @override
  Widget build(BuildContext context) {
    final needsApproval = !_isManager && _pct > Perms.maxDiscountPct + 0.001;
    final approved = _approvedBy != null && _amount <= _approvedUpTo + 0.005;
    final overLimit = needsApproval && !approved;
    final valid = _amount > 0 && _reason.text.trim().isNotEmpty && !overLimit;
    return AlertDialog(
      title: const Text('Discount'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'pct', label: Text('Percentage')),
              ButtonSegment(value: 'amount', label: Text('Rand amount')),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() {
              _mode = s.first;
              _value.clear();
            }),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, children: [
            if (_mode == 'pct')
              for (final p in [5, 10, 15, 20, 50, 100])
                ActionChip(label: Text('$p%'), onPressed: () => setState(() => _value.text = '$p')),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _value,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
                labelText: _mode == 'pct' ? 'Discount %' : 'Discount amount',
                prefixText: _mode == 'pct' ? null : 'R ',
                suffixText: _mode == 'pct' ? '%' : null),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final r in ['Staff meal', 'Loyal customer', 'Complaint', 'Manager special'])
              ActionChip(label: Text(r), onPressed: () => setState(() => _reason.text = r)),
          ]),
          const SizedBox(height: 8),
          TextField(
            controller: _reason,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Reason (required, shows in reports)'),
          ),
          const SizedBox(height: 10),
          Text('Discount ${money(_amount)} (${_pct.toStringAsFixed(1)}%) · new total ${money(widget.itemsTotal - _amount)}',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          if (overLimit)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('You can give up to ${Perms.maxDiscountPct.toStringAsFixed(Perms.maxDiscountPct % 1 == 0 ? 0 : 1)}%. For more, a supervisor or admin must type their approval PIN.',
                    style: TextStyle(color: Brand.red)),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _pin,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Manager PIN', isDense: true, counterText: ''),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                      onPressed: _checking || _pin.text.trim().length < 4 || _reason.text.trim().isEmpty || _amount <= 0 ? null : _approve,
                      child: Text(_checking ? '...' : 'Approve')),
                ]),
                if (_pinError != null) Text(_pinError!, style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w600)),
              ]),
            ),
          if (needsApproval && approved)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Approved by $_approvedBy', style: const TextStyle(color: Brand.green, fontWeight: FontWeight.w700)),
            ),
        ]),
      ),
      actions: [
        if (widget.current > 0)
          TextButton(
              onPressed: () => Navigator.pop(context, {'amount': 0, 'reason': ''}),
              child: const Text('Remove discount')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: valid ? () => Navigator.pop(context, {'amount': _amount, 'reason': needsApproval ? '${_reason.text.trim()} (approved by $_approvedBy)' : _reason.text.trim(), 'approval': needsApproval ? _approvalId : null}) : null,
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _NotesDialog extends StatefulWidget {
  const _NotesDialog({required this.initial, required this.pickedIds, required this.item, this.categoryId});
  final String? categoryId;
  final String initial;
  final List<String> pickedIds;
  final String item;

  @override
  State<_NotesDialog> createState() => _NotesDialogState();
}

class _NotesDialogState extends State<_NotesDialog> {
  late final Set<String> _picked;
  late final TextEditingController _extra;

  @override
  void initState() {
    super.initState();
    final mods = Catalog.modifiers();
    final names = mods.map((m) => m['name'] as String).toSet();
    final parts = widget.initial.split(' · ').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    _picked = {...widget.pickedIds};
    if (_picked.isEmpty) {
      for (final m in mods) {
        if (parts.contains(m['name'])) _picked.add(m['id'] as String);
      }
    }
    _extra = TextEditingController(text: parts.where((p) => !names.contains(p)).join(' · '));
  }

  @override
  void dispose() {
    _extra.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Requests limited to certain categories only show for items in them.
    final mods = Catalog.modifiers().where((m) {
      final cats = (m['category_ids'] as List?) ?? const [];
      return cats.isEmpty || cats.contains(widget.categoryId) || _picked.contains(m['id']);
    }).toList();
    return AlertDialog(
      title: Text('Special request · ${widget.item}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in mods)
                    FilterChip(
                      label: Text(n(m['price_delta']) > 0
                          ? '${m['name']} (+${money(n(m['price_delta']))})'
                          : m['name'] as String),
                      selected: _picked.contains(m['id']),
                      onSelected: (v) => setState(() {
                        v ? _picked.add(m['id'] as String) : _picked.remove(m['id']);
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _extra,
                decoration: const InputDecoration(labelText: 'Other request (for the kitchen)'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final chosen = Catalog.modifiers().where((m) => _picked.contains(m['id'])).toList();
            final parts = [
              ...chosen.map((m) => m['name'] as String),
              if (_extra.text.trim().isNotEmpty) _extra.text.trim(),
            ];
            final extra = chosen.fold<double>(0.0, (s, m) => s + n(m['price_delta']).toDouble());
            Navigator.pop(context, {
              'notes': parts.join(' · '),
              'extra': round2(extra),
              'modifier_ids': chosen.map((m) => m['id'] as String).toList(),
            });
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Orders that still have to be paid: pay (or split), add items, remove items,
/// receipt, and for supervisors void.
class _OpenOrdersDialog extends StatefulWidget {
  const _OpenOrdersDialog({this.table, required this.onAddItems});
  final String? table;
  final void Function(String orderId) onAddItems;

  @override
  State<_OpenOrdersDialog> createState() => _OpenOrdersDialogState();
}

class _OpenOrdersDialogState extends State<_OpenOrdersDialog> {
  Future<void> _pay(Map<String, dynamic> o) async {
    final id = o['id'] as String;
    await MenuExtras.maybeAddServiceCharge(context, id);
    if (!mounted) return;
    var balance = OrderRepo.balance(id);
    while (balance > 0.005) {
      final got = await showPaymentDialog(context, balance, alreadyPaid: OrderRepo.paidAmount(id));
      if (got == null) break;
      for (final p in got) {
        await OrderRepo.pay(id, p);
      }
      balance = OrderRepo.balance(id);
    }
    SyncService.instance.syncNow();
    if (!mounted) return;
    setState(() {});
    if (OrderRepo.balance(id) <= 0.005) {
      maybeAutoPrint(id);
      final stamps = await Loyalty.earnFor(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Order #${o['order_ref']} paid.${stamps == null ? '' : ' Loyalty stamp $stamps of ${Loyalty.needed}.'}'),
        action: SnackBarAction(label: 'Receipt', onPressed: () => showReceiptDialog(context, id)),
      ));
    }
  }

  /// Move an order to another table. Moving two orders to the same table joins their bills on the Tables view.
  Future<void> _moveTable(Map<String, dynamic> o) async {
    final c = TextEditingController(text: '${o['table_no'] ?? ''}');
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Move order #${o['order_ref']}'),
        content: TextField(
            controller: c,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'New table number')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Move')),
        ],
      ),
    );
    if (t == null || t.isEmpty) return;
    await LocalStore.patch('orders', o['id'], {'table_no': t});
    SyncService.instance.syncNow();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _items(Map<String, dynamic> o) async {
    await showDialog<void>(context: context, builder: (_) => _OrderItemsDialog(orderId: o['id'] as String));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final open = LocalStore.rows('orders')
        .where((o) =>
            o['paid'] != true &&
            o['status'] != 'void' &&
            (widget.table == null ||
                '${o['table_no'] ?? ''}'.trim() == widget.table ||
                FloorPlan.tablesOf(o).contains(widget.table!.trim().toLowerCase())))
        .toList()
      ..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));

    return AlertDialog(
      title: Text(widget.table == null ? 'Open orders (not paid yet)' : 'Table ${widget.table}'),
      content: SizedBox(
        width: 560,
        child: open.isEmpty
            ? const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Text('Nothing waiting to be paid.'))
            : ListView.separated(
                shrinkWrap: true,
                itemCount: open.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final o = open[i];
                  final id = o['id'] as String;
                  final items = OrderRepo.liveItemsFor(id);
                  final summary = items.map((e) => '${e['qty']}× ${e['name']}').join(', ');
                  final paid = OrderRepo.paidAmount(id);
                  final balance = OrderRepo.balance(id);
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                          '#${o['order_ref']} · ${money(n(o['total']))}'
                          '${o['table_no'] != null ? ' · Table ${o['table_no']}' : ''}',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                      if (Modules.on(Modules.busyTables))
                        Builder(builder: (_) {
                          final t = parseTime(o['created_at']);
                          final mins = t == null ? 0 : DateTime.now().difference(t).inMinutes;
                          const types = {'eat_in': 'Table', 'take_away': 'Take away', 'delivery': 'Delivery'};
                          const kitchen = {
                            'new': 'Waiting for the kitchen',
                            'in_progress': 'Being made',
                            'ready': 'Ready',
                            'collected': 'Handed over'
                          };
                          return Text(
                              [
                                types[o['order_type']] ?? '',
                                if ('${o['customer_name'] ?? ''}'.trim().isNotEmpty) '${o['customer_name']}',
                                mins < 60 ? 'waiting $mins min' : 'waiting ${mins ~/ 60}h ${mins % 60}m',
                                kitchen[o['status']] ?? '',
                              ].where((x) => x.isNotEmpty).join(' · '),
                              style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: mins >= 30 ? Brand.red : (mins >= 15 ? Brand.amber : Brand.muted)));
                        }),
                      Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
                      if (paid > 0)
                        Text('Paid ${money(paid)} · still owed ${money(balance)}',
                            style: const TextStyle(color: Brand.amber, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        FilledButton(
                          style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                          onPressed: () => _pay(o),
                          child: Text('Pay ${money(balance)}'),
                        ),
                        OutlinedButton(
                          onPressed: () {
                            Navigator.pop(context);
                            widget.onAddItems(id);
                          },
                          child: const Text('Add items'),
                        ),
                        OutlinedButton(onPressed: () => _items(o), child: const Text('Remove items')),
                        if (o['order_type'] == 'eat_in')
                          OutlinedButton(onPressed: () => _moveTable(o), child: const Text('Move table')),
                        TextButton(onPressed: () => showReceiptDialog(context, id), child: const Text('Bill')),
                        if (Perms.canReprintKitchen)
                          TextButton(
                              onPressed: () async {
                                await reprintKitchenTicket(id);
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Kitchen slip sent to the printer.')));
                                }
                              },
                              child: const Text('Kitchen slip')),
                        if (_isManager && paid <= 0)
                          TextButton(
                            style: TextButton.styleFrom(foregroundColor: Brand.red),
                            onPressed: () async {
                              await OrderRepo.setStatus(id, 'void', voidReason: 'Voided by ${AuthService.instance.fullName}');
                              SyncService.instance.syncNow();
                              setState(() {});
                            },
                            child: const Text('Void'),
                          ),
                      ]),
                    ]),
                  );
                },
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

/// Take items off an unpaid order. Items the kitchen has finished need a supervisor.
class _OrderItemsDialog extends StatefulWidget {
  const _OrderItemsDialog({required this.orderId});
  final String orderId;

  @override
  State<_OrderItemsDialog> createState() => _OrderItemsDialogState();
}

class _OrderItemsDialogState extends State<_OrderItemsDialog> {
  @override
  Widget build(BuildContext context) {
    final items = OrderRepo.liveItemsFor(widget.orderId);
    final paid = OrderRepo.paidAmount(widget.orderId);
    return AlertDialog(
      title: const Text('Remove items'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (paid > 0)
            Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text('Part of this order is already paid. Remove items only if the total stays above what was paid.',
                  style: TextStyle(color: Brand.muted)),
            ),
          for (final it in items)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${it['qty']}× ${it['name']}'),
              subtitle: Text([
                money(n(it['qty']) * n(it['unit_price'])),
                if (it['done'] == true) 'made by the kitchen',
              ].join(' · ')),
              trailing: TextButton(
                style: TextButton.styleFrom(foregroundColor: Brand.red),
                onPressed: (it['done'] == true && !Perms.canRemoveSent)
                    ? null
                    : () async {
                        final o = LocalStore.row('orders', widget.orderId);
                        final newTotal = n(o?['total']) - n(it['qty']) * n(it['unit_price']);
                        if (newTotal + 0.005 < paid) {
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                              content: Text('The total would drop below what was already paid. Refund instead.')));
                          return;
                        }
                        await OrderRepo.removeItem(it['id'] as String);
                        SyncService.instance.syncNow();
                        setState(() {});
                      },
                child: Text(it['done'] == true && !Perms.canRemoveSent ? 'Ask supervisor' : 'Remove'),
              ),
            ),
          if (items.isEmpty) const Text('No items left on this order.'),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}

/// Cancel an order that is still in the kitchen queue. The kitchen is alerted
/// with the reason. A paid order can only be cancelled by a supervisor or admin,
/// online, and its money is refunded in the same step.
class _CancelDialog extends StatefulWidget {
  const _CancelDialog();

  @override
  State<_CancelDialog> createState() => _CancelDialogState();
}

class _CancelDialogState extends State<_CancelDialog> {
  final _refundIds = <String, String>{};
  bool _busy = false;

  Future<String?> _askReason(String ref, {required bool paid}) {
    final c = TextEditingController();
    const quick = ['Customer changed their mind', 'Wrong order captured', 'Waited too long', 'Customer left'];
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text('Cancel order #$ref'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('The kitchen will see: "Cancelled by customer" with your reason.'),
                if (paid)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('This order was paid. The full amount is recorded as a refund to the customer.',
                        style: TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
                  ),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final q in quick) ActionChip(label: Text(q), onPressed: () => set(() => c.text = q)),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: c,
                  autofocus: true,
                  onChanged: (_) => set(() {}),
                  decoration: const InputDecoration(labelText: 'Reason (required)'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Back')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Brand.red, foregroundColor: Colors.white),
              onPressed: c.text.trim().isEmpty ? null : () => Navigator.pop(ctx, c.text.trim()),
              child: Text(paid ? 'Cancel and refund' : 'Cancel order'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _cancel(Map<String, dynamic> o) async {
    final id = o['id'] as String;
    final paidAmount = OrderRepo.paidAmount(id);
    final hasPayment = paidAmount > 0 || o['paid'] == true;
    final reason = await _askReason('${o['order_ref']}', paid: hasPayment);
    if (reason == null || !mounted) return;
    final text = 'Cancelled by customer: $reason (by ${AuthService.instance.fullName})';
    if (!hasPayment) {
      await OrderRepo.setStatus(id, 'void', voidReason: text);
      SyncService.instance.syncNow();
      if (mounted) setState(() {});
      return;
    }
    // Paid: done on the server so the cancel and the refund happen together.
    setState(() => _busy = true);
    try {
      await SyncService.instance.syncNow(); // make sure the order and payments are on the server
      final pays = OrderRepo.paymentsFor(id);
      final acctPaid = round2(pays.where((p) => p['method'] == 'account').fold<double>(0.0, (s, p) => s + n(p['amount']).toDouble()));
      final already = (await AppDb.from('refunds').select('amount,method').eq('order_id', id)) as List;
      final refunded = already.fold<double>(0.0, (s, r) => s + n(r['amount']).toDouble());
      final acctBack = already.where((r) => r['method'] == 'account').fold<double>(0.0, (s, r) => s + n(r['amount']).toDouble());
      final toRefund = round2(paidAmount - refunded);
      final toAccount = round2((acctPaid - acctBack).clamp(0, toRefund));
      // Cash and card are each paid back the way they were paid, minus anything already refunded that way.
      final byMethod = <String, double>{};
      for (final p in pays.where((p) => p['method'] != 'account')) {
        byMethod['${p['method']}'] = (byMethod['${p['method']}'] ?? 0) + n(p['amount']).toDouble();
      }
      for (final r in already.where((r) => r['method'] != 'account')) {
        byMethod['${r['method']}'] = (byMethod['${r['method']}'] ?? 0) - n(r['amount']).toDouble();
      }
      byMethod.removeWhere((_, v) => v < 0.005);
      final toCustomer = round2(byMethod.values.fold<double>(0.0, (s, v) => s + v));
      // One id per refund line, so pressing the button again after a bad connection cannot pay it back twice.
      Future<void> refund(double amount, String method) => AppDb.rpc('issue_refund', params: {
            'p_order_id': id,
            'p_amount': amount,
            'p_method': method,
            'p_reason': 'Order cancelled: $reason',
            'p_restock': false,
            'p_id': _refundIds.putIfAbsent('$id|$method', () => LocalStore.newId()),
          });
      if (toAccount > 0.005) await refund(toAccount, 'account');
      for (final e in byMethod.entries) {
        await refund(round2(e.value), e.key);
      }
      await AppDb.from('orders').update({'status': 'void', 'void_reason': text}).eq('id', id);
      await SyncService.instance.syncNow();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Order #${o['order_ref']} cancelled. ${toAccount > 0.005 ? '${money(toAccount)} was credited to the customer account. ' : ''}Give the customer ${money(toCustomer > 0 ? toCustomer : 0)} back${byMethod.length > 1 ? ' (${byMethod.entries.map((e) => '${money(e.value)} ${e.key == 'cash' ? 'cash' : (e.key == 'eft' ? 'back by EFT' : 'to the card')}').join(', ')})' : ''}.')));
      }
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(dbErrorText(e, 'Cancelling a paid order needs an internet connection.'))));
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final open = LocalStore.rows('orders')
        .where((o) => const ['new', 'in_progress', 'ready'].contains(o['status']))
        .toList()
      ..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
    return AlertDialog(
      title: const Text('Cancel an order'),
      content: SizedBox(
        width: 480,
        child: open.isEmpty
            ? const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Text('No open orders to cancel.'))
            : ListView.separated(
                shrinkWrap: true,
                itemCount: open.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final o = open[i];
                  final id = o['id'] as String;
                  final items = OrderRepo.liveItemsFor(id);
                  final summary = items.map((e) => '${e['qty']}× ${e['name']}').join(', ');
                  final hasPayment = o['paid'] == true || OrderRepo.paidAmount(id) > 0;
                  final allowed = hasPayment ? _isManager : Perms.canCancelUnpaid;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('#${o['order_ref']} · ${money(n(o['total']))}${hasPayment ? ' · PAID' : ''}',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: allowed
                        ? TextButton(
                            style: TextButton.styleFrom(foregroundColor: Brand.red),
                            onPressed: _busy ? null : () => _cancel(o),
                            child: const Text('Cancel'),
                          )
                        : Text(hasPayment ? 'Paid: ask a\nsupervisor' : 'Ask a\nsupervisor', textAlign: TextAlign.right, style: TextStyle(color: Brand.muted)),
                  );
                },
              ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
