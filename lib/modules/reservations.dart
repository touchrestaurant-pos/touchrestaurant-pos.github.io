import 'package:flutter/material.dart';

import '../auth/auth_service.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'floor_plan.dart';
import 'modules.dart';

/// Reservations module: table bookings, kept on every till through the sync (works offline).
class Reservations {
  Reservations._();

  static const key = 'reservations';
  static bool get enabled => Modules.on(key);
  static int get minutes => Modules.value<int>('reservation_minutes', 90);

  static List<Map<String, dynamic>> forDay(DateTime day) {
    final list = LocalStore.rows('reservations').where((r) {
      final t = parseTime(r['at']);
      return t != null && t.year == day.year && t.month == day.month && t.day == day.day;
    }).toList()
      ..sort((a, b) => '${a['at']}'.compareTo('${b['at']}'));
    return list;
  }

  /// The next booking for a table in the coming [within] (still booked, not seated).
  static Map<String, dynamic>? nextFor(String table, {Duration within = const Duration(hours: 2)}) {
    if (!enabled) return null;
    final now = DateTime.now();
    Map<String, dynamic>? best;
    for (final r in LocalStore.rows('reservations')) {
      if (r['status'] != 'booked') continue;
      if ('${r['table_name'] ?? ''}'.trim().toLowerCase() != table.trim().toLowerCase()) continue;
      final t = parseTime(r['at']);
      if (t == null || t.isBefore(now.subtract(const Duration(minutes: 30))) || t.isAfter(now.add(within))) continue;
      if (best == null || '${r['at']}'.compareTo('${best['at']}') < 0) best = r;
    }
    return best;
  }

  static String hm(dynamic at) {
    final t = parseTime(at);
    return t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
}

/// The bookings screen: one day at a time, add, change, seat, cancel or mark a no-show.
class ReservationsScreen extends StatefulWidget {
  const ReservationsScreen({super.key});

  @override
  State<ReservationsScreen> createState() => _ReservationsScreenState();
}

class _ReservationsScreenState extends State<ReservationsScreen> {
  DateTime _day = DateTime.now();

  Future<void> _edit(Map<String, dynamic>? r) async {
    final name = TextEditingController(text: '${r?['name'] ?? ''}');
    final phone = TextEditingController(text: '${r?['phone'] ?? ''}');
    final notes = TextEditingController(text: '${r?['notes'] ?? ''}');
    var guests = n(r?['guests'] ?? 2).toInt();
    var at = parseTime(r?['at']) ?? DateTime(_day.year, _day.month, _day.day, 19);
    String? table = r?['table_name'] as String?;
    final tables = FloorPlan.tables().map((t) => t.name).toList();
    if (table != null && !tables.contains(table)) tables.add(table);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(r == null ? 'New booking' : 'Booking for ${r['name']}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: name, autofocus: r == null, decoration: const InputDecoration(labelText: 'Name *')),
                TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Cell')),
                const SizedBox(height: 8),
                Row(children: [
                  OutlinedButton(
                    onPressed: () async {
                      final d = await showDatePicker(context: ctx, initialDate: at, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 365)));
                      if (d != null) set(() => at = DateTime(d.year, d.month, d.day, at.hour, at.minute));
                    },
                    child: Text('${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () async {
                      final t = await showTimePicker(context: ctx, initialTime: TimeOfDay.fromDateTime(at));
                      if (t != null) set(() => at = DateTime(at.year, at.month, at.day, t.hour, t.minute));
                    },
                    child: Text(Reservations.hm(at.toIso8601String())),
                  ),
                ]),
                Row(children: [
                  const Text('Guests'),
                  IconButton(onPressed: guests > 1 ? () => set(() => guests--) : null, icon: const Icon(Icons.remove_circle_outline)),
                  Text('$guests', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  IconButton(onPressed: () => set(() => guests++), icon: const Icon(Icons.add_circle_outline)),
                ]),
                DropdownButtonFormField<String?>(
                  value: table,
                  decoration: const InputDecoration(labelText: 'Table'),
                  items: [
                    const DropdownMenuItem<String?>(value: null, child: Text('Not chosen yet')),
                    for (final t in tables) DropdownMenuItem<String?>(value: t, child: Text('Table $t')),
                  ],
                  onChanged: (v) => set(() => table = v),
                ),
                TextField(controller: notes, decoration: const InputDecoration(labelText: 'Notes (birthday, high chair, allergies...)')),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok != true || name.text.trim().isEmpty) return;
    // A table booked twice at overlapping times: warn, but allow (the manager knows best).
    final clash = table == null
        ? null
        : LocalStore.rows('reservations').where((x) {
            if (x['id'] == r?['id'] || x['status'] != 'booked' || x['table_name'] != table) return false;
            final t = parseTime(x['at']);
            return t != null && t.difference(at).inMinutes.abs() < Reservations.minutes;
          }).firstOrNull;
    if (clash != null && mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Table $table is already booked at ${Reservations.hm(clash['at'])}'),
          content: Text('${clash['name']} (${clash['guests']} guests). Book it anyway?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Book anyway')),
          ],
        ),
      );
      if (go != true) return;
    }
    final row = {
      'name': name.text.trim(),
      'phone': phone.text.trim().isEmpty ? null : phone.text.trim(),
      'guests': guests,
      'at': at.toUtc().toIso8601String(),
      'minutes': Reservations.minutes,
      'table_name': table,
      'notes': notes.text.trim().isEmpty ? null : notes.text.trim(),
    };
    if (r == null) {
      await LocalStore.insert('reservations', {
        'id': LocalStore.newId(),
        ...row,
        'status': 'booked',
        'created_by': AuthService.instance.currentUserId,
      });
    } else {
      await LocalStore.patch('reservations', r['id'], row);
    }
    SyncService.instance.syncNow();
    setState(() => _day = at);
  }

  Future<void> _status(Map<String, dynamic> r, String s) async {
    await LocalStore.patch('reservations', r['id'], {'status': s});
    SyncService.instance.syncNow();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SyncService.instance,
      builder: (context, _) {
        final list = Reservations.forDay(_day);
        final booked = list.where((r) => r['status'] == 'booked' || r['status'] == 'seated');
        final covers = booked.fold<int>(0, (s, r) => s + n(r['guests']).toInt());
        String label(DateTime d) {
          final today = DateTime.now();
          if (d.year == today.year && d.month == today.month && d.day == today.day) return 'Today';
          const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
          return '${names[d.weekday - 1]} ${d.day}/${d.month}';
        }

        return Scaffold(
          floatingActionButton: FloatingActionButton.extended(onPressed: () => _edit(null), icon: const Icon(Icons.add), label: const Text('Booking')),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              const Expanded(child: Text('Bookings', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Brand.navy))),
              IconButton(onPressed: () => setState(() => _day = _day.subtract(const Duration(days: 1))), icon: const Icon(Icons.chevron_left)),
              TextButton(
                onPressed: () async {
                  final d = await showDatePicker(context: context, initialDate: _day, firstDate: DateTime(2024), lastDate: DateTime.now().add(const Duration(days: 365)));
                  if (d != null) setState(() => _day = d);
                },
                child: Text(label(_day), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ),
              IconButton(onPressed: () => setState(() => _day = _day.add(const Duration(days: 1))), icon: const Icon(Icons.chevron_right)),
            ]),
            Text('${booked.length} booking${booked.length == 1 ? '' : 's'} · $covers guests', style: const TextStyle(color: Brand.muted)),
            const SizedBox(height: 8),
            if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Text('No bookings for this day.')),
            for (final r in list)
              Card(
                child: ListTile(
                  onTap: () => _edit(r),
                  leading: CircleAvatar(
                    backgroundColor: switch ('${r['status']}') {
                      'seated' => Brand.green,
                      'cancelled' || 'no_show' => Brand.muted,
                      _ => Brand.navy,
                    },
                    child: Text(Reservations.hm(r['at']), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800)),
                  ),
                  title: Text('${r['name']} · ${r['guests']} guests${r['table_name'] != null ? ' · table ${r['table_name']}' : ''}'),
                  subtitle: Text([
                    if ('${r['phone'] ?? ''}'.isNotEmpty) '${r['phone']}',
                    if ('${r['notes'] ?? ''}'.isNotEmpty) '${r['notes']}',
                    switch ('${r['status']}') { 'seated' => 'Seated', 'cancelled' => 'Cancelled', 'no_show' => 'Did not come', _ => 'Booked' },
                  ].join(' · ')),
                  trailing: r['status'] != 'booked'
                      ? null
                      : Wrap(spacing: 4, children: [
                          FilledButton.tonal(onPressed: () => _status(r, 'seated'), child: const Text('Seated')),
                          PopupMenuButton<String>(
                            onSelected: (s) => _status(r, s),
                            itemBuilder: (_) => const [
                              PopupMenuItem(value: 'no_show', child: Text('Did not come')),
                              PopupMenuItem(value: 'cancelled', child: Text('Cancelled')),
                            ],
                          ),
                        ]),
                ),
              ),
          ]),
        );
      },
    );
  }
}
