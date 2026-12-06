import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../data/repo.dart';
import '../data/table_file.dart';
import '../receipt/download_file.dart';
import '../theme.dart';
import 'modules.dart';

/// Sage and Xero export module: one journal per day (takings by payment method against sales,
/// VAT and tips), as a CSV file. Needs the store server (it reads the day-end figures).
class AccountingExport {
  AccountingExport._();

  static const key = 'accounting_export';

  static const accounts = <String, (String, String)>{
    'acc_sales': ('Sales (excl. VAT)', '1000'),
    'acc_vat': ('VAT output', '9500'),
    'acc_tips': ('Tips owed to staff', '9600'),
    'acc_cash': ('Cash on hand', '8400'),
    'acc_card': ('Card machine / bank', '8410'),
    'acc_eft': ('Bank (EFT)', '8420'),
    'acc_account': ('Debtors (customer accounts)', '6100'),
    'acc_voucher': ('Gift vouchers owed', '9700'),
    'acc_delivery_app': ('Delivery apps owed', '6200'),
    'acc_refunds': ('Sales refunds', '1050'),
    'acc_rounding': ('Rounding', '4900'),
  };

  static String code(String k) => Modules.value<String>(k, accounts[k]!.$2);

  static String _methodAccount(String m) => switch (m) {
        'cash' => code('acc_cash'),
        'card_manual' => code('acc_card'),
        'eft' => code('acc_eft'),
        'account' => code('acc_account'),
        'voucher' => code('acc_voucher'),
        'delivery_app' => code('acc_delivery_app'),
        _ => code('acc_cash'),
      };

  static String _d(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  /// Journal lines (date, account, description, debit, credit) for each day from [from] to [to].
  static Future<List<List<Object?>>> journal(DateTime from, DateTime to, {void Function(int done, int total)? progress}) async {
    final out = <List<Object?>>[];
    final days = to.difference(from).inDays + 1;
    for (var i = 0; i < days; i++) {
      final day = DateTime(from.year, from.month, from.day + i);
      progress?.call(i, days);
      final res = await AppDb.timed(AppDb.rpc('daily_summary', params: {'p_date': _d(day)}), seconds: 15);
      final r = Map<String, dynamic>.from(res as Map);
      final s = r['summary'] is Map ? Map<String, dynamic>.from(r['summary'] as Map) : <String, dynamic>{};
      final pays = r['payments'] is List ? (r['payments'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList() : <Map<String, dynamic>>[];
      final total = n(s['gross']).toDouble();
      if (total <= 0 && pays.isEmpty) continue;
      final ref = 'POS ${_d(day)}';
      var debit = 0.0, credit = 0.0;
      for (final p in pays) {
        final amt = round2(n(p['amount']) + n(p['tips']));
        if (amt == 0) continue;
        out.add([_d(day), ref, _methodAccount('${p['method']}'), 'Takings: ${methodLabel(p['method'])}', amt, null]);
        debit += amt;
      }
      final net = round2(n(s['net'])), vat = round2(n(s['vat'])), tips = round2(n(s['tips']));
      out.add([_d(day), ref, code('acc_sales'), 'Sales', null, net]);
      out.add([_d(day), ref, code('acc_vat'), 'VAT on sales', null, vat]);
      if (tips > 0) out.add([_d(day), ref, code('acc_tips'), 'Tips', null, tips]);
      credit += net + vat + tips;
      final diff = round2(debit - credit);
      if (diff.abs() >= 0.01) {
        out.add([_d(day), ref, code('acc_rounding'), 'Rounding / not yet paid', diff < 0 ? -diff : null, diff > 0 ? diff : null]);
      }
      final refunds = round2(n(s['refunds']));
      if (refunds > 0) {
        out.add([_d(day), '$ref R', code('acc_refunds'), 'Refunds (check the refund method)', refunds, null]);
        out.add([_d(day), '$ref R', code('acc_cash'), 'Refunds paid out', null, refunds]);
      }
    }
    return out;
  }

  /// Xero manual journal import: amounts positive for debit, negative for credit.
  static List<List<Object?>> xero(List<List<Object?>> j) => [
        ['*Narration', '*Date', 'Description', '*AccountCode', '*TaxRate', '*Amount'],
        for (final l in j)
          [l[1], l[0], l[3], l[2], 'No VAT', l[4] != null ? n(l[4]).toDouble() : -n(l[5]).toDouble()],
      ];

  /// A plain journal (Sage Business Cloud and others: match the columns when importing).
  static List<List<Object?>> plain(List<List<Object?>> j) => [
        ['Date', 'Reference', 'Account', 'Description', 'Debit', 'Credit'],
        ...j,
      ];
}

/// Settings: account codes, and the export itself.
class AccountingSettings extends StatefulWidget {
  const AccountingSettings({super.key});

  @override
  State<AccountingSettings> createState() => _AccountingSettingsState();
}

class _AccountingSettingsState extends State<AccountingSettings> {
  final Map<String, TextEditingController> _c = {
    for (final k in AccountingExport.accounts.keys) k: TextEditingController(text: AccountingExport.code(k)),
  };
  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month - 1, 1);
  DateTime _to = DateTime(DateTime.now().year, DateTime.now().month, 0);
  String? _msg;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  String _d(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  Future<void> _export(bool xero) async {
    if (_to.isBefore(_from) || _to.difference(_from).inDays > 92) {
      setState(() => _msg = 'Choose up to 3 months at a time.');
      return;
    }
    setState(() {
      _busy = true;
      _msg = 'Reading the days...';
    });
    try {
      final j = await AccountingExport.journal(_from, _to,
          progress: (i, t) {
        if (mounted) setState(() => _msg = 'Reading day ${i + 1} of $t...');
      });
      final rows = xero ? AccountingExport.xero(j) : AccountingExport.plain(j);
      await downloadBytes('RestoPOS ${xero ? 'Xero' : 'journal'} ${_d(_from)} to ${_d(_to)}.csv', TableFile.csv(rows), 'text/csv');
      setState(() => _msg = '${j.length} journal lines saved.');
    } catch (e) {
      setState(() => _msg = 'The export needs the store server and an admin or supervisor: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 12, runSpacing: 8, children: [
        for (final e in AccountingExport.accounts.entries)
          SizedBox(
            width: 200,
            child: TextField(controller: _c[e.key], decoration: InputDecoration(labelText: e.value.$1, isDense: true)),
          ),
      ]),
      const SizedBox(height: 8),
      FilledButton.tonal(
        onPressed: () async {
          await Modules.set({for (final e in _c.entries) e.key: e.value.text.trim()});
          setState(() => _msg = 'Account codes saved.');
        },
        child: const Text('Save account codes'),
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        OutlinedButton(
          onPressed: () async {
            final d = await showDatePicker(context: context, initialDate: _from, firstDate: DateTime(2024), lastDate: DateTime.now());
            if (d != null) setState(() => _from = d);
          },
          child: Text('From ${_d(_from)}'),
        ),
        OutlinedButton(
          onPressed: () async {
            final d = await showDatePicker(context: context, initialDate: _to, firstDate: DateTime(2024), lastDate: DateTime.now());
            if (d != null) setState(() => _to = d);
          },
          child: Text('To ${_d(_to)}'),
        ),
        FilledButton.icon(onPressed: _busy ? null : () => _export(true), icon: const Icon(Icons.download), label: const Text('Xero journal')),
        FilledButton.icon(onPressed: _busy ? null : () => _export(false), icon: const Icon(Icons.download), label: const Text('Sage / other journal')),
      ]),
      if (_msg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_msg!, style: const TextStyle(fontWeight: FontWeight.w700))),
      const Text('One journal per day: takings per payment method (debit) against sales, VAT and tips (credit). '
          'Import it as a manual journal, after checking the account codes match your chart of accounts.',
          style: TextStyle(color: Brand.muted, fontSize: 12)),
    ]);
  }
}
