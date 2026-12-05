import 'dart:async';

import 'package:flutter/material.dart';

import '../auth/auth_service.dart';
import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'modules.dart';

/// Staff hours module: clock in and out, worked from this till's own copy of the data so it works
/// offline. Shifts are sent to the database with the normal sync.
class StaffClock {
  StaffClock._();

  static bool get enabled => Modules.on(Modules.staffHours);

  /// The open shift (clocked in, not out yet) for a staff member, if any.
  static Map<String, dynamic>? openShift(String? staffId) {
    if (staffId == null) return null;
    final open = LocalStore.rows('staff_shifts')
        .where((s) => s['staff_id'] == staffId && s['clock_out'] == null)
        .toList()
      ..sort((a, b) => '${b['clock_in']}'.compareTo('${a['clock_in']}'));
    return open.isEmpty ? null : open.first;
  }

  /// Asks the database (briefly) for this person's open shift, in case they clocked in on another
  /// till, and keeps it on this till. With no connection, this till's copy is used.
  static Future<Map<String, dynamic>?> refreshOpen(String staffId) async {
    try {
      final since = DateTime.now().subtract(const Duration(days: 3)).toUtc().toIso8601String();
      final res = await AppDb.timed(
          AppDb.from('staff_shifts').select().eq('staff_id', staffId).gte('clock_in', since), seconds: 3);
      final server = (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final mine = {for (final r in server) r['id']: r};
      final rest = LocalStore.rows('staff_shifts').where((r) => r['staff_id'] != staffId || !mine.containsKey(r['id']));
      await LocalStore.setRows('staff_shifts', SyncService.withPending('staff_shifts', [...rest, ...mine.values]));
    } catch (_) {
      // offline: this till's copy will do
    }
    return openShift(staffId);
  }

  static Future<void> clockIn(String staffId) async {
    if (openShift(staffId) != null) return;
    await LocalStore.insert('staff_shifts', {
      'id': LocalStore.newId(),
      'staff_id': staffId,
      'clock_in': DateTime.now().toUtc().toIso8601String(),
      'clock_out': null,
      'created_by': AuthService.instance.currentUserId,
    });
    SyncService.instance.syncNow();
  }

  static Future<void> clockOut(Map<String, dynamic> shift) async {
    await LocalStore.patch('staff_shifts', shift['id'], {'clock_out': DateTime.now().toUtc().toIso8601String()});
    SyncService.instance.syncNow();
  }

  static String length(Duration d) {
    final m = d.inMinutes < 0 ? 0 : d.inMinutes;
    return m < 60 ? '$m min' : '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
  }

  static String hhmm(DateTime? t) =>
      t == null ? '--:--' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  /// Asks, then clocks the signed-in person in or out. Returns true when something changed.
  /// [onlyIn]: the sign-in prompt, which only asks when the person is not on shift yet.
  static Future<bool> toggle(BuildContext context, {bool onlyIn = false}) async {
    final me = AuthService.instance.currentUserId;
    if (me == null) return false;
    final open = await refreshOpen(me);
    if (onlyIn && open != null) return false;
    if (!context.mounted) return false;
    final since = parseTime(open?['clock_in']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(open == null ? 'Clock in now?' : 'Clock out now?'),
        content: Text(open == null
            ? '${AuthService.instance.fullName}, your shift starts at ${hhmm(DateTime.now())}.'
            : 'You clocked in at ${hhmm(since)} (${length(DateTime.now().difference(since ?? DateTime.now()))} ago).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(open == null ? 'Clock in' : 'Clock out')),
        ],
      ),
    );
    if (ok != true) return false;
    if (open == null) {
      await clockIn(me);
    } else {
      await clockOut(open);
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(open == null ? 'Clocked in at ${hhmm(DateTime.now())}' : 'Clocked out at ${hhmm(DateTime.now())}')));
    }
    return true;
  }
}

/// The small "On shift / Clock in" button in the top bar.
class ClockChip extends StatefulWidget {
  const ClockChip({super.key});

  @override
  State<ClockChip> createState() => _ClockChipState();
}

class _ClockChipState extends State<ClockChip> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Keep "On shift 2h 05m" counting up.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final open = StaffClock.openShift(AuthService.instance.currentUserId);
    final since = parseTime(open?['clock_in']);
    final label = open == null ? 'Clock in' : 'On shift ${StaffClock.length(DateTime.now().difference(since!))}';
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: ActionChip(
        avatar: Icon(open == null ? Icons.login : Icons.timer_outlined,
            size: 18, color: open == null ? Brand.navy : Brand.green),
        label: Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: open == null ? Brand.navy : Brand.green)),
        tooltip: open == null ? 'Start your shift' : 'Clocked in at ${StaffClock.hhmm(since)}. Tap to clock out.',
        onPressed: () async {
          if (await StaffClock.toggle(context)) setState(() {});
        },
      ),
    );
  }
}

/// Staff > Hours and wages: hours per person for a date range, pay per hour, shift corrections and
/// a button that books the wages as an expense.
class StaffHoursView extends StatefulWidget {
  const StaffHoursView({super.key});

  @override
  State<StaffHoursView> createState() => _StaffHoursViewState();
}

class _StaffHoursViewState extends State<StaffHoursView> {
  late DateTime _from = _monday(DateTime.now());
  DateTime _to = _day(DateTime.now());
  List<Map<String, dynamic>> _shifts = [];
  bool _loading = false;
  bool _localOnly = false;
  final Set<String> _open = {};

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
  static DateTime _monday(DateTime d) => _day(d).subtract(Duration(days: d.weekday - 1));
  static String _d(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool _inRange(Map<String, dynamic> s) {
    final t = parseTime(s['clock_in']);
    return t != null && !t.isBefore(_from) && t.isBefore(_to.add(const Duration(days: 1)));
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    await _loadRates();
    List<Map<String, dynamic>> rows;
    try {
      final res = await AppDb.timed(AppDb.from('staff_shifts')
          .select()
          .gte('clock_in', _from.toUtc().toIso8601String())
          .lt('clock_in', _to.add(const Duration(days: 1)).toUtc().toIso8601String())
          .order('clock_in'), seconds: 6);
      rows = (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      _localOnly = false;
    } catch (_) {
      // No connection to the database: show what this till has (open shifts and the last 3 days).
      rows = LocalStore.rows('staff_shifts');
      _localOnly = true;
    }
    // Shifts made on this till that have not been sent yet, and edits waiting to be sent.
    rows = SyncService.withPending('staff_shifts', rows).where(_inRange).toList()
      ..sort((a, b) => '${a['clock_in']}'.compareTo('${b['clock_in']}'));
    if (!mounted) return;
    setState(() {
      _shifts = rows;
      _loading = false;
    });
  }

  double _hours(Map<String, dynamic> s) {
    final a = parseTime(s['clock_in']);
    final b = parseTime(s['clock_out']) ?? DateTime.now();
    if (a == null) return 0;
    final h = b.difference(a).inMinutes / 60;
    return h < 0 ? 0 : h;
  }

  String _h(double h) => '${h.floor()}h ${((h - h.floor()) * 60).round().toString().padLeft(2, '0')}m';

  Map<String, dynamic>? _staff(String id) => LocalStore.row('staff_profiles', id);

  /// Pay per hour (admin only), from the staff_pay table, kept on this till for offline use.
  double? _rate(String id) {
    final r = LocalStore.row('staff_pay', id)?['hourly_rate'];
    return r == null ? null : n(r).toDouble();
  }

  Future<void> _loadRates() async {
    try {
      final res = await AppDb.timed(AppDb.from('staff_pay').select());
      final rows = (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      await LocalStore.setRows('staff_pay', SyncService.withPending('staff_pay', rows));
    } catch (_) {
      // offline: the rates saved on this till are used
    }
  }

  Future<void> _setRate(Map<String, dynamic> s) async {
    final c = TextEditingController(text: _rate('${s['id']}')?.toStringAsFixed(2) ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Pay per hour for ${s['full_name']}'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(prefixText: 'R ', labelText: 'Rand per hour'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
    if (v == null) return;
    final rate = double.tryParse(v.replaceAll(',', '.').trim());
    final fields = {'hourly_rate': rate == null ? null : round2(rate)};
    // Saved offline-first: a new row is added if there is none, then the rate is always set.
    await LocalStore.insert('staff_pay', {'id': s['id'], ...fields});
    await LocalStore.sendPatch('staff_pay', s['id'], fields);
    SyncService.instance.syncNow();
    if (mounted) setState(() {});
  }

  Future<DateTime?> _pickTime(DateTime start, String help) async {
    final d = await showDatePicker(
        context: context,
        initialDate: start,
        firstDate: DateTime(start.year - 1),
        lastDate: DateTime.now().add(const Duration(days: 1)),
        helpText: '$help: date');
    if (d == null || !mounted) return null;
    final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(start),
        helpText: '$help: time',
        builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: w!));
    if (t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  /// Add a forgotten shift, or correct one.
  Future<void> _editShift({Map<String, dynamic>? shift, String? staffId}) async {
    final staffList = LocalStore.rows('staff_profiles').where((s) => s['active'] != false).toList()
      ..sort((a, b) => '${a['full_name']}'.compareTo('${b['full_name']}'));
    String? who = shift?['staff_id'] as String? ?? staffId ?? (staffList.isEmpty ? null : staffList.first['id'] as String);
    final today = _day(DateTime.now());
    final day = _to.isBefore(today) ? _to : today.subtract(const Duration(days: 1));
    DateTime inAt = parseTime(shift?['clock_in']) ?? DateTime(day.year, day.month, day.day, 8);
    DateTime? outAt = shift == null ? inAt.add(const Duration(hours: 8)) : parseTime(shift['clock_out']);
    final note = TextEditingController(text: '${shift?['note'] ?? ''}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final future = DateTime.now().add(const Duration(minutes: 5));
        final bad = (outAt != null && outAt!.isBefore(inAt)) || inAt.isAfter(future) || (outAt?.isAfter(future) ?? false);
        return AlertDialog(
          title: Text(shift == null ? 'Add a shift' : 'Correct this shift'),
          content: SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              DropdownButtonFormField<String>(
                value: who,
                decoration: const InputDecoration(labelText: 'Staff member'),
                items: [
                  for (final s in staffList) DropdownMenuItem(value: s['id'] as String, child: Text('${s['full_name']}')),
                  if (who != null && staffList.every((s) => s['id'] != who))
                    DropdownMenuItem(value: who, child: Text('${_staff(who!)?['full_name'] ?? 'Former staff'}')),
                ],
                onChanged: shift == null ? (v) => setD(() => who = v) : null,
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.login),
                title: Text('In  ${_d(inAt)} ${StaffClock.hhmm(inAt)}'),
                trailing: const Icon(Icons.edit),
                onTap: () async {
                  final t = await _pickTime(inAt, 'Clock in');
                  if (t != null) setD(() => inAt = t);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.logout),
                title: Text(outAt == null ? 'Out  still on shift' : 'Out  ${_d(outAt!)} ${StaffClock.hhmm(outAt)}'),
                trailing: const Icon(Icons.edit),
                onTap: () async {
                  final t = await _pickTime(outAt ?? DateTime.now(), 'Clock out');
                  if (t != null) setD(() => outAt = t);
                },
              ),
              if (outAt != null && shift != null && shift['clock_out'] == null)
                TextButton(onPressed: () => setD(() => outAt = null), child: const Text('Leave on shift')),
              TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (optional)')),
              if (bad)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Clock out must be after clock in, and neither can be in the future.',
                      style: TextStyle(color: Brand.red)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: bad || who == null ? null : () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        );
      }),
    );
    if (ok != true || who == null) return;
    final fields = {
      'clock_in': inAt.toUtc().toIso8601String(),
      'clock_out': outAt?.toUtc().toIso8601String(),
      'note': note.text.trim().isEmpty ? null : note.text.trim(),
    };
    if (shift == null) {
      await LocalStore.insert('staff_shifts', {
        'id': LocalStore.newId(),
        'staff_id': who,
        ...fields,
        'created_by': AuthService.instance.currentUserId,
      });
    } else {
      await LocalStore.patch('staff_shifts', shift['id'], fields);
    }
    SyncService.instance.syncNow();
    await _load();
  }

  Future<void> _deleteShift(Map<String, dynamic> s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this shift?'),
        content: Text('${_staff('${s['staff_id']}')?['full_name'] ?? ''}, '
            '${_d(parseTime(s['clock_in'])!)} ${StaffClock.hhmm(parseTime(s['clock_in']))} to '
            '${StaffClock.hhmm(parseTime(s['clock_out']))}. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Brand.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await LocalStore.delete('staff_shifts', s['id']);
    SyncService.instance.syncNow();
    await _load();
  }

  Future<void> _bookWages(Map<String, List<Map<String, dynamic>>> byStaff) async {
    final lines = <String, double>{};
    final noRate = <String>[];
    for (final e in byStaff.entries) {
      final s = _staff(e.key);
      final name = '${s?['full_name'] ?? 'Former staff'}';
      final rate = _rate(e.key);
      final hrs = e.value.where((x) => x['clock_out'] != null).fold<double>(0, (a, x) => a + _hours(x));
      if (hrs <= 0) continue; // only open shifts so far
      if (rate == null || rate <= 0) {
        noRate.add(name);
      } else {
        lines[name] = round2(hrs * rate);
      }
    }
    final total = round2(lines.values.fold<double>(0, (a, b) => a + b));
    if (total <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('There are no paid hours to book. Set each person\'s pay per hour first.')));
      return;
    }
    var paidFrom = 'bank';
    final desc = TextEditingController(text: 'Wages ${_d(_from)} to ${_d(_to)} (clock-in hours)');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text('Book ${money(total)} wages as an expense?'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final e in lines.entries)
                Row(children: [Expanded(child: Text(e.key)), Text(money(e.value))]),
              if (noRate.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Not included (no pay per hour set): ${noRate.join(', ')}.',
                      style: const TextStyle(color: Brand.red)),
                ),
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Shifts still open are not included.', style: TextStyle(color: Brand.muted, fontSize: 12)),
              ),
              const SizedBox(height: 10),
              TextField(controller: desc, decoration: const InputDecoration(labelText: 'Description')),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: paidFrom,
                decoration: const InputDecoration(labelText: 'Paid from'),
                items: const [
                  DropdownMenuItem(value: 'bank', child: Text('Bank')),
                  DropdownMenuItem(value: 'cash', child: Text('Cash')),
                ],
                onChanged: (v) => setD(() => paidFrom = v ?? 'bank'),
              ),
              const SizedBox(height: 6),
              Text('Dated ${_d(_to)}. It shows under Finance > Expenses as Wages.',
                  style: const TextStyle(color: Brand.muted, fontSize: 12)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Book wages')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    // The same wages booked before (same dates)? Ask first, so they are not paid twice.
    try {
      final had = (await AppDb.timed(AppDb.from('expenses')
              .select('id,amount,spent_on')
              .eq('category', 'Wages')
              .eq('description', desc.text.trim()))) as List;
      if (had.isNotEmpty && mounted) {
        final again = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Already booked?'),
            content: Text('An expense "${desc.text.trim()}" of ${money(n((had.first as Map)['amount']))} is already in Finance. Book it again?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Book again')),
            ],
          ),
        );
        if (again != true) return;
      }
    } catch (_) {
      // checked again by the insert below, which needs the connection anyway
    }
    if (!mounted) return;
    try {
      await AppDb.from('expenses').insert({
        'category': 'Wages',
        'description': desc.text.trim().isEmpty ? null : desc.text.trim(),
        'amount': total,
        'vat_amount': 0,
        'paid_from': paidFrom,
        'spent_on': _d(_to),
      });
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('${money(total)} wages booked under Finance > Expenses.')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            backgroundColor: Brand.red,
            content: Text('Could not book the wages. Check the connection to the database and try again. ($e)')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final byStaff = <String, List<Map<String, dynamic>>>{};
    for (final s in _shifts) {
      byStaff.putIfAbsent('${s['staff_id']}', () => []).add(s);
    }
    final ids = byStaff.keys.toList()
      ..sort((a, b) => '${_staff(a)?['full_name']}'.compareTo('${_staff(b)?['full_name']}'));
    var totalHours = 0.0, totalWages = 0.0;
    for (final id in ids) {
      final h = byStaff[id]!.fold<double>(0, (a, x) => a + _hours(x));
      totalHours += h;
      final rate = _rate(id) ?? 0;
      // Wages count finished shifts only, the same as "Book wages" does.
      totalWages += byStaff[id]!.where((x) => x['clock_out'] != null).fold<double>(0, (a, x) => a + _hours(x)) * rate;
    }
    final today = _day(DateTime.now());
    Widget preset(String l, DateTime f, DateTime t) => ActionChip(
        label: Text(l),
        onPressed: () {
          setState(() {
            _from = f;
            _to = t;
          });
          _load();
        });
    Future<void> pick(bool isFrom) async {
      final p = await showDatePicker(
          context: context,
          firstDate: DateTime(today.year - 3),
          lastDate: today,
          initialDate: isFrom ? _from : _to,
          helpText: isFrom ? 'From date' : 'To date');
      if (p == null) return;
      setState(() {
        if (isFrom) {
          _from = p;
          if (_to.isBefore(p)) _to = p;
        } else {
          _to = p;
          if (p.isBefore(_from)) _from = p;
        }
      });
      _load();
    }

    final staffWithoutShifts = LocalStore.rows('staff_profiles')
        .where((s) => s['active'] != false && !byStaff.containsKey(s['id']))
        .toList()
      ..sort((a, b) => '${a['full_name']}'.compareTo('${b['full_name']}'));

    return ListView(padding: const EdgeInsets.all(24), children: [
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        OutlinedButton.icon(
            onPressed: () => pick(true), icon: const Icon(Icons.calendar_today, size: 16), label: Text('From  ${_d(_from)}')),
        OutlinedButton.icon(
            onPressed: () => pick(false), icon: const Icon(Icons.calendar_today, size: 16), label: Text('To  ${_d(_to)}')),
        preset('This week', _monday(today), today),
        preset('Last week', _monday(today).subtract(const Duration(days: 7)), _monday(today).subtract(const Duration(days: 1))),
        preset('This month', DateTime(today.year, today.month, 1), today),
        preset('Last month', DateTime(today.year, today.month - 1, 1), DateTime(today.year, today.month, 0)),
      ]),
      const SizedBox(height: 14),
      Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _Stat('Hours', _h(totalHours)),
        _Stat('Wages', money(round2(totalWages))),
        _Stat('Shifts', '${_shifts.length}'),
        FilledButton.icon(
            // Not from this till's partial copy: the full dates come from the database.
            onPressed: _shifts.isEmpty || _localOnly ? null : () => _bookWages(byStaff),
            icon: const Icon(Icons.request_quote_outlined),
            label: const Text('Book wages as an expense')),
        OutlinedButton.icon(
            onPressed: () => _editShift(), icon: const Icon(Icons.add), label: const Text('Add a forgotten shift')),
      ]),
      if (_loading) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
      if (_localOnly)
        const Padding(
          padding: EdgeInsets.only(top: 10),
          child: Text('No connection to the database: showing only the shifts on this till (the last 3 days).',
              style: TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
        ),
      const SizedBox(height: 14),
      Card(
        clipBehavior: Clip.antiAlias,
        child: Column(children: [
          if (ids.isEmpty)
            const Padding(padding: EdgeInsets.all(24), child: Text('No shifts in these dates.')),
          for (final id in ids) ...[
            Builder(builder: (_) {
              final s = _staff(id);
              final list = byStaff[id]!;
              final hrs = list.fold<double>(0, (a, x) => a + _hours(x));
              final rate = _rate(id);
              final onShift = list.any((x) => x['clock_out'] == null);
              return ListTile(
                onTap: () => setState(() => _open.contains(id) ? _open.remove(id) : _open.add(id)),
                leading: Icon(_open.contains(id) ? Icons.expand_less : Icons.expand_more),
                title: Text('${s?['full_name'] ?? 'Former staff'}', style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('${list.length} shift${list.length == 1 ? '' : 's'} · ${_h(hrs)}'
                    '${onShift ? ' · on shift now' : ''}'),
                trailing: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 12, children: [
                  if (s != null)
                    TextButton(
                        onPressed: () => _setRate(s),
                        child: Text(rate == null ? 'Set pay per hour' : '${money(rate)}/h')),
                  Text(rate == null ? '-' : money(round2(hrs * rate)),
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                ]),
              );
            }),
            if (_open.contains(id))
              for (final sh in byStaff[id]!)
                Padding(
                  padding: const EdgeInsets.only(left: 56, right: 16),
                  child: Row(children: [
                    Expanded(
                      child: Text(
                          '${_d(parseTime(sh['clock_in'])!)}  ${StaffClock.hhmm(parseTime(sh['clock_in']))} to '
                          '${sh['clock_out'] == null ? 'now' : StaffClock.hhmm(parseTime(sh['clock_out']))}'
                          '  ·  ${_h(_hours(sh))}${'${sh['note'] ?? ''}'.isEmpty ? '' : '  ·  ${sh['note']}'}',
                          style: TextStyle(color: sh['clock_out'] == null ? Brand.green : null)),
                    ),
                    IconButton(tooltip: 'Correct', icon: const Icon(Icons.edit, size: 18), onPressed: () => _editShift(shift: sh)),
                    if (AuthService.instance.role == 'admin')
                      IconButton(
                          tooltip: 'Delete',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => _deleteShift(sh)),
                  ]),
                ),
            const Divider(height: 1),
          ],
        ]),
      ),
      if (staffWithoutShifts.isNotEmpty) ...[
        const SizedBox(height: 16),
        const Text('Pay per hour for staff with no shifts in these dates',
            style: TextStyle(fontWeight: FontWeight.w700, color: Brand.navy)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in staffWithoutShifts)
            ActionChip(
              label: Text('${s['full_name']}: ${_rate('${s['id']}') == null ? 'not set' : '${money(_rate('${s['id']}')!)}/h'}'),
              onPressed: () => _setRate(s),
            ),
        ]),
      ],
      const SizedBox(height: 12),
      const Text(
          'Staff clock in and out with the button at the top of the screen. Hours are counted from clock-in to clock-out; '
          'an open shift counts up to now. Corrections are kept with the shift.',
          style: TextStyle(color: Brand.muted, fontSize: 12)),
    ]);
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.label, this.value);
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: const Color(0xFFE3E7F0))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(color: Brand.muted, fontSize: 12)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 20, color: Brand.navy)),
        ]),
      );
}
