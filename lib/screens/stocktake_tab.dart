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

/// A batch is a stock-take limited to some categories. The categories are kept in the stock-take's
/// note as "Batch: Dairy; Produce". No note (older stock-takes) means every item.
const _batchPrefix = 'Batch: ';

Set<String>? _batchCats(dynamic note) {
  final t = '${note ?? ''}';
  if (!t.startsWith(_batchPrefix)) return null;
  final rest = t.substring(_batchPrefix.length).trim();
  if (rest.isEmpty || rest == 'All items') return null;
  return rest.split(';').map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
}

String _batchLabel(dynamic note) {
  final c = _batchCats(note);
  return c == null ? 'All items' : (c.toList()..sort()).join(', ');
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

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final rows = await AppDb.from('stocktakes').select().order('created_at', ascending: false).limit(30);
      _list = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      if (mounted) _say(dbErrorText(e, 'Stock-takes need an internet connection.'));
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _start() async {
    final cats = <String>{for (final i in LocalStore.rows('stock_items')) if (i['active'] != false) _catOf(i)}.toList()..sort();
    final pick = await showDialog<_BatchChoice>(context: context, builder: (_) => _BatchDialog(categories: cats));
    if (pick == null || !mounted) return;
    try {
      final note = pick.categories == null ? null : '$_batchPrefix${(pick.categories!.toList()..sort()).join('; ')}';
      final id = await AppDb.rpc('start_stocktake', params: {'p_note': note});
      await _load();
      final t = _list.firstWhere((e) => e['id'] == id, orElse: () => {'id': id, 'status': 'draft', 'note': note});
      if (!mounted) return;
      await _open(t, printBlank: pick.printBlank);
    } on PostgrestException catch (e) {
      _say(e.message);
    } catch (e) {
      _say(dbErrorText(e, 'This needs an internet connection.'));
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

  Future<void> _open(Map<String, dynamic> t, {bool printBlank = false}) async {
    await Navigator.of(context).push(
        MaterialPageRoute(fullscreenDialog: true, builder: (_) => _StocktakeEditor(take: t, printBlankOnOpen: printBlank)));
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
  const _StocktakeEditor({required this.take, this.printBlankOnOpen = false});
  final Map<String, dynamic> take;
  final bool printBlankOnOpen;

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
  bool _onlyDiff = false;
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

  Future<void> _load() async {
    try {
      final rows = await AppDb.from('stocktake_lines').select().eq('stocktake_id', widget.take['id']);
      _lines = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList()
        ..sort((a, b) {
          final ia = _item(a['stock_item_id']), ib = _item(b['stock_item_id']);
          final c = '${ia?['category']}'.compareTo('${ib?['category']}');
          return c != 0 ? c : '${ia?['name']}'.compareTo('${ib?['name']}');
        });
      // A batch counts only its categories; the other items are left alone when posting.
      final cats = _batchCats(widget.take['note']);
      if (cats != null) _lines = _lines.where((l) => cats.contains(_catOf(_item(l['stock_item_id'])))).toList();
      for (final l in _lines) {
        _ctrl['${l['stock_item_id']}'] =
            TextEditingController(text: l['counted_qty'] == null ? '' : _q(l['counted_qty']));
      }
    } catch (e) {
      if (mounted) _say(dbErrorText(e, 'This needs an internet connection.'));
    }
    if (mounted) setState(() => _loading = false);
    if (widget.printBlankOnOpen && !_autoPrinted && mounted && _lines.isNotEmpty) {
      _autoPrinted = true;
      _printSheet(withValues: false);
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

  /// The batch as a spreadsheet: fill in the Counted column and import it back.
  Future<void> _exportCsv() async {
    final rows = <List<Object?>>[
      ['Item ID', 'Category', 'Item', 'Unit', 'System quantity', 'Counted'],
      for (final l in _lines)
        [
          l['stock_item_id'],
          _catOf(_item(l['stock_item_id'])),
          _item(l['stock_item_id'])?['name'] ?? '',
          _item(l['stock_item_id'])?['unit'] ?? '',
          _q(_expected(l)),
          _posted ? (l['counted_qty'] == null ? '' : _q(l['counted_qty'])) : (_counted(l) == null ? '' : _q(_counted(l))),
        ],
    ];
    final day = '${widget.take['created_at']}'.length >= 10 ? '${widget.take['created_at']}'.substring(0, 10) : 'batch';
    await downloadBytes('Stock-count-$day.csv', TableFile.csv(rows), 'text/csv');
    _say('${_lines.length} items exported. Fill in the Counted column, then use Import counts.');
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
    try {
      await AppDb.from('stocktake_lines')
          .update({'counted_qty': _counted(l)})
          .eq('stocktake_id', widget.take['id'])
          .eq('stock_item_id', l['stock_item_id']);
    } catch (_) {
      if (mounted) _say('Could not save that count. Check the database connection.');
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
    for (final l in _lines) {
      final c = _posted ? (l['counted_qty'] == null ? null : n(l['counted_qty']).toDouble()) : _counted(l);
      if (c != null) varianceValue += (c - _expected(l)) * n(_posted ? l['unit_cost'] : _item(l['stock_item_id'])?['avg_cost']);
    }
    final shown = _lines.where((l) {
      final name = '${_item(l['stock_item_id'])?['name'] ?? ''}'.toLowerCase();
      if (_search.isNotEmpty && !name.contains(_search.toLowerCase())) return false;
      if (_onlyDiff) {
        final c = _posted ? (l['counted_qty'] == null ? null : n(l['counted_qty']).toDouble()) : _counted(l);
        return c != null && (c - _expected(l)).abs() > 0.0005;
      }
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(title: Text(_posted ? 'Stock-take: variance report' : 'Stock-take: counting')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  SizedBox(
                    width: 240,
                    child: TextField(
                      onChanged: (v) => setState(() => _search = v),
                      decoration: const InputDecoration(hintText: 'Search items', prefixIcon: Icon(Icons.search), isDense: true),
                    ),
                  ),
                  FilterChip(
                      label: const Text('Only differences'),
                      selected: _onlyDiff,
                      onSelected: (v) => setState(() => _onlyDiff = v)),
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
                  OutlinedButton.icon(onPressed: _exportCsv, icon: const Icon(Icons.download, size: 18), label: const Text('Export CSV')),
                  if (!_posted)
                    OutlinedButton.icon(onPressed: _importCsv, icon: const Icon(Icons.upload_file, size: 18), label: const Text('Import counts')),
                  Text(
                      'Variance ${varianceValue >= 0 ? '+' : '-'}${money(varianceValue.abs())}',
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          color: varianceValue.abs() < 0.005 ? Brand.green : (varianceValue < 0 ? Brand.red : Brand.amber))),
                  if (!_posted)
                    FilledButton(onPressed: _busy ? null : _post, child: Text(_busy ? 'Posting...' : 'Post and correct stock')),
                ]),
              ),
              if (!_posted)
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                      'Type what you counted. Counts save as you go, so you can stop and come back. Best done when the shop is closed, so sales do not move the stock while you count.',
                      style: TextStyle(color: Brand.muted, fontSize: 12)),
                ),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: shown.length,
                  itemBuilder: (context, i) {
                    final l = shown[i];
                    final it = _item(l['stock_item_id']);
                    final c = _posted ? (l['counted_qty'] == null ? null : n(l['counted_qty']).toDouble()) : _counted(l);
                    final exp = _expected(l);
                    final diff = c == null ? null : c - exp;
                    final cost = n(_posted ? l['unit_cost'] : it?['avg_cost']);
                    final first = i == 0 || _item(shown[i - 1]['stock_item_id'])?['category'] != it?['category'];
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (first)
                        Padding(
                          padding: const EdgeInsets.only(top: 10, bottom: 4),
                          child: Text('${it?['category'] ?? 'Other'}',
                              style: TextStyle(fontWeight: FontWeight.w800, color: Brand.navy)),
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
                            child: _posted
                                ? Text(c == null ? 'Not counted' : '${_q(c)} ${it?['unit'] ?? ''}', textAlign: TextAlign.right)
                                : Focus(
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
                ),
              ),
            ]),
    );
  }
}


class _BatchChoice {
  _BatchChoice(this.categories, this.printBlank);
  final Set<String>? categories; // null = every item
  final bool printBlank;
}

/// Choose what a stock-take batch covers: every item, or some categories (including "Other").
class _BatchDialog extends StatefulWidget {
  const _BatchDialog({required this.categories});
  final List<String> categories;

  @override
  State<_BatchDialog> createState() => _BatchDialogState();
}

class _BatchDialogState extends State<_BatchDialog> {
  final _picked = <String>{};

  int _itemsIn(Set<String>? cats) => LocalStore.rows('stock_items')
      .where((i) => i['active'] != false && (cats == null || cats.contains(_catOf(i))))
      .length;

  @override
  Widget build(BuildContext context) {
    final all = _picked.isEmpty;
    return AlertDialog(
      title: const Text('New stock-take batch'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Choose the categories to count in this batch. Leave all unticked to count every item.'),
          const SizedBox(height: 8),
          Flexible(
            child: SingleChildScrollView(
              child: Column(children: [
                for (final c in widget.categories)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: _picked.contains(c),
                    title: Text(c),
                    subtitle: Text('${_itemsIn({c})} items'),
                    onChanged: (v) => setState(() => v == true ? _picked.add(c) : _picked.remove(c)),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 6),
          Text(all ? 'Every item: ${_itemsIn(null)}' : 'This batch: ${_itemsIn(_picked)} items',
              style: const TextStyle(fontWeight: FontWeight.w700)),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        OutlinedButton(
            onPressed: () => Navigator.pop(context, _BatchChoice(all ? null : {..._picked}, true)),
            child: const Text('Start and print blank sheet')),
        FilledButton(
            onPressed: () => Navigator.pop(context, _BatchChoice(all ? null : {..._picked}, false)),
            child: const Text('Start counting')),
      ],
    );
  }
}
