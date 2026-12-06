import 'dart:async';

import 'package:flutter/material.dart';

import '../auth/auth_service.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../receipt/receipt_service.dart';
import '../theme.dart';
import 'floor_plan.dart';
import 'menu_extras.dart';
import 'reservations.dart';

/// The live floor plan: every table with its guests, waiter, bill value, time occupied and status.
/// Tap a free table to seat guests; tap a busy one for its bill and for moving tables and items.
class FloorPlanView extends StatefulWidget {
  const FloorPlanView({
    super.key,
    required this.onOpenTable,
    required this.onAddItems,
    required this.onShowOrders,
  });

  /// Start a new bill at this table (guests may be null when not asked).
  final void Function(String table, int? guests) onOpenTable;

  /// Add items to this open bill.
  final void Function(String orderId) onAddItems;

  /// The existing open-orders window for this table (pay, remove items, bill, kitchen slip).
  final void Function(String table) onShowOrders;

  @override
  State<FloorPlanView> createState() => _FloorPlanViewState();
}

class _FloorPlanViewState extends State<FloorPlanView> {
  String? _area;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Minutes at each table keep counting.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _tap(TableStatus s) async {
    if (!s.busy) {
      int? guests;
      if (FloorPlan.askGuests) {
        guests = await askGuests(context, title: 'Table ${s.table.name}: how many guests?', initial: s.table.seats > 0 ? s.table.seats : 2);
        if (guests == null) return;
      }
      widget.onOpenTable(s.table.name, guests);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => TableActionsSheet(
        status: s,
        onAddItems: (id) {
          Navigator.pop(context);
          widget.onAddItems(id);
        },
        onShowOrders: () {
          Navigator.pop(context);
          widget.onShowOrders(s.table.name);
        },
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SyncService.instance,
      builder: (context, _) {
        final all = FloorPlan.tables();
        final areas = FloorPlan.areas(all);
        if (_area != null && !areas.contains(_area)) _area = null;
        final area = _area ?? (areas.isEmpty ? null : areas.first);
        final shown = all.where((t) => area == null || t.area == area).toList();
        final statuses = FloorPlan.statuses(shown).where(FloorPlan.canSee).toList();
        final allStatuses = FloorPlan.statuses(all);
        final busy = allStatuses.where((s) => s.busy).length;
        final guests = allStatuses.fold<int>(0, (a, s) => a + s.guests);
        final stray = FloorPlan.strayOrders(all);
        final counts = <TableState, int>{};
        for (final s in allStatuses) {
          counts[s.state] = (counts[s.state] ?? 0) + 1;
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              if (areas.length > 1)
                for (final a in areas)
                  ChoiceChip(
                    label: Text(a),
                    selected: a == area,
                    onSelected: (_) => setState(() => _area = a),
                  ),
              Text('$busy of ${all.length} tables busy · $guests guests',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: Brand.navy)),
              for (final e in FloorPlan.stateNames.entries)
                if ((counts[e.key] ?? 0) > 0)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    avatar: CircleAvatar(backgroundColor: FloorPlan.stateColors[e.key], radius: 6),
                    label: Text('${e.value} ${counts[e.key]}', style: const TextStyle(fontSize: 12)),
                  ),
            ]),
          ),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final maxX = shown.fold<double>(600, (m, t) => t.x + t.w > m ? t.x + t.w : m) + 30;
              final maxY = shown.fold<double>(300, (m, t) => t.y + t.h > m ? t.y + t.h : m) + 30;
              final scale = (box.maxWidth / maxX).clamp(0.45, 1.8).toDouble();
              return SingleChildScrollView(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: maxX * scale,
                    height: maxY * scale,
                    child: Stack(children: [
                      for (final s in statuses)
                        Positioned(
                          left: s.table.x * scale,
                          top: s.table.y * scale,
                          width: (s.table.w * scale).clamp(64, 400).toDouble(),
                          height: (s.table.h * scale).clamp(64, 400).toDouble(),
                          child: TableTile(status: s, onTap: () => _tap(s)),
                        ),
                    ]),
                  ),
                ),
              );
            }),
          ),
          if (stray.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Wrap(spacing: 8, runSpacing: 6, children: [
                const Text('Not on the plan:', style: TextStyle(color: Brand.muted)),
                for (final o in stray)
                  ActionChip(
                    label: Text('Table ${o['table_no']} · ${money(n(o['total']))}'),
                    onPressed: () => widget.onShowOrders('${o['table_no']}'),
                  ),
              ]),
            ),
        ]);
      },
    );
  }
}

/// One table on the plan.
class TableTile extends StatelessWidget {
  const TableTile({super.key, required this.status, required this.onTap, this.selected = false});
  final TableStatus status;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final t = s.table;
    final color = FloorPlan.stateColors[s.state]!;
    final round = t.shape == 'round';
    final small = t.w < 80 || t.h < 80;
    final border = selected
        ? Border.all(color: Brand.gold, width: 4)
        : Border.all(color: s.overTime ? Brand.red : color, width: s.overTime ? 4 : 2);
    final waiter = FloorPlan.initials(s.waiterId);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        customBorder: round ? const CircleBorder() : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: Container(
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: s.busy ? color.withOpacity(0.12) : Colors.white,
            shape: round ? BoxShape.circle : BoxShape.rectangle,
            borderRadius: round ? null : BorderRadius.circular(t.shape == 'bar' ? 4 : 12),
            border: border,
          ),
          padding: const EdgeInsets.all(4),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Text(t.name, style: TextStyle(fontWeight: FontWeight.w900, fontSize: small ? 15 : 19, color: Brand.navy)),
                if (s.overTime) const Padding(padding: EdgeInsets.only(left: 3), child: Icon(Icons.alarm, size: 15, color: Brand.red)),
              ]),
              if (!s.busy) ...[
                Text('${t.seats > 0 ? '${t.seats} seats · ' : ''}Free',
                    style: const TextStyle(fontSize: 11, color: Brand.green, fontWeight: FontWeight.w700)),
                Builder(builder: (_) {
                  final b = Reservations.nextFor(t.name);
                  if (b == null) return const SizedBox.shrink();
                  return Container(
                    margin: const EdgeInsets.only(top: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(color: Brand.gold, borderRadius: BorderRadius.circular(6)),
                    child: Text('Booked ${Reservations.hm(b['at'])} · ${b['name']} (${b['guests']})',
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
                  );
                }),
              ]
              else ...[
                Text(FloorPlan.stateNames[s.state]!, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w800)),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.people_alt_outlined, size: 12, color: Brand.muted),
                  Text(' ${s.guests}', style: const TextStyle(fontSize: 11)),
                  const SizedBox(width: 6),
                  const Icon(Icons.schedule, size: 12, color: Brand.muted),
                  Text(' ${FloorPlan.duration(s.minutes)}', style: TextStyle(fontSize: 11, color: s.overTime ? Brand.red : null)),
                ]),
                if (FloorPlan.showValue)
                  Text(money(s.value), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900)),
                if (waiter.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(color: Brand.navy, borderRadius: BorderRadius.circular(6)),
                    child: Text(waiter, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                  ),
                if (s.orders.length > 1)
                  Text('${s.orders.length} bills', style: const TextStyle(fontSize: 10, color: Brand.muted)),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// Number of guests, with big buttons for touch screens.
Future<int?> askGuests(BuildContext context, {required String title, int initial = 2}) {
  var v = initial < 0 ? 0 : initial;
  return showDialog<int>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.filledTonal(iconSize: 32, onPressed: v > 0 ? () => set(() => v--) : null, icon: const Icon(Icons.remove)),
            SizedBox(width: 90, child: Text('$v', textAlign: TextAlign.center, style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w900))),
            IconButton.filledTonal(iconSize: 32, onPressed: v < 999 ? () => set(() => v++) : null, icon: const Icon(Icons.add)),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final q in const [1, 2, 3, 4, 5, 6, 8, 10, 12])
              ChoiceChip(label: Text('$q'), selected: v == q, onSelected: (_) => set(() => v = q)),
          ]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, v), child: const Text('OK')),
        ],
      ),
    ),
  );
}

/// What can be done with a busy table.
class TableActionsSheet extends StatefulWidget {
  const TableActionsSheet({super.key, required this.status, required this.onAddItems, required this.onShowOrders});
  final TableStatus status;
  final void Function(String orderId) onAddItems;
  final VoidCallback onShowOrders;

  @override
  State<TableActionsSheet> createState() => _TableActionsSheetState();
}

class _TableActionsSheetState extends State<TableActionsSheet> {
  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  TableStatus get s => widget.status;

  Future<String?> _pickTable({required String title, required bool free, String? except}) async {
    final list = FloorPlan.statuses().where((x) => x.table.name != except && (free ? !x.busy : x.busy)).toList();
    if (list.isEmpty) {
      _say(free ? 'There is no free table.' : 'There is no other busy table.');
      return null;
    }
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Wrap(spacing: 10, runSpacing: 10, children: [
              for (final x in list)
                SizedBox(
                  width: 110,
                  height: 100,
                  child: TableTile(status: x, onTap: () => Navigator.pop(ctx, x.table.name)),
                ),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
  }

  Future<void> _done(String msg) async {
    SyncService.instance.syncNow();
    if (!mounted) return;
    Navigator.pop(context);
    _say(msg);
  }

  Future<void> _transfer() async {
    final to = await _pickTable(title: 'Move table ${s.table.name} to which table?', free: true, except: s.table.name);
    if (to == null) return;
    await FloorPlan.transfer(s, to);
    await _done('Table ${s.table.name} moved to table $to.');
  }

  Future<void> _join() async {
    final to = await _pickTable(title: 'Join which free table to table ${s.table.name}?', free: true, except: s.table.name);
    if (to == null) return;
    await FloorPlan.joinTable(s.main!, to);
    await _done('Tables ${s.table.name} and $to are now one table.');
  }

  Future<void> _combine() async {
    final other = await _pickTable(title: 'Combine which table\'s bill into table ${s.table.name}?', free: false, except: s.table.name);
    if (other == null) return;
    final from = FloorPlan.statuses().firstWhere((x) => x.table.name == other);
    for (final o in from.orders) {
      final err = await FloorPlan.mergeBills(s.main!, o);
      if (err != null) {
        _say(err);
        return;
      }
    }
    await FloorPlan.joinTable(LocalStore.row('orders', s.main!['id']) ?? s.main!, other);
    await _done('Table $other\'s bill is now on table ${s.table.name}.');
  }

  Future<void> _combineBillsHere() async {
    for (final o in s.orders.skip(1)) {
      final err = await FloorPlan.mergeBills(s.main!, o);
      if (err != null) {
        _say(err);
        return;
      }
    }
    await _done('The bills on table ${s.table.name} are now one bill.');
  }

  Future<void> _moveItems(Map<String, dynamic> order) async {
    final moved = await showDialog<String>(context: context, builder: (_) => MoveItemsDialog(order: order));
    if (moved != null) await _done(moved);
  }

  Future<void> _guests(Map<String, dynamic> o) async {
    final g = await askGuests(context, title: 'Guests at table ${s.table.name}', initial: n(o['guests']).toInt());
    if (g == null) return;
    if (!dbHas('orders', 'guests')) {
      _say('Guests need the floor plan update on the database.');
      return;
    }
    await LocalStore.patch('orders', o['id'], {'guests': g});
    await _done('Guests set to $g.');
  }

  Future<void> _waiter(Map<String, dynamic> o) async {
    final staff = LocalStore.rows('staff_profiles').where((p) => p['active'] != false && p['role'] != 'kitchen').toList()
      ..sort((a, b) => '${a['full_name']}'.compareTo('${b['full_name']}'));
    final pick = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Who serves table ${s.table.name}?'),
        children: [
          for (final p in staff)
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, p['id'] as String), child: Text('${p['full_name']}')),
        ],
      ),
    );
    if (pick == null) return;
    if (!dbHas('orders', 'waiter_id')) {
      _say('Waiters need the floor plan update on the database.');
      return;
    }
    for (final x in s.orders) {
      await LocalStore.patch('orders', x['id'], {'waiter_id': pick});
    }
    await _done('${FloorPlan.staffName(pick)} now serves table ${s.table.name}.');
  }

  Future<void> _printBill(Map<String, dynamic> o) async {
    await MenuExtras.maybeAddServiceCharge(context, o['id'] as String);
    if (!mounted) return;
    if (dbHas('orders', 'bill_printed_at')) {
      await LocalStore.patch('orders', o['id'], {'bill_printed_at': DateTime.now().toUtc().toIso8601String()});
      SyncService.instance.syncNow();
    }
    if (!mounted) return;
    await showReceiptDialog(context, o['id'] as String);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final main = s.main!;
    final multi = s.orders.length > 1;
    Widget action(IconData icon, String label, VoidCallback onTap, {String? sub}) => ListTile(
          leading: Icon(icon, color: Brand.navy),
          title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: sub == null ? null : Text(sub),
          onTap: onTap,
        );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), children: [
          Text('Table ${main['table_no']}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Brand.navy)),
          Text([
            FloorPlan.stateNames[s.state]!,
            '${s.guests} guest${s.guests == 1 ? '' : 's'}',
            FloorPlan.duration(s.minutes),
            if (FloorPlan.staffName(s.waiterId).isNotEmpty) FloorPlan.staffName(s.waiterId),
            money(s.value),
            if (s.due + 0.005 < s.value) 'still owed ${money(s.due)}',
          ].join(' · '), style: const TextStyle(color: Brand.muted)),
          const SizedBox(height: 6),
          for (final o in s.orders) ...[
            const Divider(),
            Text('Bill #${o['order_ref']} · ${money(n(o['total']))}', style: const TextStyle(fontWeight: FontWeight.w800)),
            Text(OrderRepo.liveItemsFor(o['id'] as String).map((i) => '${i['qty']}× ${i['name']}').join(', '),
                maxLines: 3, overflow: TextOverflow.ellipsis),
            Wrap(spacing: 8, runSpacing: 6, children: [
              FilledButton.icon(onPressed: () => widget.onAddItems(o['id'] as String), icon: const Icon(Icons.add), label: const Text('Add items')),
              OutlinedButton.icon(onPressed: () => _printBill(o), icon: const Icon(Icons.receipt_long), label: const Text('Print bill')),
              OutlinedButton.icon(onPressed: () => _moveItems(o), icon: const Icon(Icons.call_split), label: const Text('Split / move items')),
              OutlinedButton.icon(onPressed: () => _guests(o), icon: const Icon(Icons.people_alt_outlined), label: const Text('Guests')),
            ]),
          ],
          const Divider(),
          action(Icons.point_of_sale, 'Pay, remove items, kitchen slip', widget.onShowOrders),
          action(Icons.swap_horiz, 'Transfer to another table', _transfer, sub: 'Moves everything to a free table.'),
          action(Icons.table_restaurant, 'Join a free table to this one', _join, sub: 'One big group at two tables, one bill.'),
          action(Icons.merge, 'Combine another table\'s bill into this one', _combine),
          if (multi) action(Icons.call_merge, 'Make the ${s.orders.length} bills on this table one bill', _combineBillsHere),
          action(Icons.badge_outlined, 'Change the waiter', () => _waiter(main)),
        ]),
      ),
    );
  }
}

/// Split a bill: choose items (and how many of each) and where they go: a new bill on this table,
/// or another table's bill.
class MoveItemsDialog extends StatefulWidget {
  const MoveItemsDialog({super.key, required this.order});
  final Map<String, dynamic> order;

  @override
  State<MoveItemsDialog> createState() => _MoveItemsDialogState();
}

class _MoveItemsDialogState extends State<MoveItemsDialog> {
  final Map<String, int> _take = {};
  String _target = 'new'; // 'new' or an order id
  bool _busy = false;
  String? _error;

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    final items = OrderRepo.liveItemsFor(o['id'] as String);
    final others = FloorPlan.openTableOrders().where((x) => x['id'] != o['id']).toList();
    final value = items.fold<double>(0, (s, i) => s + (_take[i['id']] ?? 0) * n(i['unit_price']).toDouble());
    final count = _take.values.fold<int>(0, (s, v) => s + v);
    return AlertDialog(
      title: Text('Split bill #${o['order_ref']}'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Choose what moves. Tap + for each one; a line of several (3 cokes) can be split.',
                style: TextStyle(color: Brand.muted)),
            const SizedBox(height: 8),
            for (final i in items)
              Row(children: [
                Expanded(child: Text('${i['qty']}× ${i['name']}  ·  ${money(n(i['unit_price']))} each')),
                IconButton(
                  onPressed: (_take[i['id']] ?? 0) > 0 ? () => setState(() => _take[i['id'] as String] = (_take[i['id']] ?? 0) - 1) : null,
                  icon: const Icon(Icons.remove_circle_outline),
                ),
                SizedBox(width: 28, child: Text('${_take[i['id']] ?? 0}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w900))),
                IconButton(
                  onPressed: (_take[i['id']] ?? 0) < n(i['qty']).toInt()
                      ? () => setState(() => _take[i['id'] as String] = (_take[i['id']] ?? 0) + 1)
                      : null,
                  icon: const Icon(Icons.add_circle_outline),
                ),
              ]),
            const Divider(),
            const Text('Move to', style: TextStyle(fontWeight: FontWeight.w800)),
            RadioListTile<String>(
              contentPadding: EdgeInsets.zero,
              value: 'new',
              groupValue: _target,
              onChanged: (v) => setState(() => _target = v!),
              title: Text('A new bill on table ${o['table_no']} (pay separately)'),
            ),
            for (final x in others)
              RadioListTile<String>(
                contentPadding: EdgeInsets.zero,
                value: x['id'] as String,
                groupValue: _target,
                onChanged: (v) => setState(() => _target = v!),
                title: Text('Table ${x['table_no']} · bill #${x['order_ref']} · ${money(n(x['total']))}'),
              ),
            if (_error != null) Text(_error!, style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: count == 0 || _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  if (OrderRepo.paidAmount(o['id'] as String) > 0) {
                    setState(() {
                      _busy = false;
                      _error = 'Part of this bill is already paid, so items cannot be moved off it.';
                    });
                    return;
                  }
                  final target = _target == 'new' ? await FloorPlan.newBillLike(o) : _target;
                  for (final i in items) {
                    final k = _take[i['id']] ?? 0;
                    if (k <= 0) continue;
                    final err = await FloorPlan.moveItem(LocalStore.row('order_items', i['id']) ?? i, k, target);
                    if (err != null) {
                      setState(() {
                        _busy = false;
                        _error = err;
                      });
                      return;
                    }
                  }
                  final t = LocalStore.row('orders', target);
                  if (context.mounted) {
                    Navigator.pop(context, '$count item${count == 1 ? '' : 's'} (${money(value)}) moved to bill #${t?['order_ref'] ?? ''}.');
                  }
                },
          child: Text(count == 0 ? 'Choose items' : 'Move $count (${money(value)})'),
        ),
      ],
    );
  }
}

/// Who is signed in may only see their own tables (setting); used by screens that list bills.
bool canSeeOrder(Map<String, dynamic> o) {
  if (!FloorPlan.ownTablesOnly) return true;
  final role = AuthService.instance.role;
  if (role == 'admin' || role == 'supervisor') return true;
  return (o['waiter_id'] ?? o['created_by']) == AuthService.instance.currentUserId;
}
