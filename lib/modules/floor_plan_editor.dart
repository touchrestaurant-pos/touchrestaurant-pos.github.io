import 'package:flutter/material.dart';

import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'floor_plan.dart';
import 'floor_plan_view.dart';
import 'modules.dart';

/// Settings > Floor plan: switch the module on, draw the tables (drag them into place), set
/// seats, shape, area and usual waiter, and the table options. Saved on this till first and sent
/// with the sync, so it works without internet.
class FloorPlanEditor extends StatefulWidget {
  const FloorPlanEditor({super.key});

  @override
  State<FloorPlanEditor> createState() => _FloorPlanEditorState();
}

class _FloorPlanEditorState extends State<FloorPlanEditor> {
  late List<FloorTable> _tables;
  final Set<String> _removed = {};
  String? _sel;
  String _area = 'Main';
  bool _dirty = false;
  String? _msg;
  bool _err = false;
  final _name = TextEditingController();
  final _warn = TextEditingController(text: '${FloorPlan.warnMinutes}');

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _tables = FloorPlan.tables().map((t) => FloorTable(
          id: t.id, name: t.name, area: t.area, seats: t.seats, shape: t.shape,
          x: t.x, y: t.y, w: t.w, h: t.h, waiterId: t.waiterId, saved: t.saved,
        )).toList();
    final areas = FloorPlan.areas(_tables);
    _area = areas.isEmpty ? 'Main' : areas.first;
    _removed.clear();
    _dirty = false;
    _sel = null;
  }

  @override
  void dispose() {
    _name.dispose();
    _warn.dispose();
    super.dispose();
  }

  FloorTable? get _selected => _sel == null ? null : _tables.where((t) => t.id == _sel).firstOrNull;

  void _change(VoidCallback f) => setState(() {
        f();
        _dirty = true;
      });

  String _nextName() {
    var i = 1;
    final names = {for (final t in _tables) t.name.trim().toLowerCase()};
    while (names.contains('$i')) {
      i++;
    }
    return '$i';
  }

  void _add({String shape = 'square'}) {
    final inArea = _tables.where((t) => t.area == _area).toList();
    final i = inArea.length;
    final t = FloorTable(
      id: 'new-${DateTime.now().microsecondsSinceEpoch}',
      name: _nextName(),
      area: _area,
      shape: shape,
      seats: shape == 'bar' ? 1 : 4,
      x: 30.0 + (i % 6) * 150,
      y: 30.0 + (i ~/ 6) * 140,
      w: shape == 'rect' ? 160 : (shape == 'bar' ? 60 : 90),
      h: shape == 'bar' ? 60 : 90,
      saved: false,
    );
    _change(() {
      _tables.add(t);
      _sel = t.id;
      _name.text = t.name;
    });
  }

  void _remove(FloorTable t) => _change(() {
        _tables.remove(t);
        if (t.saved) _removed.add(t.id);
        _sel = null;
      });

  Future<void> _addArea() async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New area'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'e.g. Patio, Bar, Upstairs')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    setState(() => _area = name);
    _add();
  }

  Future<void> _save() async {
    final names = <String>{};
    for (final t in _tables) {
      final k = t.name.trim().toLowerCase();
      if (k.isEmpty) return _say('Every table needs a name or number.', error: true);
      if (k.contains('+')) return _say('A table name cannot contain "+" (used for joined tables).', error: true);
      if (!names.add(k)) return _say('Two tables are called "${t.name}". Give each table its own name.', error: true);
    }
    final savedRows = {for (final r in LocalStore.rows('floor_tables')) '${r['id']}': r};
    var order = 0;
    for (final t in _tables) {
      order++;
      final row = {...t.toRow(), 'sort_order': order, 'active': true};
      if (t.saved && savedRows.containsKey(t.id)) {
        final old = savedRows[t.id]!;
        final changes = <String, dynamic>{};
        row.forEach((k, v) {
          final o = old[k];
          final same = v is num && o != null ? (n(o) - v).abs() < 0.5 : '${o ?? ''}' == '${v ?? ''}';
          if (!same) changes[k] = v;
        });
        if (changes.isNotEmpty) await LocalStore.patch('floor_tables', t.id, changes);
      } else {
        await LocalStore.insert('floor_tables', {'id': LocalStore.newId(), ...row});
      }
    }
    for (final id in _removed) {
      await LocalStore.patch('floor_tables', id, {'active': false});
    }
    SyncService.instance.syncNow();
    setState(_load);
    _say('Floor plan saved. Every till shows it within a minute.');
  }

  void _say(String m, {bool error = false}) => setState(() {
        _msg = m;
        _err = error;
      });

  @override
  Widget build(BuildContext context) {
    final areas = FloorPlan.areas(_tables);
    if (!areas.contains(_area)) areas.add(_area);
    final shown = _tables.where((t) => t.area == _area).toList();
    final sel = _selected;
    final staff = LocalStore.rows('staff_profiles').where((p) => p['active'] != false && p['role'] != 'kitchen').toList()
      ..sort((a, b) => '${a['full_name']}'.compareTo('${b['full_name']}'));
    return ListView(padding: const EdgeInsets.fromLTRB(24, 16, 24, 24), children: [
      Card(
        child: SwitchListTile(
          value: FloorPlan.enabled,
          onChanged: Modules.licensed(FloorPlan.key) && Modules.available ? (v) => Modules.set({FloorPlan.key: v}).then((_) => setState(() {})) : null,
          title: const Text('Floor plan and table management', style: TextStyle(fontWeight: FontWeight.w800)),
          subtitle: Text(Modules.licensed(FloorPlan.key)
              ? 'The Tables view on the till shows this plan: guests, waiter, bill value, time at the table and status for every table. '
                  'Staff can transfer and join tables, combine bills and split a bill or move items between bills. Works offline.'
              : 'Not included in this store\'s licence. Ask your RestoPOS supplier to add it.'),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Table options', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: FloorPlan.askGuests,
              onChanged: (v) => Modules.set({'floor_ask_guests': v}).then((_) => setState(() {})),
              title: const Text('Ask how many guests when a table is opened'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: FloorPlan.showValue,
              onChanged: (v) => Modules.set({'floor_show_value': v}).then((_) => setState(() {})),
              title: const Text('Show the bill value on each table'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: FloorPlan.ownTablesOnly,
              onChanged: (v) => Modules.set({'floor_own_tables': v}).then((_) => setState(() {})),
              title: const Text('Waiters see only their own busy tables'),
              subtitle: const Text('Supervisors and admins always see every table.'),
            ),
            Row(children: [
              SizedBox(
                width: 220,
                child: TextField(
                  controller: _warn,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Warn after this many minutes', isDense: true, suffixText: 'min'),
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: () {
                  final m = int.tryParse(_warn.text.trim());
                  if (m == null || m < 5 || m > 720) return _say('Minutes must be between 5 and 720.', error: true);
                  Modules.set({'floor_warn_minutes': m});
                  _say('Saved.');
                },
                child: const Text('Save'),
              ),
            ]),
            const Text('A table open longer than this gets a red border and an alarm clock.', style: TextStyle(color: Brand.muted, fontSize: 12)),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Expanded(child: Text('Draw your floor', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
              if (_dirty) TextButton(onPressed: () => setState(_load), child: const Text('Undo changes')),
              FilledButton.icon(onPressed: _dirty ? _save : null, icon: const Icon(Icons.save), label: const Text('Save floor plan')),
            ]),
            const Text('Drag tables into place. Tap a table to change its number, seats, shape or usual waiter.',
                style: TextStyle(color: Brand.muted)),
            if (_msg != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_msg!, style: TextStyle(color: _err ? Brand.red : Brand.green, fontWeight: FontWeight.w700)),
              ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              for (final a in areas)
                ChoiceChip(label: Text(a), selected: a == _area, onSelected: (_) => setState(() {
                      _area = a;
                      _sel = null;
                    })),
              ActionChip(avatar: const Icon(Icons.add, size: 16), label: const Text('Area'), onPressed: _addArea),
              const SizedBox(width: 12),
              OutlinedButton.icon(onPressed: () => _add(), icon: const Icon(Icons.crop_square), label: const Text('Square table')),
              OutlinedButton.icon(onPressed: () => _add(shape: 'round'), icon: const Icon(Icons.circle_outlined), label: const Text('Round table')),
              OutlinedButton.icon(onPressed: () => _add(shape: 'rect'), icon: const Icon(Icons.rectangle_outlined), label: const Text('Long table')),
              OutlinedButton.icon(onPressed: () => _add(shape: 'bar'), icon: const Icon(Icons.chair_alt_outlined), label: const Text('Bar seat')),
            ]),
            const SizedBox(height: 10),
            Container(
              height: 520,
              decoration: BoxDecoration(
                color: const Color(0xFFF6F8FC),
                border: Border.all(color: Brand.border),
                borderRadius: BorderRadius.circular(12),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SingleChildScrollView(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: 1100,
                      height: 900,
                      child: Stack(children: [
                        for (final t in shown)
                          Positioned(
                            left: t.x,
                            top: t.y,
                            width: t.w,
                            height: t.h,
                            child: GestureDetector(
                              onPanUpdate: (d) => _change(() {
                                t.x = (t.x + d.delta.dx).clamp(0, 1100 - t.w).toDouble();
                                t.y = (t.y + d.delta.dy).clamp(0, 900 - t.h).toDouble();
                              }),
                              onPanEnd: (_) => _change(() {
                                t.x = (t.x / 10).round() * 10.0;
                                t.y = (t.y / 10).round() * 10.0;
                              }),
                              child: TableTile(
                                status: TableStatus(t, const []),
                                selected: t.id == _sel,
                                onTap: () => setState(() {
                                  _sel = t.id;
                                  _name.text = t.name;
                                }),
                              ),
                            ),
                          ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
            if (sel != null) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: _name,
                    decoration: const InputDecoration(labelText: 'Table name / number', isDense: true),
                    onChanged: (v) => _change(() => sel.name = v.trim()),
                  ),
                ),
                DropdownButton<int>(
                  value: sel.seats.clamp(0, 30),
                  items: [for (var i = 0; i <= 30; i++) DropdownMenuItem(value: i, child: Text('$i seats'))],
                  onChanged: (v) => _change(() => sel.seats = v ?? sel.seats),
                ),
                DropdownButton<String>(
                  value: sel.shape,
                  items: const [
                    DropdownMenuItem(value: 'square', child: Text('Square')),
                    DropdownMenuItem(value: 'round', child: Text('Round')),
                    DropdownMenuItem(value: 'rect', child: Text('Long')),
                    DropdownMenuItem(value: 'bar', child: Text('Bar seat')),
                  ],
                  onChanged: (v) => _change(() => sel.shape = v ?? sel.shape),
                ),
                DropdownButton<String>(
                  value: areas.contains(sel.area) ? sel.area : areas.first,
                  items: [for (final a in areas) DropdownMenuItem(value: a, child: Text(a))],
                  onChanged: (v) => _change(() => sel.area = v ?? sel.area),
                ),
                DropdownButton<String?>(
                  value: staff.any((p) => p['id'] == sel.waiterId) ? sel.waiterId : null,
                  hint: const Text('Usual waiter'),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('No usual waiter')),
                    for (final p in staff) DropdownMenuItem<String?>(value: p['id'] as String, child: Text('${p['full_name']}')),
                  ],
                  onChanged: (v) => _change(() => sel.waiterId = v),
                ),
                SizedBox(
                  width: 200,
                  child: Row(children: [
                    const Text('Size'),
                    Expanded(
                      child: Slider(
                        min: 50,
                        max: 260,
                        value: sel.w.clamp(50, 260).toDouble(),
                        onChanged: (v) => _change(() {
                          final ratio = sel.h / sel.w;
                          sel.w = v;
                          sel.h = (v * ratio).clamp(50, 260).toDouble();
                        }),
                      ),
                    ),
                  ]),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Brand.red),
                  onPressed: () => _remove(sel),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Remove table'),
                ),
              ]),
            ],
          ]),
        ),
      ),
    ]);
  }
}
