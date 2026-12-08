import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import '../modules/modules.dart';
import '../modules/modules_tab.dart' show isPieceUnit;
import '../data/app_db.dart';
import '../data/db_error.dart';
import '../data/table_file.dart';
import '../receipt/download_file.dart';
import '../receipt/stocktake_docs.dart';


String _q(dynamic v) {
  final x = n(v);
  return x == x.roundToDouble() ? x.toInt().toString() : x.toStringAsFixed(2);
}

/// The category an item is counted under ("Other" when it has none).
String _catOf(Map<String, dynamic>? it) {
  final c = '${it?['category'] ?? ''}'.trim();
  return c.isEmpty ? 'Other' : c;
}

/// A batch is a stock-take limited to chosen items. The choice is kept in the stock-take's note as
/// `Batch: label#item ids`. Older batches only have categories ("Batch: Dairy; Produce"), and no
/// note at all means every item.
const _batchPrefix = 'Batch: ';

/// The note that goes with a new batch (null = every item).
String? _batchNote(String label, Set<String>? ids) => ids == null ? null : '$_batchPrefix$label#${ids.join(',')}';

Set<String>? _batchIds(dynamic note) {
  final t = '${note ?? ''}';
  if (!t.startsWith(_batchPrefix) || !t.contains('#')) return null;
  final ids = t.substring(t.indexOf('#') + 1).split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
  return ids.isEmpty ? null : ids;
}

Set<String>? _batchCats(dynamic note) {
  final t = '${note ?? ''}';
  if (!t.startsWith(_batchPrefix) || t.contains('#')) return null;
  final rest = t.substring(_batchPrefix.length).trim();
  if (rest.isEmpty || rest == 'All items') return null;
  return rest.split(';').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
}

String _batchLabel(dynamic note) {
  final t = '${note ?? ''}';
  if (t.startsWith(_batchPrefix) && t.contains('#')) return t.substring(_batchPrefix.length, t.indexOf('#')).trim();
  final c = _batchCats(note);
  return c == null ? 'All items' : (c.toList()..sort()).join(', ');
}

/// Whether a stock-take line belongs to the batch.
bool _inBatch(dynamic note, String itemId, Map<String, dynamic>? item) {
  final ids = _batchIds(note);
  if (ids != null) return ids.contains(itemId);
  final cats = _batchCats(note);
  return cats == null || cats.contains(_catOf(item));
}

/// Stock-take: count everything, compare with what the system expects, and
/// correct the stock. The difference (variance) shows theft, waste and mistakes.
class StocktakeTab extends StatefulWidget {
  const StocktakeTab({super.key});

  @override
  State<StocktakeTab> createState() => _StocktakeTabState();
}

class _StocktakeTabState extends State<StocktakeTab> {
  List<Map<String, dynamic>> _list = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  bool _offline = false;

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final rows = await AppDb.from('stocktakes').select().order('created_at', ascending: false).limit(30);
      _list = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      _offline = false;
      try {
        await LocalStore.setMeta('stocktakes_list', jsonEncode(_list));
      } catch (_) {}
    } catch (_) {
      // No connection to the server: show the list saved on this device.
      final saved = LocalStore.getMeta('stocktakes_list');
      if (saved is String) {
        try {
          _list = (jsonDecode(saved) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        } catch (_) {}
      }
      _offline = true;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _start() async {
    final pick = await showDialog<_BatchChoice>(context: context, builder: (_) => const _BatchDialog());
    if (pick == null || !mounted) return;
    try {
      final note = _batchNote(pick.label, pick.ids);
      final id = await AppDb.rpc('start_stocktake', params: {'p_note': note});
      await _load();
      final t = _list.firstWhere((e) => e['id'] == id, orElse: () => {'id': id, 'status': 'draft', 'note': note});
      if (!mounted) return;
      await _open(t, printBlank: pick.printBlank, withValues: pick.withValues);
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'Starting a batch needs a connection to the server.'));
    }
  }

  /// Deletes a batch that has not been posted (an empty one, or one you started by mistake).
  /// A posted stock-take changed the stock and is kept as the record.
  Future<void> _delete(Map<String, dynamic> t) async {
    var counted = 0;
    try {
      final rows = await AppDb.from('stocktake_lines').select('counted_qty').eq('stocktake_id', t['id']);
      counted = (rows as List).where((r) => (r as Map)['counted_qty'] != null).length;
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
      return;
    }
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(counted == 0 ? 'Delete this empty batch?' : 'Delete this batch?'),
        content: Text(counted == 0
            ? '"${_batchLabel(t['note'])}" has no counts entered. It is removed for good. The stock is not changed.'
            : '"${_batchLabel(t['note'])}" has $counted counted item${counted == 1 ? '' : 's'}. Deleting it throws those counts away. '
                'The stock is not changed. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep it')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Brand.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (go != true) return;
    try {
      await AppDb.from('stocktakes').delete().eq('id', t['id']);
      _say('Batch deleted.');
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
    }
    _load();
  }

  Future<void> _open(Map<String, dynamic> t, {bool printBlank = false, bool withValues = false}) async {
    await Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _StocktakeEditor(take: t, printOnOpen: printBlank, printWithValues: withValues)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(20), children: [
      Row(children: [
        Expanded(
            child: Text(
                'Count the stock weekly or monthly. Posting a count corrects the stock levels and shows the variance in Rands.',
                style: TextStyle(color: Brand.muted))),
        const SizedBox(width: 12),
        FilledButton.icon(onPressed: _start, icon: const Icon(Icons.fact_check_outlined), label: const Text('Start a stock-take batch')),
      ]),
      const SizedBox(height: 12),
      if (_loading) const LinearProgressIndicator(),
      if (_offline)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(10),
          color: const Color(0xFFFFF4D6),
          child: const Text(
              'No connection to the server. Showing the stock-takes saved on this device. You can still open a batch, count, print and import or export. Starting, posting and deleting batches need the server.',
              style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF7A4B00))),
        ),
      Card(
        child: _list.isEmpty && !_loading
            ? const Padding(padding: EdgeInsets.all(24), child: Text('No stock-takes yet.'))
            : Column(children: [
                for (final t in _list)
                  ListTile(
                    onTap: () => _open(t),
                    title: Text('Stock-take ${'${t['created_at']}'.substring(0, 10)}',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text('${_batchLabel(t['note'])}\n${t['status'] == 'posted' ? 'Posted · tap for the variance report, print or export' : 'In progress · tap to count, print the sheet or import counts'}'),
                    isThreeLine: true,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Chip(
                          label: Text(t['status'] == 'posted' ? 'Posted' : 'In progress'),
                          backgroundColor: t['status'] == 'posted' ? const Color(0xFFDDF3E6) : const Color(0xFFFFF1CC)),
                      if (t['status'] != 'posted')
                        IconButton(
                            tooltip: 'Delete this batch',
                            onPressed: () => _delete(t),
                            icon: const Icon(Icons.delete_outline, color: Brand.red)),
                    ]),
                  ),
              ]),
      ),
    ]);
  }
}

class _StocktakeEditor extends StatefulWidget {
  const _StocktakeEditor({required this.take, this.printOnOpen = false, this.printWithValues = false});
  final Map<String, dynamic> take;
  final bool printOnOpen, printWithValues;

  @override
  State<_StocktakeEditor> createState() => _StocktakeEditorState();
}

class _StocktakeEditorState extends State<_StocktakeEditor> {
  List<Map<String, dynamic>> _lines = [];
  final _ctrl = <String, TextEditingController>{};
  bool _loading = true;
  bool _busy = false;
  late bool _posted = widget.take['status'] == 'posted';
  String _search = '';
  String _filter = 'all'; // all, diff, open
  bool _autoPrinted = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _ctrl.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _say(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Map<String, dynamic>? _item(dynamic id) => LocalStore.row('stock_items', id);

  // Counts typed while there is no connection to the server wait on this device and are sent later.
  String get _linesKey => 'stocktake_lines_${widget.take['id']}';
  String get _pendingKey => 'stocktake_pending_${widget.take['id']}';
  bool _offline = false;
  bool _notedLocal = false;

  Map<String, dynamic> _pending() {
    try {
      final v = LocalStore.getMeta(_pendingKey);
      return v is String ? Map<String, dynamic>.from(jsonDecode(v) as Map) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  Future<void> _setPending(Map<String, dynamic> m) => LocalStore.setMeta(_pendingKey, jsonEncode(m));

  /// Keeps the saved copy of this stock-take's lines up to date with a count.
  Future<void> _cacheCount(String itemId, double? v) async {
    try {
      final saved = LocalStore.getMeta(_linesKey);
      if (saved is! String) return;
      final rows = (jsonDecode(saved) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      for (final r in rows) {
        if ('${r['stock_item_id']}' == itemId) r['counted_qty'] = v;
      }
      await LocalStore.setMeta(_linesKey, jsonEncode(rows));
    } catch (_) {}
  }

  Future<void> _load() async {
    List<Map<String, dynamic>>? rows;
    try {
      final r = await AppDb.from('stocktake_lines').select().eq('stocktake_id', widget.take['id']);
      rows = (r as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      _offline = false;
      try {
        await LocalStore.setMeta(_linesKey, jsonEncode(rows));
      } catch (_) {}
    } catch (e) {
      // No connection to the server: use the copy saved on this device.
      final saved = LocalStore.getMeta(_linesKey);
      if (saved is String) {
        try {
          rows = (jsonDecode(saved) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        } catch (_) {}
      }
      _offline = true;
      if (rows == null && mounted) _say(dbErrorText(e, 'This stock-take is not saved on this device yet. Open it once with a connection.'));
    }
    if (rows != null) {
      final note = widget.take['note'];
      _lines = rows.where((l) => _inBatch(note, '${l['stock_item_id']}', _item(l['stock_item_id']))).toList()
        ..sort((a, b) {
          final ia = _item(a['stock_item_id']), ib = _item(b['stock_item_id']);
          final c = _catOf(ia).compareTo(_catOf(ib));
          return c != 0 ? c : '${ia?['name']}'.compareTo('${ib?['name']}');
        });
      var pend = _pending();
      if (_posted && pend.isNotEmpty) {
        pend = {};
        await _setPending(pend);
      }
      if (!_offline && pend.isNotEmpty) {
        // Back online: send what was counted while offline.
        for (final id in pend.keys.toList()) {
          try {
            final t = '${pend[id]}'.trim();
            await AppDb.from('stocktake_lines')
                .update({'counted_qty': t.isEmpty ? null : double.tryParse(t)})
                .eq('stocktake_id', widget.take['id'])
                .eq('stock_item_id', id);
            pend.remove(id);
          } catch (_) {
            _offline = true;
            break;
          }
        }
        await _setPending(pend);
      }
      for (final c in _ctrl.values) {
        c.dispose();
      }
      _ctrl.clear();
      for (final l in _lines) {
        final id = '${l['stock_item_id']}';
        final text = pend.containsKey(id)
            ? '${pend[id]}'
            : (l['counted_qty'] == null ? '' : _q(l['counted_qty']));
        _ctrl[id] = TextEditingController(text: text);
      }
    }
    if (mounted) setState(() => _loading = false);
    if (widget.printOnOpen && !_autoPrinted && mounted && _lines.isNotEmpty) {
      _autoPrinted = true;
      _printSheet(withValues: widget.printWithValues);
    }
  }

  /// A paper count sheet for this batch. Without values it is a blind count.
  Future<void> _printSheet({required bool withValues}) async {
    final rows = [
      for (final l in _lines)
        SheetRow(_catOf(_item(l['stock_item_id'])), '${_item(l['stock_item_id'])?['name'] ?? 'Unknown'}',
            '${_item(l['stock_item_id'])?['unit'] ?? ''}', _q(_expected(l)))
    ];
    await Printing.layoutPdf(
      name: 'Stock-count-sheet',
      onLayout: (f) => stocktakeSheetPdf(format: f, batch: _batchLabel(widget.take['note']), rows: rows, withValues: withValues),
    );
  }

  double? _countOf(Map<String, dynamic> l) =>
      _posted ? (l['counted_qty'] == null ? null : n(l['counted_qty']).toDouble()) : _counted(l);

  double _costOf(Map<String, dynamic> l) => n(_posted ? l['unit_cost'] : _item(l['stock_item_id'])?['avg_cost']).toDouble();

  /// The batch as a spreadsheet. While counting: fill in the Counted column and import it back
  /// ([withSystem] false leaves out the system quantity for a blind count). After posting it is the
  /// full report: system quantity, counted, difference and its value.
  Future<void> _exportCsv({bool withSystem = true}) async {
    final head = ['Item ID', 'Category', 'Item', 'Unit', if (withSystem || _posted) 'System quantity', 'Counted'];
    if (_posted) head.addAll(['Difference', 'Unit cost', 'Value of difference']);
    final rows = <List<Object?>>[
      head,
      for (final l in _lines)
        () {
          final c = _countOf(l);
          final exp = _expected(l);
          return <Object?>[
            l['stock_item_id'],
            _catOf(_item(l['stock_item_id'])),
            _item(l['stock_item_id'])?['name'] ?? '',
            _item(l['stock_item_id'])?['unit'] ?? '',
            if (withSystem || _posted) _q(exp),
            c == null ? '' : _q(c),
            if (_posted) ...[
              c == null ? '' : _q(c - exp),
              _costOf(l).toStringAsFixed(4),
              c == null ? '' : ((c - exp) * _costOf(l)).toStringAsFixed(2),
            ],
          ];
        }(),
    ];
    final day = '${widget.take['created_at']}'.length >= 10 ? '${widget.take['created_at']}'.substring(0, 10) : 'batch';
    await downloadBytes(_posted ? 'Stock-take-report-$day.csv' : 'Stock-count-$day.csv', TableFile.csv(rows), 'text/csv');
    _say(_posted
        ? '${_lines.length} items exported.'
        : '${_lines.length} items exported. Fill in the Counted column, then use Import counts.');
  }

  /// The posted batch on paper: what the system expected, what was counted and the difference.
  Future<void> _printReport() async {
    final rows = <ReportRow>[];
    var over = 0.0, short = 0.0;
    for (final l in _lines) {
      final c = _countOf(l);
      final exp = _expected(l);
      final value = c == null ? 0.0 : (c - exp) * _costOf(l);
      if (value > 0) over += value;
      if (value < 0) short += -value;
      rows.add(ReportRow(_catOf(_item(l['stock_item_id'])), '${_item(l['stock_item_id'])?['name'] ?? 'Unknown'}',
          '${_item(l['stock_item_id'])?['unit'] ?? ''}', _q(exp), c == null ? '' : _q(c),
          c == null ? '' : '${c - exp > 0 ? '+' : ''}${_q(c - exp)}', c == null ? '' : money(value)));
    }
    final day = '${widget.take['created_at']}'.length >= 10 ? '${widget.take['created_at']}'.substring(0, 10) : '';
    await Printing.layoutPdf(
      name: 'Stock-take-report',
      onLayout: (f) => stocktakeReportPdf(
        format: f,
        batch: _batchLabel(widget.take['note']),
        date: day,
        rows: rows,
        summary: 'Counted ${rows.where((r) => r.counted.isNotEmpty).length} of ${rows.length} items. '
            'Surplus ${money(over)}  ·  Shortage ${money(short)}  ·  Net ${money(over - short)}',
      ),
    );
  }

  /// Reads the Counted column of an exported batch (CSV or Excel) and fills in the counts.
  Future<void> _importCsv() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: const ['csv', 'xlsx', 'txt'], withData: true);
    final f = res?.files.single;
    if (f == null || f.bytes == null) return;
    List<List<String>> table;
    try {
      table = TableFile.read(f.bytes!, f.name);
    } catch (e) {
      _say(e is FormatException ? e.message : 'That file could not be read: $e');
      return;
    }
    String norm(String v) => v.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (table.length < 2) {
      _say('That file has no rows under the headings.');
      return;
    }
    final head = table.first.map(norm).toList();
    int col(List<String> names) => head.indexWhere(names.contains);
    final idCol = col(['itemid', 'id']);
    final nameCol = col(['item', 'name', 'itemname', 'product']);
    final catCol = col(['category']);
    final cntCol = col(['counted', 'count', 'countedquantity', 'countedqty', 'qtycounted']);
    if (cntCol < 0 || (idCol < 0 && nameCol < 0)) {
      _say('The file needs the headings Item and Counted (or Item ID and Counted). Use Export CSV to get the layout.');
      return;
    }
    final byId = {for (final l in _lines) '${l['stock_item_id']}': l};
    final byName = <String, Map<String, dynamic>>{
      for (final l in _lines) '${norm(_catOf(_item(l['stock_item_id'])))}|${norm('${_item(l['stock_item_id'])?['name']}')}': l,
      for (final l in _lines) '|${norm('${_item(l['stock_item_id'])?['name']}')}': l,
    };
    var applied = 0, blank = 0;
    final notFound = <String>[], badNumber = <String>[];
    final touched = <Map<String, dynamic>>[];
    for (final r in table.skip(1)) {
      String at(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
      if (r.every((c) => c.trim().isEmpty)) continue;
      final raw = at(cntCol);
      Map<String, dynamic>? line = idCol >= 0 ? byId[at(idCol)] : null;
      line ??= nameCol >= 0 ? (byName['${norm(at(catCol))}|${norm(at(nameCol))}'] ?? byName['|${norm(at(nameCol))}']) : null;
      if (line == null) {
        notFound.add(at(nameCol).isNotEmpty ? at(nameCol) : at(idCol));
        continue;
      }
      if (raw.isEmpty) {
        blank++;
        continue;
      }
      final v = double.tryParse(raw.replaceAll(' ', '').replaceAll(',', '.'));
      if (v == null || v < 0) {
        badNumber.add('${_item(line['stock_item_id'])?['name']}: "$raw"');
        continue;
      }
      _ctrl['${line['stock_item_id']}']?.text = _q(v);
      touched.add(line);
      applied++;
    }
    if (mounted) setState(() {});
    for (final l in touched) {
      await _saveLine(l);
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Counts imported'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$applied counts filled in from ${f.name}.'),
            if (blank > 0) Text('$blank items had no count and were left as they were.'),
            if (notFound.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Not in this batch, skipped (${notFound.length}): ${notFound.take(8).join(', ')}${notFound.length > 8 ? ' ...' : ''}',
                  style: const TextStyle(color: Brand.red)),
            ],
            if (badNumber.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Not a number, skipped (${badNumber.length}): ${badNumber.take(8).join(', ')}${badNumber.length > 8 ? ' ...' : ''}',
                  style: const TextStyle(color: Brand.red)),
            ],
            const SizedBox(height: 8),
            const Text('Nothing is posted yet. Check the counts, then press Post and correct stock.'),
          ]),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  double? _counted(Map<String, dynamic> l) {
    final t = _ctrl['${l['stock_item_id']}']?.text.trim().replaceAll(',', '.') ?? '';
    return t.isEmpty ? null : double.tryParse(t);
  }

  /// While counting, compare with the live stock level; after posting, with the level frozen at posting.
  double _expected(Map<String, dynamic> l) =>
      _posted ? n(l['expected_qty']).toDouble() : n(_item(l['stock_item_id'])?['qty_on_hand']).toDouble();

  Future<void> _saveLine(Map<String, dynamic> l) async {
    final v = _counted(l);
    final id = '${l['stock_item_id']}';
    try {
      await AppDb.from('stocktake_lines')
          .update({'counted_qty': v})
          .eq('stocktake_id', widget.take['id'])
          .eq('stock_item_id', id);
      final p = _pending();
      if (p.remove(id) != null) await _setPending(p);
      await _cacheCount(id, v);
      if (_offline && mounted) setState(() => _offline = false);
    } on PostgrestException catch (e) {
      if (mounted) _say(e.message);
    } catch (_) {
      // No connection: keep the count on this device and send it later.
      final p = _pending();
      p[id] = v == null ? '' : '$v';
      await _setPending(p);
      await _cacheCount(id, v);
      if (mounted) {
        setState(() => _offline = true);
        if (!_notedLocal) {
          _notedLocal = true;
          _say('No connection to the server. Counts are kept on this device and sent when you open this batch with a connection.');
        }
      }
    }
  }

  /// Whole units module: a count with a fraction for an item counted in pieces.
  bool _badPieces(Map<String, dynamic> l) {
    if (!Modules.on(Modules.wholeUnits)) return false;
    final c = _counted(l);
    return c != null && c != c.roundToDouble() && isPieceUnit(_item(l['stock_item_id'])?['unit']);
  }

  Future<void> _post() async {
    final bad = _lines.where(_badPieces).toList();
    if (bad.isNotEmpty) {
      _say('Count whole pieces: ${bad.map((l) => _item(l['stock_item_id'])?['name'] ?? '').take(3).join(', ')} '
          '${bad.length > 3 ? 'and ${bad.length - 3} more ' : ''}have a fraction.');
      return;
    }
    final counted = _lines.where((l) => _counted(l) != null).length;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Post this stock-take?'),
        content: Text(
            '$counted of ${_lines.length} items were counted. Stock levels for the counted items will be changed to your counts. '
            'Items left blank are not changed. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep counting')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Post and correct stock')),
        ],
      ),
    );
    if (go != true) return;
    setState(() => _busy = true);
    try {
      for (final l in _lines) {
        await _saveLine(l);
      }
      if (_pending().isNotEmpty) {
        _say('Some counts could not be sent to the server. Connect and try again.');
        if (mounted) setState(() => _busy = false);
        return;
      }
      await AppDb.rpc('post_stocktake', params: {'p_id': widget.take['id']});
      await SyncService.instance.syncNow();
      _posted = true;
      await _load();
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    var varianceValue = 0.0;
    var over = 0.0, short = 0.0;
    var counted = 0, matched = 0;
    for (final l in _lines) {
      final c = _countOf(l);
      if (c == null) continue;
      counted++;
      final d = c - _expected(l);
      if (d.abs() < 0.0005) matched++;
      final v = d * _costOf(l);
      varianceValue += v;
      if (v > 0) over += v;
      if (v < 0) short += -v;
    }
    final shown = _lines.where((l) {
      final name = '${_item(l['stock_item_id'])?['name'] ?? ''}'.toLowerCase();
      if (_search.isNotEmpty && !name.contains(_search.toLowerCase())) return false;
      final c = _countOf(l);
      if (_filter == 'diff') return c != null && (c - _expected(l)).abs() > 0.0005;
      if (_filter == 'open') return c == null;
      return true;
    }).toList();

    Widget tile(String label, String value, {Color? color, String? sub}) => Container(
          width: 170,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: Brand.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: Brand.muted, fontSize: 12)),
            Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color ?? Brand.navy)),
            if (sub != null) Text(sub, style: TextStyle(color: Brand.muted, fontSize: 11)),
          ]),
        );
    final varColor = varianceValue.abs() < 0.005 ? Brand.green : (varianceValue < 0 ? Brand.red : Brand.amber);

    final toolbar = Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(
        width: 220,
        child: TextField(
          onChanged: (v) => setState(() => _search = v),
          decoration: const InputDecoration(hintText: 'Search items', prefixIcon: Icon(Icons.search), isDense: true),
        ),
      ),
      ChoiceChip(label: const Text('All'), selected: _filter == 'all', onSelected: (_) => setState(() => _filter = 'all')),
      ChoiceChip(label: const Text('Only differences'), selected: _filter == 'diff', onSelected: (_) => setState(() => _filter = 'diff')),
      ChoiceChip(label: const Text('Not counted'), selected: _filter == 'open', onSelected: (_) => setState(() => _filter = 'open')),
      if (_posted)
        OutlinedButton.icon(onPressed: _printReport, icon: const Icon(Icons.print_outlined, size: 18), label: const Text('Print report'))
      else
        PopupMenuButton<String>(
          tooltip: 'Print the count sheet',
          onSelected: (v) => _printSheet(withValues: v == 'values'),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'blank', child: Text('Blank sheet (no system quantities)')),
            PopupMenuItem(value: 'values', child: Text('Sheet with system quantities')),
          ],
          child: IgnorePointer(
              child: OutlinedButton.icon(
                  onPressed: () {}, icon: const Icon(Icons.print_outlined, size: 18), label: const Text('Print sheet'))),
        ),
      if (_posted)
        OutlinedButton.icon(onPressed: _exportCsv, icon: const Icon(Icons.download, size: 18), label: const Text('Export CSV'))
      else
        PopupMenuButton<String>(
          tooltip: 'Export the batch to Excel',
          onSelected: (v) => _exportCsv(withSystem: v == 'system'),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'blank', child: Text('Items only (blind count)')),
            PopupMenuItem(value: 'system', child: Text('With system quantities')),
          ],
          child: IgnorePointer(
              child: OutlinedButton.icon(
                  onPressed: () {}, icon: const Icon(Icons.download, size: 18), label: const Text('Export CSV'))),
        ),
      if (!_posted)
        OutlinedButton.icon(onPressed: _importCsv, icon: const Icon(Icons.upload_file, size: 18), label: const Text('Import counts')),
      if (!_posted)
        FilledButton(onPressed: _busy ? null : _post, child: Text(_busy ? 'Posting...' : 'Post and correct stock')),
    ]);

    return Scaffold(
      appBar: AppBar(title: Text(_posted ? 'Stock-take: system vs counted' : 'Stock-take: counting')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              if (_offline)
                Container(
                  width: double.infinity,
                  color: const Color(0xFFFFF4D6),
                  padding: const EdgeInsets.all(8),
                  child: Text(
                      _posted
                          ? 'No connection. Showing the copy saved on this device.'
                          : 'No connection to the server. You can keep counting, printing and importing: counts are kept on this device and sent when you open this batch with a connection. Posting needs the server.',
                      style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF7A4B00))),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Batch: ${_batchLabel(widget.take['note'])}',
                      style: TextStyle(fontWeight: FontWeight.w700, color: Brand.navy)),
                  const SizedBox(height: 8),
                  Wrap(spacing: 10, runSpacing: 10, children: [
                    tile('Items in batch', '${_lines.length}'),
                    tile('Counted', '$counted', sub: _lines.length - counted > 0 ? '${_lines.length - counted} still to count' : 'All counted'),
                    tile('Matched', '$matched', color: Brand.green),
                    tile('Surplus', money(over), color: over > 0 ? Brand.amber : null),
                    tile('Shortage', money(short), color: short > 0 ? Brand.red : null),
                    tile('Net variance', '${varianceValue >= 0 ? '+' : '-'}${money(varianceValue.abs())}', color: varColor),
                  ]),
                  const SizedBox(height: 10),
                  toolbar,
                ]),
              ),
              if (!_posted)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                  child: Text(
                      'Type what you counted. Counts save as you go, so you can stop and come back. Best done when the shop is closed, so sales do not move the stock while you count.',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                ),
              Expanded(child: _posted ? _reportTable(shown) : _countingList(shown)),
            ]),
    );
  }

  /// A posted batch: for every item what the system expected, what was counted, and the difference.
  Widget _reportTable(List<Map<String, dynamic>> shown) {
    if (shown.isEmpty) {
      return Center(child: Text('Nothing to show.', style: TextStyle(color: Brand.muted)));
    }
    return Scrollbar(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowHeight: 40,
            dataRowMinHeight: 38,
            dataRowMaxHeight: 46,
            columnSpacing: 28,
            columns: const [
              DataColumn(label: Text('Item', style: TextStyle(fontWeight: FontWeight.w700))),
              DataColumn(label: Text('Category', style: TextStyle(fontWeight: FontWeight.w700))),
              DataColumn(label: Text('Unit', style: TextStyle(fontWeight: FontWeight.w700))),
              DataColumn(label: Text('System (expected)', style: TextStyle(fontWeight: FontWeight.w700)), numeric: true),
              DataColumn(label: Text('Counted', style: TextStyle(fontWeight: FontWeight.w700)), numeric: true),
              DataColumn(label: Text('Difference', style: TextStyle(fontWeight: FontWeight.w700)), numeric: true),
              DataColumn(label: Text('Value', style: TextStyle(fontWeight: FontWeight.w700)), numeric: true),
            ],
            rows: [
              for (final l in shown)
                () {
                  final it = _item(l['stock_item_id']);
                  final c = _countOf(l);
                  final exp = _expected(l);
                  final d = c == null ? null : c - exp;
                  final v = d == null ? 0.0 : d * _costOf(l);
                  final col = d == null ? Brand.muted : (d.abs() < 0.0005 ? Brand.green : (d < 0 ? Brand.red : Brand.amber));
                  return DataRow(cells: [
                    DataCell(Text('${it?['name'] ?? 'Unknown'}', style: const TextStyle(fontWeight: FontWeight.w600))),
                    DataCell(Text(_catOf(it))),
                    DataCell(Text('${it?['unit'] ?? ''}')),
                    DataCell(Text(_q(exp))),
                    DataCell(Text(c == null ? 'Not counted' : _q(c), style: TextStyle(fontWeight: FontWeight.w700, color: c == null ? Brand.muted : null))),
                    DataCell(Text(d == null ? '' : (d.abs() < 0.0005 ? 'OK' : '${d > 0 ? '+' : ''}${_q(d)}'),
                        style: TextStyle(fontWeight: FontWeight.w700, color: col))),
                    DataCell(Text(d == null || d.abs() < 0.0005 ? '' : '${v > 0 ? '+' : '-'}${money(v.abs())}',
                        style: TextStyle(fontWeight: FontWeight.w700, color: col))),
                  ]);
                }(),
            ],
          ),
        ),
      ),
    );
  }

  /// While counting: a row per item with a box to type the count.
  Widget _countingList(List<Map<String, dynamic>> shown) {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: shown.length,
      itemBuilder: (context, i) {
        final l = shown[i];
        final it = _item(l['stock_item_id']);
        final c = _countOf(l);
        final exp = _expected(l);
        final diff = c == null ? null : c - exp;
        final cost = _costOf(l);
        final first = i == 0 || _catOf(_item(shown[i - 1]['stock_item_id'])) != _catOf(it);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (first)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Text(_catOf(it), style: TextStyle(fontWeight: FontWeight.w800, color: Brand.navy)),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${it?['name'] ?? 'Unknown'}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('System: ${_q(exp)} ${it?['unit'] ?? ''}', style: TextStyle(color: Brand.muted, fontSize: 12)),
                ]),
              ),
              SizedBox(
                width: 120,
                child: Focus(
                  onFocusChange: (has) {
                    if (!has) _saveLine(l);
                  },
                  child: TextField(
                    controller: _ctrl['${l['stock_item_id']}'],
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Count',
                        suffixText: '${it?['unit'] ?? ''}',
                        errorText: _badPieces(l) ? 'Whole pieces' : null),
                  ),
                ),
              ),
              SizedBox(
                width: 150,
                child: Text(
                    diff == null || diff.abs() < 0.0005
                        ? (diff == null ? '' : 'OK')
                        : '${diff > 0 ? '+' : ''}${_q(diff)} (${diff > 0 ? '+' : '-'}${money((diff * cost).abs())})',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: diff == null || diff.abs() < 0.0005 ? Brand.green : (diff < 0 ? Brand.red : Brand.amber))),
              ),
            ]),
          ),
        ]);
      },
    );
  }
}

class _BatchChoice {
  _BatchChoice(this.label, this.ids, this.printBlank, this.withValues);
  final String label;
  final Set<String>? ids; // null = every item
  final bool printBlank, withValues;
}

/// Choose what a stock-take batch covers: every item, whole categories (including "Other"), or
/// single items picked one by one.
class _BatchDialog extends StatefulWidget {
  const _BatchDialog();

  @override
  State<_BatchDialog> createState() => _BatchDialogState();
}

class _BatchDialogState extends State<_BatchDialog> {
  late final Map<String, List<Map<String, dynamic>>> _byCat;
  final _picked = <String>{};
  final _open = <String>{};
  bool _withValues = false;

  @override
  void initState() {
    super.initState();
    final items = LocalStore.rows('stock_items').where((i) => i['active'] != false).toList()
      ..sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final i in items) {
      grouped.putIfAbsent(_catOf(i), () => []).add(i);
    }
    final keys = grouped.keys.toList()..sort();
    _byCat = {for (final k in keys) k: grouped[k]!};
  }

  int get _total => _byCat.values.fold(0, (s, l) => s + l.length);
  Set<String> _idsOf(String cat) => {for (final i in _byCat[cat]!) '${i['id']}'};

  /// "Dairy, Produce" when whole categories were ticked, otherwise "12 selected items".
  String get _label {
    final whole = <String>[];
    var rest = Set<String>.of(_picked);
    for (final c in _byCat.keys) {
      final ids = _idsOf(c);
      if (ids.isNotEmpty && ids.every(_picked.contains)) {
        whole.add(c);
        rest = rest.difference(ids);
      }
    }
    final parts = [...whole, if (rest.isNotEmpty) '${rest.length} other item${rest.length == 1 ? '' : 's'}'];
    return parts.join(', ');
  }

  _BatchChoice _choice(bool print) {
    final all = _picked.isEmpty || _picked.length == _total;
    return _BatchChoice(all ? 'All items' : _label, all ? null : {..._picked}, print, _withValues);
  }

  @override
  Widget build(BuildContext context) {
    final count = _picked.isEmpty ? _total : _picked.length;
    return AlertDialog(
      title: const Text('New stock-take batch'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Tick whole categories, or open a category to pick single items. Leave everything unticked to count every item.'),
          const SizedBox(height: 6),
          Row(children: [
            TextButton.icon(
                onPressed: () => setState(() {
                      for (final c in _byCat.keys) {
                        _picked.addAll(_idsOf(c));
                      }
                    }),
                icon: const Icon(Icons.select_all, size: 18),
                label: const Text('Select all')),
            TextButton.icon(
                onPressed: () => setState(_picked.clear), icon: const Icon(Icons.deselect, size: 18), label: const Text('Clear')),
          ]),
          Flexible(
            child: SingleChildScrollView(
              child: Column(children: [
                for (final c in _byCat.keys)
                  Builder(builder: (_) {
                    final ids = _idsOf(c);
                    final have = ids.where(_picked.contains).length;
                    final open = _open.contains(c);
                    return Column(children: [
                      Row(children: [
                        Checkbox(
                          tristate: true,
                          value: have == 0 ? false : (have == ids.length ? true : null),
                          onChanged: (_) => setState(() => have == ids.length ? _picked.removeAll(ids) : _picked.addAll(ids)),
                        ),
                        Expanded(
                          child: InkWell(
                            onTap: () => setState(() => open ? _open.remove(c) : _open.add(c)),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Row(children: [
                                Expanded(
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                    Text(c, style: const TextStyle(fontWeight: FontWeight.w600)),
                                    Text(have == 0 ? '${ids.length} items' : '$have of ${ids.length} items ticked',
                                        style: TextStyle(color: Brand.muted, fontSize: 12)),
                                  ]),
                                ),
                                Icon(open ? Icons.expand_less : Icons.expand_more),
                              ]),
                            ),
                          ),
                        ),
                      ]),
                      if (open)
                        for (final i in _byCat[c]!)
                          Padding(
                            padding: const EdgeInsets.only(left: 36),
                            child: CheckboxListTile(
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                              value: _picked.contains('${i['id']}'),
                              title: Text('${i['name']}'),
                              subtitle: Text('${i['unit'] ?? ''}'),
                              onChanged: (v) => setState(() => v == true ? _picked.add('${i['id']}') : _picked.remove('${i['id']}')),
                            ),
                          ),
                    ]);
                  }),
              ]),
            ),
          ),
          const SizedBox(height: 6),
          Text(_picked.isEmpty || _picked.length == _total ? 'Every item: $_total' : 'This batch: $count items',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _withValues,
            onChanged: (v) => setState(() => _withValues = v == true),
            title: const Text('Show system (expected) quantities on the printed sheet'),
            subtitle: const Text('Leave off for a blind count.'),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        OutlinedButton(onPressed: () => Navigator.pop(context, _choice(true)), child: const Text('Start and print sheet')),
        FilledButton(onPressed: () => Navigator.pop(context, _choice(false)), child: const Text('Start counting')),
      ],
    );
  }
}
