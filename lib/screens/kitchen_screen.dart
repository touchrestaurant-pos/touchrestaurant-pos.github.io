import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../modules/modules.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../platform/alerts.dart';
import '../theme.dart';

Color get _bg => Brand.navyDark;
Color get _card => Color.lerp(Brand.navy, Colors.white, 0.08)!;
Color get _line => Color.lerp(Brand.navy, Colors.white, 0.20)!;
Color get _soft => Brand.line;
const _green = Color(0xFF1E7A4A);
const _amber = Color(0xFFF2B230);
const _red = Color(0xFFC8283A);
const _ok = Color(0xFF2FA866);

/// The kitchen queue: tap items as they are made, start an order, mark it ready.
class KitchenScreen extends StatefulWidget {
  const KitchenScreen({super.key});

  @override
  State<KitchenScreen> createState() => _KitchenScreenState();
}

class _KitchenScreenState extends State<KitchenScreen> {
  Timer? _tick;
  String _filter = 'all'; // all, new, progress, special
  bool _alertOpen = false;
  Set<String>? _seen; // orders and added items already announced
  int _ticks = 0;
  bool get _soundOn => LocalStore.getMeta('kitchen_sound') != false;

  /// Beeps once for each new order or item added to an order.
  void _announce(List<Map<String, dynamic>> active) {
    final now = <String>{};
    for (final o in active) {
      now.add('o:${o['id']}');
      for (final i in OrderRepo.itemsFor(o['id'] as String)) {
        if (i['added_later'] == true && i['voided'] != true && Modules.forKitchen(i)) now.add('i:${i['id']}');
      }
    }
    final seen = _seen;
    _seen = {...?seen, ...now};
    if (seen == null) return; // first look: nothing is "new"
    if (now.difference(seen).isNotEmpty && _soundOn) playAlert();
  }
  Future<void>? _acking;

  /// Orders cancelled in the last 12 hours that no kitchen screen has acknowledged yet.
  /// The acknowledgement is stored on the order itself, so it shows once for everyone.
  List<Map<String, dynamic>> _cancelled() {
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    return LocalStore.rows('orders').where((o) {
      final t = parseTime(o['voided_at']);
      return o['status'] == 'void' &&
          o['cancel_ack_at'] == null &&
          t != null &&
          t.isAfter(cutoff);
    }).toList()
      ..sort((a, b) => '${a['voided_at']}'.compareTo('${b['voided_at']}'));
  }

  Future<void> _ack(Iterable<String> ids) async {
    final now = DateTime.now().toUtc().toIso8601String();
    for (final id in ids) {
      await LocalStore.upsert('orders', {'id': id, 'cancel_ack_at': now});
    }
    SyncService.instance.syncNow();
  }

  void _maybeAlert(List<Map<String, dynamic>> cancelled) {
    if (_alertOpen || cancelled.isEmpty) return;
    _alertOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF3A0F18),
          title: const Row(children: [
            Icon(Icons.cancel, color: Colors.white),
            SizedBox(width: 10),
            Text('ORDER CANCELLED', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
          ]),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final o in cancelled) ...[
                Text('#${o['order_ref']}',
                    style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800)),
                Text('${o['void_reason'] ?? 'Cancelled by customer'}',
                    style: TextStyle(color: _soft, fontSize: 16)),
                const SizedBox(height: 12),
              ],
              const Text('Stop making these orders.',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ],
          ),
          actions: [
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _red, foregroundColor: Colors.white),
              onPressed: () {
                _acking = _ack(cancelled.map((o) => o['id'] as String));
                Navigator.pop(ctx);
              },
              child: const Text('OK, understood'),
            ),
          ],
        ),
      );
      // Wait until the acknowledgement is saved, so the popup cannot come back.
      try {
        await _acking;
      } catch (_) {}
      _acking = null;
      _alertOpen = false;
      if (mounted) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    keepScreenOn(true);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      _ticks++;
      if (_ticks % 30 == 0) keepScreenOn(true);
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    keepScreenOn(false);
    super.dispose();
  }

  Future<void> _setStatus(String id, String status) async {
    await OrderRepo.setStatus(id, status);
    SyncService.instance.syncNow();
  }

  bool _hasSpecial(Map<String, dynamic> order) => OrderRepo.liveItemsFor(order['id'] as String)
      .any((i) => ('${i['notes'] ?? ''}').trim().isNotEmpty);

  /// Sizes follow the screen: a small tablet keeps today's sizes, a big TV gets bigger text.
  double _scaleFor(double width) => (width / 1280).clamp(0.9, 1.45);
  int _columnsFor(double width) => width >= 1800
      ? 5
      : width >= 1400
          ? 4
          : width >= 1000
              ? 3
              : width >= 620
                  ? 2
                  : 1;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SyncService.instance,
      builder: (context, _) {
        final all = LocalStore.rows('orders');
        final cancelled = _cancelled();
        _maybeAlert(cancelled);
        final active = all
            .where((o) => o['status'] == 'new' || o['status'] == 'in_progress')
            // Kitchen module: an order with only non-kitchen items (e.g. drinks) is not shown.
            // An order whose items have not arrived yet still shows.
            .where((o) {
              if (!Modules.on(Modules.kitchenItems)) return true;
              final items = OrderRepo.itemsFor(o['id'] as String);
              return items.isEmpty || items.any(Modules.forKitchen);
            })
            .toList()
          ..sort((a, b) => '${a['sent_at'] ?? a['created_at']}'.compareTo('${b['sent_at'] ?? b['created_at']}'));
        _announce(active);
        final ready = all.where((o) => o['status'] == 'ready').toList()
          ..sort((a, b) => '${a['ready_at']}'.compareTo('${b['ready_at']}'));

        final shown = active.where((o) {
          switch (_filter) {
            case 'new':
              return o['status'] == 'new';
            case 'progress':
              return o['status'] == 'in_progress';
            case 'special':
              return _hasSpecial(o);
            default:
              return true;
          }
        }).toList();

        final done = all
            .where((o) => parseTime(o['ready_at']) != null && parseTime(o['sent_at']) != null)
            .toList();
        Duration? avg;
        if (done.isNotEmpty) {
          final total = done.fold<int>(
              0,
              (s, o) =>
                  s + parseTime(o['ready_at'])!.difference(parseTime(o['sent_at'])!).inSeconds);
          avg = Duration(seconds: total ~/ done.length);
        }

        return LayoutBuilder(builder: (context, box) {
          final s = _scaleFor(box.maxWidth);
          return Container(
            color: _bg,
            child: Column(
              children: [
                _topBar(active, ready.length, avg, s),
                Expanded(
                  child: shown.isEmpty
                      ? Center(
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.check_circle_outline, color: _soft.withOpacity(0.6), size: 64 * s),
                          SizedBox(height: 10 * s),
                          Text(_filter == 'all' ? 'No orders waiting' : 'Nothing in this view',
                              style: TextStyle(color: _soft, fontSize: 22 * s, fontWeight: FontWeight.w700)),
                        ]))
                      : _columns(shown, box.maxWidth, s),
                ),
                _readyStrip(ready, s),
              ],
            ),
          );
        });
      },
    );
  }

  /// Oldest order top-left; each next order goes into the shortest column, so there are no gaps.
  Widget _columns(List<Map<String, dynamic>> shown, double width, double s) {
    final n = _columnsFor(width);
    final cols = List.generate(n, (_) => <Widget>[]);
    final heights = List.filled(n, 0.0);
    for (final o in shown) {
      var c = 0;
      for (var k = 1; k < n; k++) {
        if (heights[k] < heights[c] - 0.5) c = k;
      }
      final lines = _groups(OrderRepo.itemsFor(o['id'] as String).where(Modules.forKitchen).toList());
      final notes = lines.where((g) => g.notes.isNotEmpty).length;
      heights[c] += 180 + lines.length * 44 + notes * 40;
      cols[c].add(Padding(padding: EdgeInsets.only(bottom: 14 * s), child: _orderCard(o, s)));
    }
    return SingleChildScrollView(
      padding: EdgeInsets.all(14 * s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < n; i++) ...[
            if (i > 0) SizedBox(width: 14 * s),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: cols[i])),
          ],
        ],
      ),
    );
  }

  Widget _topBar(List<Map<String, dynamic>> active, int readyCount, Duration? avg, double s) {
    final newCount = active.where((o) => o['status'] == 'new').length;
    final progress = active.where((o) => o['status'] == 'in_progress').length;
    final special = active.where(_hasSpecial).length;
    final now = DateTime.now();
    final clock = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    Widget count(String key, String label, int n, Color color) {
      final on = _filter == key;
      return Padding(
        padding: EdgeInsets.only(right: 8 * s),
        child: Material(
          color: on ? color.withOpacity(0.22) : Colors.transparent,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10), side: BorderSide(color: on ? color : _line, width: on ? 2 : 1)),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            canRequestFocus: false,
            onTap: () => setState(() => _filter = on && key != 'all' ? 'all' : key),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 6 * s),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('$n', style: TextStyle(color: color, fontSize: 22 * s, fontWeight: FontWeight.w800)),
                SizedBox(width: 6 * s),
                Text(label, style: TextStyle(color: Colors.white, fontSize: 14 * s, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      );
    }

    Widget stat(String label, String value) => Padding(
          padding: EdgeInsets.only(left: 18 * s),
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: TextStyle(color: _soft, fontSize: 11 * s)),
            Text(value, style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 20 * s)),
          ]),
        );

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 8 * s),
      decoration: BoxDecoration(color: Brand.navyDark, border: Border(bottom: BorderSide(color: _line))),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                count('all', 'All', active.length, Colors.white),
                count('new', 'New', newCount, _amber),
                count('progress', 'Cooking', progress, const Color(0xFF7FB2FF)),
                count('special', 'Requests', special, const Color(0xFFFFD54F)),
                Padding(
                  padding: EdgeInsets.only(left: 4 * s),
                  child: Text('Ready $readyCount',
                      style: TextStyle(color: _ok, fontSize: 15 * s, fontWeight: FontWeight.w800)),
                ),
              ]),
            ),
          ),
          IconButton(
            tooltip: _soundOn ? 'Sound on for new orders (tap to turn off)' : 'Sound off (tap to turn on)',
            iconSize: 26 * s,
            onPressed: () async {
              await LocalStore.setMeta('kitchen_sound', !_soundOn);
              if (_soundOn) playAlert(); // also lets the browser play sound from now on
              setState(() {});
            },
            icon: Icon(_soundOn ? Icons.volume_up : Icons.volume_off, color: _soundOn ? _ok : _soft),
          ),
          if (avg != null) stat('Average time', mmss(avg)),
          stat('Time', clock),
        ],
      ),
    );
  }

  /// Identical plain items in one order are shown as one line ("2× Chicken Burger").
  /// Items with a special request, added later or removed always keep their own line.
  List<_Line> _groups(List<Map<String, dynamic>> items) {
    final out = <_Line>[];
    final byKey = <String, _Line>{};
    for (final i in items) {
      final notes = '${i['notes'] ?? ''}'.trim();
      final plain = notes.isEmpty && i['voided'] != true && i['added_later'] != true;
      final key = '${i['product_id'] ?? i['name']}|${i['name']}|${i['done'] == true}';
      if (plain && byKey.containsKey(key)) {
        byKey[key]!.items.add(i);
        continue;
      }
      final line = _Line([i], notes);
      out.add(line);
      if (plain) byKey[key] = line;
    }
    return out;
  }

  Future<void> _toggleLine(_Line line) async {
    final to = !line.done;
    for (final i in line.items) {
      if ((i['done'] == true) != to) await OrderRepo.setItemDone(i['id'] as String, to);
    }
    SyncService.instance.syncNow();
  }

  Widget _orderCard(Map<String, dynamic> o, double s) {
    final id = o['id'] as String;
    final lines = _groups(OrderRepo.itemsFor(id).where(Modules.forKitchen).toList());
    final live = lines.where((l) => !l.voided).toList();
    final started = o['status'] == 'in_progress';
    final since = parseTime(o['sent_at']) ?? parseTime(o['created_at']) ?? DateTime.now();
    final elapsed = DateTime.now().difference(since);
    final mins = elapsed.inMinutes;
    final late = mins >= 10;
    final head = mins < 5 ? _green : (mins < 10 ? _amber : _red);
    final headText = mins >= 5 && mins < 10 ? const Color(0xFF1A1300) : Colors.white;
    final isNew = !started && elapsed.inSeconds < 60;
    final doneCount = live.where((l) => l.done).length;

    final (typeLabel, typeColor) = switch (o['order_type']) {
      'eat_in' => (o['table_no'] != null ? 'TABLE ${o['table_no']}' : 'EAT IN', const Color(0xFF7FB2FF)),
      'delivery' => ('DELIVERY', const Color(0xFFFF9F43)),
      _ => ('TAKE AWAY', const Color(0xFFC39BFF)),
    };
    final customer = '${o['customer_name'] ?? ''}'.trim();
    // late orders flash their border once a second
    final borderColor = late ? (_ticks.isEven ? _red : const Color(0xFFFF7A88)) : (isNew ? _amber : _line);

    return Container(
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: late || isNew ? 4 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Builder(
            builder: (_) => GestureDetector(
              onLongPress: started ? () => _setStatus(id, 'new') : null,
              child: Container(
                color: head,
                padding: EdgeInsets.fromLTRB(14 * s, 10 * s, 14 * s, 10 * s),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Flexible(
                              child: Text('#${o['order_ref']}',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: headText, fontSize: 28 * s, fontWeight: FontWeight.w900)),
                            ),
                            if (isNew) ...[
                              SizedBox(width: 8 * s),
                              _Tag('NEW', Colors.white, _bg, size: 13 * s),
                            ],
                          ]),
                          SizedBox(height: 4 * s),
                          Wrap(spacing: 6 * s, runSpacing: 4 * s, children: [
                            _Tag(typeLabel, typeColor, const Color(0xFF0E1530), size: 13 * s),
                            if (customer.isNotEmpty)
                              Text(customer,
                                  style: TextStyle(color: headText, fontSize: 15 * s, fontWeight: FontWeight.w800)),
                          ]),
                        ],
                      ),
                    ),
                    Text(mmss(elapsed),
                        style: TextStyle(
                            color: headText,
                            fontSize: 30 * s,
                            fontWeight: FontWeight.w900,
                            fontFeatures: const [FontFeature.tabularFigures()])),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(12 * s, 10 * s, 12 * s, 4 * s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final l in lines) _lineRow(l, s)],
            ),
          ),
          Container(
            padding: EdgeInsets.fromLTRB(12 * s, 8 * s, 12 * s, 12 * s),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: _line))),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Text('$doneCount of ${live.length} done',
                      style: TextStyle(color: _soft, fontSize: 14 * s, fontWeight: FontWeight.w700)),
                  SizedBox(width: 10 * s),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: live.isEmpty ? 0 : doneCount / live.length,
                        minHeight: 6 * s,
                        backgroundColor: _line,
                        color: _ok,
                      ),
                    ),
                  ),
                ]),
                SizedBox(height: 10 * s),
                SizedBox(
                  height: 58 * s,
                  child: started
                      ? FilledButton.icon(
                          style: FilledButton.styleFrom(
                              backgroundColor: _ok,
                              foregroundColor: const Color(0xFF0E2A1B),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                          onPressed: () => _setStatus(id, 'ready'),
                          icon: Icon(Icons.check_circle, size: 26 * s),
                          label: Text('READY', style: TextStyle(fontSize: 22 * s, fontWeight: FontWeight.w900, letterSpacing: 1)),
                        )
                      : FilledButton.icon(
                          style: FilledButton.styleFrom(
                              backgroundColor: Brand.tint,
                              foregroundColor: _bg,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                          onPressed: () => _setStatus(id, 'in_progress'),
                          icon: Icon(Icons.local_fire_department, size: 26 * s),
                          label: Text('START', style: TextStyle(fontSize: 22 * s, fontWeight: FontWeight.w900, letterSpacing: 1)),
                        ),
                ),
                if (started)
                  Padding(
                    padding: EdgeInsets.only(top: 6 * s),
                    child: Text('Started by mistake? Hold the coloured top to send it back.',
                        textAlign: TextAlign.center, style: TextStyle(color: _soft, fontSize: 12 * s)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lineRow(_Line l, double s) {
    final color = l.voided ? _red : (l.done ? _soft : Colors.white);
    return Padding(
      padding: EdgeInsets.only(bottom: 10 * s),
      child: InkWell(
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(8),
        onTap: l.voided ? null : () => _toggleLine(l),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 2 * s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 30 * s,
                    height: 30 * s,
                    margin: EdgeInsets.only(top: 1 * s),
                    decoration: BoxDecoration(
                      color: l.done ? _ok : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: l.done ? _ok : Brand.line, width: 2),
                    ),
                    child: l.done ? Icon(Icons.check, size: 22 * s, color: const Color(0xFF0E2A1B)) : null,
                  ),
                  SizedBox(width: 10 * s),
                  Text('${_fmtQty(l.qty)}×',
                      style: TextStyle(
                          color: l.voided ? _red : (l.qty > 1 && !l.done ? _amber : color),
                          fontWeight: FontWeight.w900,
                          fontSize: 23 * s)),
                  SizedBox(width: 8 * s),
                  Expanded(
                    child: Text(l.name,
                        style: TextStyle(
                            color: color,
                            fontWeight: FontWeight.w800,
                            fontSize: 23 * s,
                            height: 1.15,
                            decoration: l.done || l.voided ? TextDecoration.lineThrough : null)),
                  ),
                  if (l.voided)
                    _Tag('REMOVED', _red, Colors.white, size: 13 * s)
                  else if (l.addedLater)
                    _Tag('ADDED', _amber, const Color(0xFF1A1300), size: 13 * s),
                ],
              ),
              if (l.notes.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(left: 40 * s, top: 6 * s),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 6 * s),
                    decoration: BoxDecoration(
                      color: l.done ? const Color(0xFF6B5A20) : const Color(0xFFFFD54F),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(children: [
                      Icon(Icons.priority_high, size: 20 * s, color: const Color(0xFF1A1300)),
                      SizedBox(width: 4 * s),
                      Expanded(
                        child: Text(l.notes.toUpperCase(),
                            style: TextStyle(
                                color: const Color(0xFF1A1300), fontSize: 17 * s, fontWeight: FontWeight.w900)),
                      ),
                    ]),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtQty(num q) => q == q.roundToDouble() ? '${q.round()}' : '$q';

  Widget _readyStrip(List<Map<String, dynamic>> ready, double s) {
    return Container(
      height: 96 * s,
      padding: EdgeInsets.symmetric(horizontal: 14 * s),
      decoration: const BoxDecoration(color: Color(0xFF0E3A2A), border: Border(top: BorderSide(color: _ok, width: 2))),
      child: Row(
        children: [
          SizedBox(
            width: 120 * s,
            child: Text('READY FOR COLLECTION',
                style: TextStyle(color: _ok, fontWeight: FontWeight.w900, fontSize: 13 * s, height: 1.2)),
          ),
          Expanded(
            child: ready.isEmpty
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: Text('None', style: TextStyle(color: _soft, fontSize: 16 * s)))
                : ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final o in ready)
                        Container(
                          margin: EdgeInsets.symmetric(vertical: 12 * s, horizontal: 6 * s),
                          padding: EdgeInsets.fromLTRB(16 * s, 0, 8 * s, 0),
                          decoration: BoxDecoration(
                            color: const Color(0xFF14533B),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: _ok, width: 2),
                          ),
                          child: Row(
                            children: [
                              Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('#${o['order_ref']}',
                                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 24 * s)),
                                  if ('${o['customer_name'] ?? ''}'.trim().isNotEmpty)
                                    Text('${o['customer_name']}',
                                        style: TextStyle(color: const Color(0xFFCDEFDD), fontWeight: FontWeight.w700, fontSize: 13 * s)),
                                ],
                              ),
                              SizedBox(width: 6 * s),
                              IconButton(
                                tooltip: 'Send back to the kitchen (marked ready by mistake)',
                                icon: Icon(Icons.undo, color: const Color(0xFFCDEFDD), size: 22 * s),
                                onPressed: () => _setStatus(o['id'] as String, 'in_progress'),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                    minimumSize: Size(0, 46 * s),
                                    backgroundColor: Brand.tint,
                                    foregroundColor: _bg),
                                onPressed: () => _setStatus(o['id'] as String, 'collected'),
                                child: Text('Collected', style: TextStyle(fontSize: 16 * s, fontWeight: FontWeight.w800)),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// One line on a kitchen ticket: one item, or several identical plain items shown as "N×".
class _Line {
  _Line(this.items, this.notes);
  final List<Map<String, dynamic>> items;
  final String notes;
  String get name => '${items.first['name']}';
  num get qty => items.fold<num>(0, (s, i) => s + (num.tryParse('${i['qty']}') ?? 1));
  bool get done => items.every((i) => i['done'] == true);
  bool get voided => items.first['voided'] == true;
  bool get addedLater => items.first['added_later'] == true;
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, this.bg, this.fg, {this.size = 11});
  final String text;
  final Color bg;
  final Color fg;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(left: 6),
        padding: EdgeInsets.symmetric(horizontal: size * 0.55, vertical: size * 0.18),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(5)),
        child: Text(text, style: TextStyle(color: fg, fontSize: size, fontWeight: FontWeight.w900, letterSpacing: 0.4)),
      );
}
