import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../auth/auth_service.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../receipt/day_docs.dart';
import '../receipt/download_file.dart';
import 'package:printing/printing.dart';
import 'till_screen.dart' show tillCategories;
import '../theme.dart';
import '../modules/owner_summary.dart';
import '../data/app_db.dart';
import '../data/db_error.dart';
import '../modules/modules.dart';


/// Supervisor end-of-day cash-up. Expected cash is worked out on the server from
/// the day's payments and refunds, so the count can be checked against it.
class CashUpScreen extends StatefulWidget {
  const CashUpScreen({super.key});

  @override
  State<CashUpScreen> createState() => _CashUpScreenState();
}

class _CashUpScreenState extends State<CashUpScreen> {
  DateTime _day = DateTime.now();
  String? _staff; // null = the whole day, every till
  Map<String, dynamic>? _sum;
  List<Map<String, dynamic>> _history = [];
  // Past cash-ups shown for a date range (default: the last 14 days).
  DateTime _histFrom = DateTime.now().subtract(const Duration(days: 13));
  DateTime _histTo = DateTime.now();
  String _histPreset = '14';
  bool _histLoading = false;
  bool _histCapped = false;
  static const _histMax = 500;
  String? _error;
  bool _loading = false;
  bool _saving = false;
  final _float = TextEditingController(text: '0');
  bool _floatTyped = false; // once someone types a float, a reload never overwrites it
  final _counted = TextEditingController();
  final _notes = TextEditingController();
  final _cardMachine = TextEditingController();
  // Count by notes and coins (remembered on this PC) or type one total.
  bool _byNotes = LocalStore.getMeta('cashup_by_notes') == true;
  static const _denoms = <String, double>{
    '200': 200, '100': 100, '50': 50, '20': 20, '10': 10,
    '5': 5, '2': 2, '1': 1, '0.5': 0.5, '0.2': 0.2, '0.1': 0.1,
  };
  final Map<String, TextEditingController> _den = {for (final k in _denoms.keys) k: TextEditingController()};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _float.dispose();
    _counted.dispose();
    _notes.dispose();
    _cardMachine.dispose();
    for (final c in _den.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _d(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  double _num(TextEditingController c) => double.tryParse(c.text.replaceAll(',', '.')) ?? 0;

  int _qty(String k) => int.tryParse(_den[k]!.text.trim()) ?? 0;

  bool get _isAdmin =>
      '${LocalStore.row('staff_profiles', AuthService.instance.currentUserId)?['role'] ?? AuthService.instance.role}' == 'admin';

  /// Blind cash-up module: whoever counts never sees the expected amount or the difference, not
  /// even after saving (so a recount cannot be "adjusted" to match). Admins see them; with
  /// "Admins count blind too" on, an admin sees them once the count is saved.
  bool get _blind => Modules.blindCount(isAdmin: _isAdmin, saved: _sum?['done'] != null);

  /// Total of the notes and coins typed in.
  double get _denomTotal => round2(_denoms.entries.fold<double>(0, (t, e) => t + _qty(e.key) * e.value));

  /// The cash counted: from the notes and coins, or the one total typed in.
  double? get _countedValue {
    if (_byNotes) return _den.values.any((c) => c.text.trim().isNotEmpty) ? _denomTotal : null;
    return _counted.text.trim().isEmpty ? null : _num(_counted);
  }

  void _clearCount() {
    _counted.clear();
    _notes.clear();
    _cardMachine.clear();
    for (final c in _den.values) {
      c.clear();
    }
  }

  void _moveDay(int days) {
    final next = _day.add(Duration(days: days));
    if (next.isAfter(DateTime.now())) return;
    setState(() {
      _day = next;
      _clearCount();
    });
    _load();
  }

  static const _historyCols =
      'id,business_date,staff_id,opening_float,expected_cash,counted_cash,variance,card_sales,card_tips,card_refunds,'
      'card_machine_total,recounts,notes,created_at';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await AppDb.rpc('cash_up_summary', params: {'p_date': _d(_day), 'p_staff': _staff});
      _sum = Map<String, dynamic>.from(res as Map);
      try {
        // The float starts as this drawer's float on this day, or else its float last time.
        if (!_floatTyped) {
          final recent = await AppDb.from('cash_ups')
              .select('staff_id,business_date,opening_float')
              .order('business_date', ascending: false)
              .limit(40);
          final rows = (recent as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
          final mine = rows.where((h) => h['staff_id'] == _staff).toList();
          final same = mine.where((h) => '${h['business_date']}'.startsWith(_d(_day))).toList();
          final pick = same.isNotEmpty ? same.first : (mine.isNotEmpty ? mine.first : null);
          if (pick != null && n(pick['opening_float']) > 0) _float.text = n(pick['opening_float']).toStringAsFixed(2);
        }
      } catch (_) {
        // History is optional: keep the summary on screen.
      }
    } on PostgrestException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Could not load the cash-up. Check the database connection and press Refresh.';
    }
    if (mounted) setState(() => _loading = false);
    await _loadHistory();
  }

  /// Past cash-ups in the chosen date range, newest first. Only the columns the table shows are
  /// fetched, and at most [_histMax] rows.
  Future<void> _loadHistory() async {
    if (mounted) setState(() => _histLoading = true);
    try {
      dynamic hist;
      try {
        hist = await AppDb.from('cash_ups')
            .select(_historyCols)
            .gte('business_date', _d(_histFrom))
            .lte('business_date', _d(_histTo))
            .order('business_date', ascending: false)
            .limit(_histMax + 1);
      } catch (_) {
        // a database from before the notes-and-coins update
        hist = await AppDb.from('cash_ups')
            .select()
            .gte('business_date', _d(_histFrom))
            .lte('business_date', _d(_histTo))
            .order('business_date', ascending: false)
            .limit(_histMax + 1);
      }
      var rows = (hist as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      // Blind cash-up: the day being counted is not listed with its expected amount.
      if (_blind) rows = rows.where((r) => '${r['business_date']}' != _d(_day)).toList();
      _histCapped = rows.length > _histMax;
      _history = rows.take(_histMax).toList();
    } catch (_) {
      // History is optional: keep the rest of the screen.
    }
    if (mounted) setState(() => _histLoading = false);
  }

  void _setHistRange(String preset, DateTime from, DateTime to) {
    setState(() {
      _histPreset = preset;
      _histFrom = from;
      _histTo = to;
    });
    _loadHistory();
  }

  Future<void> _downloadHistory() async {
    String q(dynamic v) => '"${'${v ?? ''}'.replaceAll('"', '""')}"';
    final lines = <String>[
      'Date,Drawer,Opening float,Expected,Counted,Variance,Card total,Card machine,Counts,Notes',
      for (final h in _history)
        [
          q('${h['business_date']}'.substring(0, 10)),
          q(h['staff_id'] == null ? 'Whole day' : '${LocalStore.row('staff_profiles', h['staff_id'])?['full_name'] ?? 'Staff'}'),
          n(h['opening_float']).toStringAsFixed(2),
          n(h['expected_cash']).toStringAsFixed(2),
          n(h['counted_cash']).toStringAsFixed(2),
          n(h['variance']).toStringAsFixed(2),
          (n(h['card_sales']) + n(h['card_tips']) - n(h['card_refunds'])).toStringAsFixed(2),
          h['card_machine_total'] == null ? '' : n(h['card_machine_total']).toStringAsFixed(2),
          '${1 + (int.tryParse('${h['recounts'] ?? 0}') ?? 0)}',
          q(h['notes']),
        ].join(','),
    ];
    await downloadBytes('Cash-ups_${_d(_histFrom)}_to_${_d(_histTo)}.csv',
        Uint8List.fromList(utf8.encode('\uFEFF${lines.join('\n')}\n')), 'text/csv');
  }

  Future<void> _pickHistDate(bool from) async {
    final p = await showDatePicker(
        context: context,
        initialDate: from ? _histFrom : _histTo,
        firstDate: DateTime(2020),
        lastDate: DateTime.now());
    if (p == null) return;
    var f = from ? p : _histFrom, t = from ? _histTo : p;
    if (f.isAfter(t)) {
      final x = f;
      f = t;
      t = x;
    }
    _setHistRange('custom', f, t);
  }

  Future<void> _save(double expected, double variance) async {
    final counted = _countedValue ?? 0;
    final replacing = _sum?['done'] != null;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(replacing ? 'Replace the earlier cash-up?' : 'Save this cash-up?'),
        content: Text(_blind
            ? 'Save the count of ${money(counted)}?${_isAdmin ? ' After saving you will see what the drawer should hold.' : ''}'
                '${replacing ? '\n\nThis count replaces the one saved earlier. The earlier count stays in the audit log.' : ''}'
            : 'Expected ${money(expected)}, counted ${money(counted)}. '
            '${variance == 0 ? 'The drawer balances.' : (variance > 0 ? 'Over by ${money(variance)}.' : 'Short by ${money(-variance)}.')}'
            '${replacing ? '\n\nThis count replaces the one saved earlier for this day. The earlier count stays in the audit log.' : ''}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Check again')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save cash-up')),
        ],
      ),
    );
    if (go != true) return;
    setState(() => _saving = true);
    final base = {
      'p_date': _d(_day),
      'p_float': _num(_float),
      'p_counted': counted,
      'p_notes': _notes.text.trim(),
      'p_staff': _staff,
    };
    final denoms = {
      if (_byNotes)
        for (final k in _denoms.keys)
          if (_qty(k) > 0) k: _qty(k),
    };
    final machine = _cardMachine.text.trim().isEmpty ? null : _num(_cardMachine);
    try {
      try {
        await AppDb.rpc('save_cash_up', params: {
          ...base,
          'p_denominations': denoms.isEmpty ? null : denoms,
          'p_card_machine': machine,
        });
      } catch (e) {
        // A database that has not had the notes-and-coins update yet: save the totals only.
        final t = '$e'.toLowerCase();
        if (!(t.contains('does not exist') || t.contains('could not find the function') || t.contains('pgrst202'))) rethrow;
        await AppDb.rpc('save_cash_up', params: base);
      }
      final wasBlind = _blind;
      _clearCount();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cash-up saved.')));
      }
      await _load();
      // Blind count: an admin now sees what the drawer should have held; anyone else only that
      // the count is saved.
      if (wasBlind && mounted) {
        final done = _sum?['done'] as Map?;
        final v = n(done?['variance']).toDouble();
        final showResult = _isAdmin && done != null;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Count saved'),
            content: Text(showResult
                ? 'Counted ${money(n(done['counted_cash']))}. The drawer should have held '
                    '${money(n(done['expected_cash']))}.\n\n'
                    '${v.abs() < 0.005 ? 'The drawer balances.' : (v > 0 ? 'Over by ${money(v)}.' : 'Short by ${money(-v)}.')}'
                : 'Your count of ${money(counted)} is saved. The manager sees the result.'),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
          ),
        );
      }
      // The usual next step after the whole day's count: close the day.
      if (mounted && _staff == null && _sum?['closed'] != true) await _closeDay(afterSave: true);
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(dbErrorText(e, 'Saving needs an internet connection.'))));
      }
    }
    if (mounted) setState(() => _saving = false);
  }

  /// The whole day on one page: sales, VAT, payments, money out of the tills, cash-up counts.
  Future<void> _summaryReport() async {
    try {
      final r = Map<String, dynamic>.from(await AppDb.rpc('daily_summary', params: {'p_date': _d(_day)}) as Map);
      final bytes = await dailySummaryPdf(r, company: '${companyRow()?['trading_name'] ?? ''}'.isEmpty ? '${companyRow()?['company_name'] ?? ''}' : '${companyRow()?['trading_name']}');
      await Printing.layoutPdf(name: 'Daily-summary-${_d(_day)}', onLayout: (_) async => bytes);
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'The summary report needs an internet connection.'));
    }
  }

  static const _kinds = {
    'drop': 'Cash drop (safe / bank)',
    'payout': 'Pay-out (petty cash)',
    'tip_payout': 'Tips paid to staff',
    'float_in': 'Cash added to drawer',
  };

  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _addMovement() async {
    String kind = 'drop';
    String category = 'Cash drop to safe';
    final amount = TextEditingController();
    final note = TextEditingController();
    final reference = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        final a = double.tryParse(amount.text.replaceAll(',', '.')) ?? 0;
        return AlertDialog(
          title: const Text('Cash in or out'),
          content: SizedBox(
            width: 400,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'What happened'),
                items: [for (final e in _kinds.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => set(() {
                  kind = v ?? 'drop';
                  category = kind == 'drop' ? 'Cash drop to safe' : (kind == 'tip_payout' ? 'Tips paid out' : (kind == 'float_in' ? '' : 'Petty cash'));
                }),
              ),
              if (kind == 'payout')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: DropdownButtonFormField<String>(
                    value: tillCategories.contains(category) ? category : 'Petty cash',
                    decoration: const InputDecoration(labelText: 'What is the money for?'),
                    items: [for (final c in tillCategories.where((c) => c != 'Cash drop to safe' && c != 'Tips paid out')) DropdownMenuItem(value: c, child: Text(c))],
                    onChanged: (v) => set(() => category = v ?? category),
                  ),
                ),
              const SizedBox(height: 8),
              TextField(
                  controller: amount,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => set(() {}),
                  decoration: const InputDecoration(labelText: 'Amount', prefixText: 'R ')),
              const SizedBox(height: 8),
              TextField(
                  controller: reference,
                  onChanged: (_) => set(() {}),
                  decoration: const InputDecoration(labelText: 'Reference (slip, invoice or receipt number)')),
              const SizedBox(height: 8),
              TextField(
                  controller: note,
                  onChanged: (_) => set(() {}),
                  decoration: const InputDecoration(labelText: 'Note (required), for example "bread from Spar"')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
                onPressed: a > 0 && note.text.trim().isNotEmpty && (kind == 'float_in' || reference.text.trim().isNotEmpty)
                    ? () => Navigator.pop(ctx, true)
                    : null,
                child: const Text('Save')),
          ],
        );
      }),
    );
    if (ok != true) return;
    try {
      await AppDb.from('cash_movements').insert({
        'business_date': _d(_day),
        'kind': kind,
        'amount': double.parse(amount.text.replaceAll(',', '.')),
        'note': note.text.trim(),
        'staff_id': _staff,
        if (category.isNotEmpty) 'category': category,
        if (reference.text.trim().isNotEmpty) 'reference': reference.text.trim(),
      });
      await _load();
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
    }
  }

  Future<void> _closeDay({bool afterSave = false}) async {
    final unpaid = LocalStore.rows('orders').where((o) {
      final t = parseTime(o['created_at']);
      return o['paid'] != true && o['status'] != 'void' && t != null && _d(t) == _d(_day);
    }).length;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(afterSave ? 'Cash-up saved. Close ${_d(_day)} now?' : 'Close ${_d(_day)}?'),
        content: Text([
          if (_sum?['done'] == null) 'No cash-up has been saved for this day yet.',
          if (unpaid > 0) '$unpaid order${unpaid == 1 ? ' is' : 's are'} still unpaid.',
          'Closing freezes the figures and locks cash-ups and cash movements. Only an admin can reopen the day.',
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(afterSave ? 'Later' : 'Not yet')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Close the day')),
        ],
      ),
    );
    if (go != true) return;
    try {
      await AppDb.rpc('close_day', params: {'p_date': _d(_day)});
      await _load();
      await _showClose();
      // Owner's daily summary module: offer to send the day to the owner on WhatsApp.
      if (OwnerSummary.enabled && OwnerSummary.ownerPhone.isNotEmpty && mounted) {
        final send = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Send the day\'s summary to the owner?'),
            content: const Text('WhatsApp opens with the summary ready; press send there.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Open WhatsApp')),
            ],
          ),
        );
        if (send == true) {
          final err = await OwnerSummary.sendWhatsApp(_day);
          if (err != null) _say(err);
        }
      }
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'Closing the day needs an internet connection.'));
    }
  }

  Future<void> _reopen() async {
    try {
      await AppDb.rpc('reopen_day', params: {'p_date': _d(_day)});
      await _load();
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
    }
  }

  /// The frozen figures, next to the live ones so late arrivals stand out.
  Future<void> _showClose() async {
    try {
      final row = await AppDb.from('day_closes').select().eq('business_date', _d(_day)).single();
      final sum = Map<String, dynamic>.from(row['summary'] as Map);
      final sm = Map<String, dynamic>.from((sum['summary'] as Map?) ?? const {});
      final cash = Map<String, dynamic>.from((sum['cash'] as Map?) ?? const {});
      final liveCash = n(_sum?['cash_sales']) + n(_sum?['card_sales']) + n(_sum?['eft_sales']);
      final frozenCash = n(cash['cash_sales']) + n(cash['card_sales']) + n(cash['eft_sales']);
      final lines = <List<String>>[
        ['Paid orders', '${sm['orders'] ?? 0}'],
        ['Sales incl. VAT', money(n(sm['gross']))],
        ['Discounts given', money(n(sm['discounts']))],
        ['Refunds', money(n(sm['refunds']))],
        ['Sales after refunds', money(n(sm['after_refunds']))],
        ['VAT on sales (before refunds)', money(n(sm['vat']))],
        ['Sales excl. VAT (before refunds)', money(n(sm['net']))],
        ['Tips', money(n(sm['tips']))],
        ['Cash payments', money(n(cash['cash_sales']))],
        ['Card payments', money(n(cash['card_sales']))],
        if (n(cash['eft_sales']) > 0) ['EFT payments', money(n(cash['eft_sales']))],
        if (n(cash['account_sales']) > 0) ['Sold on account', money(n(cash['account_sales']))],
        ['Cash refunds', money(n(cash['cash_refunds']))],
        ['Cash taken out', money(n(cash['cash_out']))],
        for (final c in (sum['cash_ups'] as List? ?? const []))
          ['Cash-up variance', money(n((c as Map)['variance']))],
        ['Unpaid orders at close', '${(sum['unpaid'] as Map?)?['orders'] ?? 0}'],
        ['Cancelled orders', '${(sum['voided'] as Map?)?['orders'] ?? 0}'],
      ];
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Day-end summary · ${_d(_day)}'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Closed ${_closedAt(row['closed_at'])}',
                    style: const TextStyle(color: Brand.muted, fontSize: 12)),
                const SizedBox(height: 8),
                for (final l in lines) _row(l[0], l[1]),
                if ((liveCash - frozenCash).abs() > 0.005)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                        '${money(liveCash - frozenCash)} in payments arrived after the day was closed (a till synced late). The reports include it.',
                        style: const TextStyle(color: Brand.amber, fontWeight: FontWeight.w700)),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () async {
                  await downloadBytes(
                      'Day-end_${_d(_day)}.csv',
                      Uint8List.fromList(utf8.encode('\uFEFFDay-end summary,${_d(_day)}\n${lines.map((l) => '"${l[0]}","${l[1]}"').join('\n')}\n')),
                      'text/csv');
                },
                child: const Text('Download')),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ],
        ),
      );
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
    }
  }

  Widget _row(String l, String r, {bool bold = false, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: Text(l, style: TextStyle(fontWeight: bold ? FontWeight.w800 : null))),
          Text(r, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color)),
        ]),
      );

  /// One line per note and coin: how many, and what they come to.
  Widget _notesAndCoins() {
    String label(String k) => _denoms[k]! >= 1 ? 'R$k' : '${(_denoms[k]! * 100).round()}c';
    Widget line(String k) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            SizedBox(
              width: 56,
              child: Text(label(k), style: const TextStyle(fontWeight: FontWeight.w800, color: Brand.navy)),
            ),
            SizedBox(
              width: 84,
              child: TextField(
                controller: _den[k],
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(isDense: true, hintText: '0'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(_qty(k) == 0 ? '' : money(_qty(k) * _denoms[k]!),
                  textAlign: TextAlign.right, style: const TextStyle(color: Brand.muted)),
            ),
          ]),
        );
    final notes = [for (final k in const ['200', '100', '50', '20', '10']) line(k)];
    final coins = [for (final k in const ['5', '2', '1', '0.5', '0.2', '0.1']) line(k)];
    return LayoutBuilder(builder: (context, box) {
      final two = box.maxWidth > 460;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (two)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Column(children: [const _Head('Notes'), ...notes])),
            const SizedBox(width: 18),
            Expanded(child: Column(children: [const _Head('Coins'), ...coins])),
          ])
        else ...[const _Head('Notes'), ...notes, const _Head('Coins'), ...coins],
        const Divider(),
        _row('Counted', money(_denomTotal), bold: true),
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = _sum;
    final cashSales = n(s?['cash_sales']).toDouble();
    final cashRefunds = n(s?['cash_refunds']).toDouble();
    final cashTips = n(s?['cash_tips']).toDouble();
    final cashOut = n(s?['cash_out']).toDouble();
    final cashIn = n(s?['cash_in']).toDouble();
    final acctCash = n(s?['acct_cash']).toDouble();
    final acctBack = n(s?['acct_cash_back']).toDouble();
    final acctSales = n(s?['account_sales']).toDouble();
    final closed = s?['closed'] == true;
    final moves = ((s?['movements'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final expected = _num(_float) + cashSales + cashTips - cashRefunds - cashOut + cashIn + acctCash - acctBack;
    final staffList = LocalStore.rows('staff_profiles')
        .where((p) => p['active'] != false && const ['cashier', 'supervisor', 'admin'].contains(p['role']))
        .toList()
      ..sort((a, b) => '${a['full_name']}'.compareTo('${b['full_name']}'));
    final counted = _countedValue;
    final variance = counted == null ? 0.0 : round2(counted - expected);
    final done = s?['done'] as Map?;

    return ListView(padding: const EdgeInsets.all(20), children: [
      Row(children: [
        const Expanded(
            child: Text('Cash-up',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Brand.navy))),
        if (!_blind)
          OutlinedButton.icon(
              onPressed: _loading ? null : _summaryReport, icon: const Icon(Icons.summarize_outlined, size: 18), label: const Text('Summary report')),
        const SizedBox(width: 8),
        OutlinedButton.icon(
            onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh, size: 18), label: const Text('Refresh')),
      ]),
      const SizedBox(height: 8),
      Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(tooltip: 'Day before', onPressed: _loading ? null : () => _moveDay(-1), icon: const Icon(Icons.chevron_left)),
          OutlinedButton.icon(
          icon: const Icon(Icons.calendar_today, size: 16),
          label: Text(_d(_day)),
          onPressed: () async {
            final p = await showDatePicker(
                context: context,
                initialDate: _day,
                firstDate: DateTime.now().subtract(const Duration(days: 90)),
                lastDate: DateTime.now());
            if (p != null) {
              setState(() {
                _day = p;
                _clearCount();
              });
              _load();
            }
          },
        ),
          IconButton(
              tooltip: 'Next day',
              onPressed: _loading || _d(_day) == _d(DateTime.now()) ? null : () => _moveDay(1),
              icon: const Icon(Icons.chevron_right)),
        ]),
        DropdownButton<String?>(
          value: _staff,
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('Whole day (all tills)')),
            for (final p in staffList)
              DropdownMenuItem<String?>(value: p['id'] as String, child: Text('${p['full_name']}')),
          ],
          onChanged: (v) {
            setState(() => _staff = v);
            _load();
          },
        ),
        Text(_staff == null ? 'Counts every payment and refund on this day.' : 'Only what this person took, for a drawer of their own.',
            style: const TextStyle(color: Brand.muted)),
      ]),
      const SizedBox(height: 16),
      if (_loading && s == null) const Center(child: CircularProgressIndicator()),
      if (_error != null)
        Padding(padding: const EdgeInsets.all(12), child: Text(_error!, style: const TextStyle(color: Brand.red))),
      if (s != null) ...[
        if (done != null)
          Card(
            color: const Color(0xFFDDF3E6),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(_blind
                  ? 'A count is saved for this ${_staff == null ? 'day' : 'drawer'}. If you count again, the new count replaces it (the earlier one stays in the audit log).'
                  : 'A cash-up is saved for this ${_staff == null ? 'day' : 'drawer'}: expected ${money(n(done['expected_cash']))}, counted ${money(n(done['counted_cash']))}, '
                      'variance ${money(n(done['variance']))}. If you count again, the new count replaces it (the earlier one stays in the audit log).'),
            ),
          ),
        LayoutBuilder(builder: (context, box) {
          final cash = Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Cash drawer', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                TextField(
                    controller: _float,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() => _floatTyped = true),
                    decoration: const InputDecoration(labelText: 'Opening float', prefixText: 'R')),
                const SizedBox(height: 10),
                if (_blind)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xFFF0F3FA), borderRadius: BorderRadius.circular(10)),
                    child: const Text(
                        'Blind count: count everything in the drawer and enter it below. What the drawer should hold, '
                        'and any difference, shows after the count is saved.',
                        style: TextStyle(fontWeight: FontWeight.w600, color: Brand.navy)),
                  )
                else ...[
                  _row('Cash sales (${s['cash_count']} payments)', money(cashSales)),
                  _row('Cash tips (pay out to staff)', money(cashTips)),
                  _row('Cash refunds', _minus(cashRefunds)),
                  if (cashOut > 0) _row('Taken out (drops, pay-outs)', '-${money(cashOut)}'),
                  if (cashIn > 0) _row('Added to the drawer', money(cashIn)),
                  if (acctCash > 0) _row('Cash received on accounts', money(acctCash)),
                  if (acctBack > 0) _row('Account credit paid back in cash', '-${money(acctBack)}'),
                  const Divider(),
                  _row('Expected in drawer', money(expected), bold: true),
                ],
                const SizedBox(height: 10),
                Row(children: [
                  const Expanded(child: Text('Cash counted', style: TextStyle(fontWeight: FontWeight.w700))),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, label: Text('One total')),
                      ButtonSegment(value: true, label: Text('Notes & coins')),
                    ],
                    selected: {_byNotes},
                    onSelectionChanged: (v) {
                      setState(() => _byNotes = v.first);
                      LocalStore.setMeta('cashup_by_notes', _byNotes);
                    },
                  ),
                ]),
                const SizedBox(height: 8),
                if (!_byNotes)
                  TextField(
                      controller: _counted,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(labelText: 'Cash counted', prefixText: 'R'))
                else
                  _notesAndCoins(),
                const SizedBox(height: 8),
                if (counted != null && !_blind)
                  Text(
                      variance == 0
                          ? 'The drawer balances.'
                          : (variance > 0 ? 'Over by ${money(variance)}' : 'Short by ${money(-variance)}'),
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          color: variance == 0 ? Brand.green : (variance.abs() < 20 ? Brand.amber : Brand.red))),
                const SizedBox(height: 8),
                TextField(controller: _notes, decoration: const InputDecoration(labelText: 'Notes (optional)')),
                const SizedBox(height: 12),
                FilledButton(
                    onPressed: counted == null || _saving || closed ? null : () => _save(expected, variance),
                    child: Text(_saving ? 'Saving...' : 'Save cash-up')),
              ]),
            ),
          );
          final card = Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Card payments', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                if (_blind)
                  const Text('Enter the total from the card machine\'s end-of-day slip. The till\'s card total shows after the count is saved.',
                      style: TextStyle(color: Brand.muted)),
                if (!_blind) _row('Card sales', money(n(s['card_sales']))),
                if (!_blind) _row('Card slips to match', '${s['card_slips']}'),
                if (!_blind) _row('Card refunds', _minus(n(s['card_refunds']))),
                if (!_blind) _row('Card tips (pay out to staff)', money(n(s['card_tips']))),
                if (!_blind && (acctSales > 0 || n(s?['acct_card']) > 0 || n(s?['acct_eft']) > 0)) ...[
                  const Divider(),
                  _row('Sold on account today (not paid yet)', money(acctSales)),
                  if (n(s?['acct_card']) > 0) _row('Account payments by card', money(n(s?['acct_card']))),
                  if (n(s?['acct_eft']) > 0) _row('Account payments by EFT', money(n(s?['acct_eft']))),
                ],
                if (!_blind) ...[
                  const Divider(),
                  _row('Card total to match against the machine',
                      money(n(s['card_sales']) + n(s['card_tips']) - n(s['card_refunds'])), bold: true),
                ],
                const SizedBox(height: 8),
                TextField(
                    controller: _cardMachine,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                        labelText: 'Card machine settlement total (optional)',
                        helperText: 'From the end-of-day slip on the card machine. It is saved with the cash-up.',
                        prefixText: 'R')),
                if (_cardMachine.text.trim().isNotEmpty && !_blind)
                  Builder(builder: (_) {
                    final diff = round2(_num(_cardMachine) - (n(s['card_sales']) + n(s['card_tips']) - n(s['card_refunds'])));
                    return Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                          diff == 0
                              ? 'The card machine matches.'
                              : (diff > 0
                                  ? 'The machine shows ${money(diff)} more than the till. A card sale may not be rung up.'
                                  : 'The machine shows ${money(-diff)} less than the till. A card payment may not have gone through.'),
                          style: TextStyle(fontWeight: FontWeight.w800, color: diff == 0 ? Brand.green : Brand.red)),
                    );
                  }),
                if (n(s['eft_sales']) > 0 || n(s['eft_refunds']) > 0) ...[
                  const Divider(),
                  const Text('EFT / bank transfers', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  _row('EFT sales', money(n(s['eft_sales']))),
                  _row('EFT payments to match', '${s['eft_count'] ?? 0}'),
                  _row('EFT refunds', _minus(n(s['eft_refunds']))),
                  _row('EFT total to match against the bank', money(n(s['eft_sales']) - n(s['eft_refunds'])), bold: true),
                  const SizedBox(height: 8),
                  const Text('Not in the till drawer. Check these against the bank statement or banking app, using the references on each slip.',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                ],
              ]),
            ),
          );
          if (box.maxWidth > 900) {
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: cash),
              const SizedBox(width: 16),
              Expanded(child: card),
            ]);
          }
          return Column(children: [cash, card]);
        }),
      ],
      if (s != null)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(
                    child: Text('Cash in and out of the drawer', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                if (!closed)
                  OutlinedButton.icon(onPressed: _addMovement, icon: const Icon(Icons.add), label: const Text('Record')),
              ]),
              const Text('Cash taken to the safe or bank, petty-cash pay-outs, tips paid to staff, or change added.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
              if (moves.isEmpty) const Padding(padding: EdgeInsets.only(top: 8), child: Text('Nothing recorded for this day.')),
              for (final m in moves)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${m['category'] ?? _kinds[m['kind']] ?? m['kind']} · ${m['note']}'),
                  subtitle: Text('${m['by']}${'${m['reference'] ?? ''}'.isEmpty ? '' : ' · Ref ${m['reference']}'}'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('${m['kind'] == 'float_in' ? '+' : '-'}${money(n(m['amount']))}',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    if (!closed)
                      IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () async {
                            final go = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: const Text('Remove this entry?'),
                                content: Text('${m['category'] ?? _kinds[m['kind']] ?? m['kind']} · ${m['note']} · ${money(n(m['amount']))}'),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
                                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
                                ],
                              ),
                            );
                            if (go != true) return;
                            try {
                              await AppDb.from('cash_movements').delete().eq('id', m['id']);
                              await _load();
                            } on PostgrestException catch (e) {
                              _say(e.message);
                            } catch (e) {
                              _say(dbErrorText(e, 'Removing needs a database connection.'));
                            }
                          }),
                  ]),
                ),
            ]),
          ),
        ),
      if (s != null && _staff == null)
        Card(
          color: closed ? const Color(0xFFDDF3E6) : null,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(closed ? 'This day is closed' : 'Close the day',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(
                  closed
                      ? 'The figures were frozen at closing. Cash-ups and cash movements for this day are locked.'
                      : 'Do this after the cash-up. It freezes a copy of the day\'s sales, payments, VAT and cash figures, and locks cash-ups and cash movements for the day.',
                  style: const TextStyle(color: Brand.muted)),
              const SizedBox(height: 10),
              Wrap(spacing: 10, runSpacing: 10, children: [
                if (!closed) FilledButton.icon(onPressed: _closeDay, icon: const Icon(Icons.lock), label: const Text('Close the day')),
                if (closed) OutlinedButton.icon(onPressed: _showClose, icon: const Icon(Icons.summarize), label: const Text('Day-end summary')),
                if (closed && AuthService.instance.role == 'admin')
                  TextButton(onPressed: _reopen, child: const Text('Reopen (admin)')),
              ]),
            ]),
          ),
        ),
      if (s != null && _staff == null && !_blind && ((s['by_staff'] as List?) ?? const []).isNotEmpty)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Taken by each staff member', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(columns: const [
                  DataColumn(label: Text('Staff member')),
                  DataColumn(label: Text('Cash'), numeric: true),
                  DataColumn(label: Text('Card'), numeric: true),
                  DataColumn(label: Text('EFT'), numeric: true),
                  DataColumn(label: Text('Tips'), numeric: true),
                  DataColumn(label: Text('Payments'), numeric: true),
                ], rows: [
                  for (final b in (s['by_staff'] as List).map((e) => Map<String, dynamic>.from(e as Map)))
                    DataRow(cells: [
                      DataCell(Text('${b['name']}')),
                      DataCell(Text(money(n(b['cash'])))),
                      DataCell(Text(money(n(b['card'])))),
                      DataCell(Text(money(n(b['eft'])))),
                      DataCell(Text(money(n(b['tips'])))),
                      DataCell(Text('${b['payments']}')),
                    ]),
                ]),
              ),
            ]),
          ),
        ),
      if (s != null)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(
                    child: Text('Past cash-ups', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
                OutlinedButton.icon(
                    onPressed: _history.isEmpty ? null : _downloadHistory,
                    icon: const Icon(Icons.download, size: 18),
                    label: const Text('Download')),
              ]),
              const SizedBox(height: 8),
              Builder(builder: (_) {
                final now = DateTime.now();
                final today = DateTime(now.year, now.month, now.day);
                Widget chip(String key, String label, DateTime f, DateTime t) => ChoiceChip(
                      label: Text(label),
                      selected: _histPreset == key,
                      onSelected: (_) => _setHistRange(key, f, t),
                    );
                return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  chip('7', 'Last 7 days', today.subtract(const Duration(days: 6)), today),
                  chip('14', 'Last 14 days', today.subtract(const Duration(days: 13)), today),
                  chip('month', 'This month', DateTime(now.year, now.month, 1), today),
                  chip('last_month', 'Last month', DateTime(now.year, now.month - 1, 1), DateTime(now.year, now.month, 0)),
                  chip('90', 'Last 90 days', today.subtract(const Duration(days: 89)), today),
                  OutlinedButton.icon(
                      onPressed: () => _pickHistDate(true),
                      icon: const Icon(Icons.calendar_today, size: 16),
                      label: Text('From ${_d(_histFrom)}')),
                  OutlinedButton.icon(
                      onPressed: () => _pickHistDate(false),
                      icon: const Icon(Icons.calendar_today, size: 16),
                      label: Text('To ${_d(_histTo)}')),
                ]);
              }),
              const SizedBox(height: 10),
              if (_histLoading) const LinearProgressIndicator(minHeight: 2),
              if (!_histLoading && _history.isEmpty)
                const Padding(padding: EdgeInsets.only(top: 6), child: Text('No cash-ups in these dates.')),
              if (_history.isNotEmpty)
                Builder(builder: (_) {
                  final short = _history.where((h) => n(h['variance']) < -0.005).toList();
                  final over = _history.where((h) => n(h['variance']) > 0.005).toList();
                  final net = _history.fold<double>(0, (t, h) => t + n(h['variance']).toDouble());
                  final shortSum = short.fold<double>(0, (t, h) => t + n(h['variance']).toDouble());
                  final overSum = over.fold<double>(0, (t, h) => t + n(h['variance']).toDouble());
                  final counted = _history.fold<double>(0, (t, h) => t + n(h['counted_cash']).toDouble());
                  Widget stat(String label, String value, {Color? color}) => Padding(
                        padding: const EdgeInsets.only(right: 22, bottom: 6),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(label, style: const TextStyle(color: Brand.muted, fontSize: 12)),
                          Text(value, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: color)),
                        ]),
                      );
                  return Wrap(children: [
                    stat('Cash-ups', '${_history.length}${_histCapped ? '+' : ''}'),
                    stat('Cash counted', money(counted)),
                    stat('Short', '${short.length} · ${money(shortSum)}', color: short.isEmpty ? null : Brand.red),
                    stat('Over', '${over.length} · ${money(overSum)}', color: over.isEmpty ? null : Brand.amber),
                    stat('Net variance', money(net),
                        color: net.abs() < 0.005 ? Brand.green : (net < 0 ? Brand.red : Brand.amber)),
                  ]);
                }),
              if (_histCapped)
                Text('Showing the newest $_histMax. Choose fewer days to see the rest.',
                    style: const TextStyle(color: Brand.amber, fontSize: 12)),
              const Text('Tap a row to open that day.', style: TextStyle(color: Brand.muted, fontSize: 12)),
              const SizedBox(height: 8),
              if (_history.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(showCheckboxColumn: false, columns: const [
                  DataColumn(label: Text('Date')),
                  DataColumn(label: Text('Drawer')),
                  DataColumn(label: Text('Expected'), numeric: true),
                  DataColumn(label: Text('Counted'), numeric: true),
                  DataColumn(label: Text('Variance'), numeric: true),
                  DataColumn(label: Text('Card total'), numeric: true),
                  DataColumn(label: Text('Card machine'), numeric: true),
                  DataColumn(label: Text('Counts'), numeric: true),
                  DataColumn(label: Text('Notes')),
                ], rows: [
                  for (final h in _history)
                    DataRow(
                        onSelectChanged: (_) {
                          final d = DateTime.tryParse('${h['business_date']}'.substring(0, 10));
                          if (d == null) return;
                          setState(() {
                            _day = d;
                            _staff = h['staff_id'] as String?;
                            _clearCount();
                          });
                          _load();
                        },
                        cells: [
                      DataCell(Text('${h['business_date']}')),
                      DataCell(Text(h['staff_id'] == null
                          ? 'Whole day'
                          : '${LocalStore.row('staff_profiles', h['staff_id'])?['full_name'] ?? 'Staff'}')),
                      DataCell(Text(money(n(h['expected_cash'])))),
                      DataCell(Text(money(n(h['counted_cash'])))),
                      DataCell(Text(money(n(h['variance'])),
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              // short = red, over = amber, spot on = green
                              color: n(h['variance']).abs() < 0.005
                                  ? Brand.green
                                  : (n(h['variance']) < 0 ? Brand.red : Brand.amber)))),
                      // same figure as "Card total to match against the machine" (tips are on the card too)
                      DataCell(Text(money(n(h['card_sales']) + n(h['card_tips']) - n(h['card_refunds'])))),
                      DataCell(Text(h['card_machine_total'] == null ? '-' : money(n(h['card_machine_total'])))),
                      DataCell(Text('${1 + (int.tryParse('${h['recounts'] ?? 0}') ?? 0)}')),
                      DataCell(Text('${h['notes'] ?? ''}')),
                    ]),
                ]),
              ),
            ]),
          ),
        ),
    ]);
  }
}

/// When the day was closed, in this computer's local time (the database stores UTC).
String _closedAt(dynamic v) {
  final t = parseTime(v)?.toLocal();
  if (t == null) return '${v ?? ''}';
  String two(int x) => x.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// "-R12.00", but plain "R0.00" when there is nothing to take off.
String _minus(num v) => v == 0 ? money(0) : '-${money(v)}';

class _Head extends StatelessWidget {
  const _Head(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(text, style: const TextStyle(color: Brand.muted, fontWeight: FontWeight.w700, fontSize: 12)),
        ),
      );
}
