import 'package:flutter/material.dart';

import '../auth/auth_service.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import 'modules.dart';

/// Waiter mode: this device (a phone or small tablet) is used by a waiter, so the till opens on the
/// floor plan and goes back to it after every order. Set per device under Settings > This till.
bool get waiterPhone => LocalStore.getMeta('waiter_phone') == true;

/// One table on the floor plan (saved, or made up from the number of tables when no plan is drawn).
class FloorTable {
  FloorTable({
    required this.id,
    required this.name,
    this.area = 'Main',
    this.seats = 4,
    this.shape = 'square',
    this.x = 0,
    this.y = 0,
    this.w = 90,
    this.h = 90,
    this.waiterId,
    this.saved = true,
  });

  final String id;
  String name;
  String area;
  int seats;
  String shape;
  double x, y, w, h;
  String? waiterId;
  final bool saved;

  factory FloorTable.of(Map<String, dynamic> r) => FloorTable(
        id: '${r['id']}',
        name: '${r['name']}',
        area: '${r['area'] ?? 'Main'}',
        seats: n(r['seats']).toInt(),
        shape: '${r['shape'] ?? 'square'}',
        x: n(r['x']).toDouble(),
        y: n(r['y']).toDouble(),
        w: n(r['w'] ?? 90).toDouble(),
        h: n(r['h'] ?? 90).toDouble(),
        waiterId: r['waiter_id'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'name': name.trim(),
        'area': area.trim().isEmpty ? 'Main' : area.trim(),
        'seats': seats,
        'shape': shape,
        'x': x.roundToDouble(),
        'y': y.roundToDouble(),
        'w': w.roundToDouble(),
        'h': h.roundToDouble(),
        'waiter_id': waiterId,
      };
}

/// What is happening at a table, from its open bills.
enum TableState { free, ordered, cooking, ready, eating, bill, partPaid }

class TableStatus {
  TableStatus(this.table, this.orders);
  final FloorTable table;

  /// Open (unpaid, not cancelled) eat-in bills on this table, oldest first.
  final List<Map<String, dynamic>> orders;

  bool get busy => orders.isNotEmpty;
  Map<String, dynamic>? get main => orders.isEmpty ? null : orders.first;

  int get guests => orders.fold(0, (s, o) => s + n(o['guests']).toInt());
  double get value => orders.fold(0.0, (s, o) => s + n(o['total']).toDouble());
  double get due => orders.fold(0.0, (s, o) => s + OrderRepo.balance(o['id'] as String));

  DateTime? get since => orders
      .map((o) => parseTime(o['created_at']))
      .whereType<DateTime>()
      .fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);

  int get minutes => since == null ? 0 : DateTime.now().difference(since!).inMinutes;

  String? get waiterId => main == null ? table.waiterId : (main!['waiter_id'] ?? main!['created_by']) as String?;

  TableState get state {
    if (orders.isEmpty) return TableState.free;
    if (orders.any((o) => OrderRepo.paidAmount(o['id'] as String) > 0)) return TableState.partPaid;
    if (orders.any((o) => o['bill_printed_at'] != null)) return TableState.bill;
    final st = orders.map((o) => '${o['status']}').toSet();
    if (st.contains('ready')) return TableState.ready;
    if (st.contains('in_progress')) return TableState.cooking;
    if (st.contains('new')) return TableState.ordered;
    return TableState.eating;
  }

  bool get overTime => busy && minutes >= FloorPlan.warnMinutes;
}

/// Floor plan module: tables drawn on a plan, what each table is doing, and moving bills and items
/// between tables. Everything is on this till and goes through the normal sync, so it works offline.
class FloorPlan {
  FloorPlan._();

  static const key = 'floor_plan';

  static bool get enabled => Modules.on(key);
  static int get warnMinutes => Modules.value<int>('floor_warn_minutes', 90);
  static bool get askGuests => Modules.value<bool>('floor_ask_guests', true);
  static bool get showValue => Modules.value<bool>('floor_show_value', true);
  static bool get ownTablesOnly => Modules.value<bool>('floor_own_tables', false);

  static const stateNames = {
    TableState.free: 'Free',
    TableState.ordered: 'Ordered',
    TableState.cooking: 'Cooking',
    TableState.ready: 'Food ready',
    TableState.eating: 'Eating',
    TableState.bill: 'Bill printed',
    TableState.partPaid: 'Part paid',
  };

  static const stateColors = {
    TableState.free: Color(0xFF17794A),
    TableState.ordered: Color(0xFF2C6BD6),
    TableState.cooking: Color(0xFFE08A00),
    TableState.ready: Color(0xFF8E3FD1),
    TableState.eating: Color(0xFF138C8C),
    TableState.bill: Color(0xFFC8283A),
    TableState.partPaid: Color(0xFFB5179E),
  };

  /// Saved tables, or tables 1..N in rows when no plan has been drawn yet.
  static List<FloorTable> tables() {
    final saved = LocalStore.rows('floor_tables').where((t) => t['active'] != false).map(FloorTable.of).toList()
      ..sort((a, b) => _natural(a.name, b.name));
    if (saved.isNotEmpty) return saved;
    final count = n(companyRow()?['table_count'] ?? 12).toInt();
    return [for (var i = 0; i < count; i++) defaultTable(i)];
  }

  static FloorTable defaultTable(int i, {String? id}) => FloorTable(
        id: id ?? 'auto-${i + 1}',
        name: '${i + 1}',
        x: 30.0 + (i % 6) * 150,
        y: 30.0 + (i ~/ 6) * 140,
        saved: id != null,
      );

  static List<String> areas(List<FloorTable> list) {
    final a = <String>[];
    for (final t in list) {
      if (!a.contains(t.area)) a.add(t.area);
    }
    return a;
  }

  /// "Table 12" before "Table 2"? No: numbers sort as numbers.
  static int _natural(String a, String b) {
    final na = int.tryParse(a.replaceAll(RegExp(r'[^0-9]'), ''));
    final nb = int.tryParse(b.replaceAll(RegExp(r'[^0-9]'), ''));
    final pa = a.replaceAll(RegExp(r'[0-9]'), ''), pb = b.replaceAll(RegExp(r'[0-9]'), '');
    if (pa != pb) return pa.compareTo(pb);
    if (na != null && nb != null && na != nb) return na.compareTo(nb);
    return a.compareTo(b);
  }

  /// The table names an order sits at: "4+5" (tables joined for a big group) is tables 4 and 5.
  static List<String> tablesOf(Map<String, dynamic> o) =>
      '${o['table_no'] ?? ''}'.split('+').map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).toList();

  static List<Map<String, dynamic>> openTableOrders() => LocalStore.rows('orders')
      .where((o) => o['paid'] != true && o['status'] != 'void' && o['order_type'] == 'eat_in' && o['table_no'] != null)
      .toList()
    ..sort((a, b) => '${a['created_at']}'.compareTo('${b['created_at']}'));

  static List<TableStatus> statuses([List<FloorTable>? list]) {
    final ts = list ?? tables();
    final open = openTableOrders();
    return [
      for (final t in ts)
        TableStatus(t, open.where((o) => tablesOf(o).contains(t.name.trim().toLowerCase())).toList()),
    ];
  }

  /// Bills whose table is not on the plan (typed by hand, or a table that was removed).
  static List<Map<String, dynamic>> strayOrders(List<FloorTable> list) {
    final names = {for (final t in list) t.name.trim().toLowerCase()};
    return openTableOrders().where((o) => !tablesOf(o).any(names.contains)).toList();
  }

  static String staffName(String? id) {
    if (id == null) return '';
    final s = LocalStore.row('staff_profiles', id);
    return '${s?['full_name'] ?? ''}';
  }

  static String initials(String? id) {
    final name = staffName(id).trim();
    if (name.isEmpty) return '';
    final parts = name.split(RegExp(r'\s+'));
    return parts.take(2).map((p) => p[0].toUpperCase()).join();
  }

  /// Waiters only see their own tables when the setting is on (managers always see every table).
  static bool canSee(TableStatus s) {
    if (!ownTablesOnly) return true;
    final role = AuthService.instance.role;
    if (role == 'admin' || role == 'supervisor') return true;
    if (!s.busy) return true;
    final me = AuthService.instance.currentUserId;
    return s.orders.any((o) => (o['waiter_id'] ?? o['created_by']) == me);
  }

  static String duration(int minutes) => minutes < 60 ? '$minutes min' : '${minutes ~/ 60}h ${minutes % 60}m';

  // ── changing bills ─────────────────────────────────────────────────────

  /// Moves every open bill on [from] to table [to] (keeping any other joined tables).
  static Future<void> transfer(TableStatus from, String to) async {
    for (final o in from.orders) {
      final names = '${o['table_no']}'.split('+').map((s) => s.trim()).toList();
      final i = names.indexWhere((s) => s.toLowerCase() == from.table.name.trim().toLowerCase());
      if (i >= 0) {
        names[i] = to.trim();
      } else {
        names
          ..clear()
          ..add(to.trim());
      }
      await LocalStore.patch('orders', o['id'], {'table_no': names.toSet().join('+')});
    }
  }

  /// Seats one group at two tables: the bill now belongs to both ("4+5").
  static Future<void> joinTable(Map<String, dynamic> order, String table) async {
    final names = '${order['table_no']}'.split('+').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (!names.any((s) => s.toLowerCase() == table.trim().toLowerCase())) names.add(table.trim());
    await LocalStore.patch('orders', order['id'], {'table_no': names.join('+')});
  }

  /// Puts every item of [other] on [into] and closes [other] as merged. Only bills with no payment.
  static Future<String?> mergeBills(Map<String, dynamic> into, Map<String, dynamic> other) async {
    if (into['id'] == other['id']) return null;
    if (OrderRepo.paidAmount(other['id'] as String) > 0 || OrderRepo.paidAmount(into['id'] as String) > 0) {
      return 'A bill that is partly paid cannot be combined. Finish or refund the payment first.';
    }
    for (final i in OrderRepo.liveItemsFor(other['id'] as String)) {
      await LocalStore.patch('order_items', i['id'], {'order_id': into['id']});
    }
    // Guests come along; the other bill is closed as "merged into" this one (not a cancellation).
    await LocalStore.patch('orders', into['id'], {
      if (dbHas('orders', 'guests')) 'guests': n(into['guests']).toInt() + n(other['guests']).toInt(),
    });
    await OrderRepo.recalc(into['id'] as String);
    await LocalStore.patch('orders', other['id'], {
      'status': 'void',
      'void_reason': 'Combined with #${into['order_ref']}',
      'voided_at': DateTime.now().toUtc().toIso8601String(),
      'voided_by': AuthService.instance.currentUserId,
      'subtotal': 0,
      'vat': 0,
      'total': 0,
      if (dbHas('orders', 'merged_into')) 'merged_into': into['id'],
    });
    return null;
  }

  /// Moves [qty] of an item to [targetOrderId]: the whole line moves, or part of it is split off.
  static Future<String?> moveItem(Map<String, dynamic> item, int qty, String targetOrderId) async {
    final from = item['order_id'] as String;
    if (from == targetOrderId) return null;
    if (OrderRepo.paidAmount(from) > 0) {
      return 'Items cannot leave a bill that is partly paid.';
    }
    final total = n(item['qty']).toInt();
    if (qty <= 0 || qty > total) return null;
    if (qty == total) {
      await LocalStore.patch('order_items', item['id'], {'order_id': targetOrderId});
    } else {
      if (!dbHas('order_items', 'split_out')) {
        return 'Splitting a line needs the floor plan update on the database. Move the whole line instead.';
      }
      final copy = Map<String, dynamic>.from(item)
        ..remove('unit_cost')
        ..remove('updated_at');
      copy['id'] = LocalStore.newId();
      copy['order_id'] = targetOrderId;
      copy['qty'] = qty;
      copy['moved_from'] = item['id'];
      copy['split_out'] = 0;
      await LocalStore.insert('order_items', copy);
      await LocalStore.patch('order_items', item['id'], {
        'qty': total - qty,
        'split_out': n(item['split_out']).toInt() + qty,
      });
    }
    await OrderRepo.recalc(from);
    await OrderRepo.recalc(targetOrderId);
    return null;
  }

  /// A new, empty bill on the same table (to split a table's bill into several).
  static Future<String> newBillLike(Map<String, dynamic> o, {String? table}) async {
    final id = await OrderRepo.create(
      lines: const [],
      type: 'eat_in',
      table: table ?? '${o['table_no']}',
      guests: 0,
      waiterId: (o['waiter_id'] ?? o['created_by']) as String?,
    );
    // Same kitchen progress as the bill it came from (no empty ticket on the kitchen screen).
    final st = '${o['status']}';
    if (st != 'new') await LocalStore.patch('orders', id, {'status': st});
    return id;
  }
}
