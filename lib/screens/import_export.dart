import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../data/table_file.dart';
import '../modules/modules.dart';
import '../receipt/download_file.dart';
import '../theme.dart';

/// One column the import understands: the field it fills and the headings it recognises.
class _Col {
  const _Col(this.field, this.label, this.aliases, {this.required = false, this.example = ''});
  final String field;
  final String label;
  final List<String> aliases;
  final bool required;
  final String example;
}

class _Kind {
  const _Kind(this.table, this.title, this.cols, this.examples);
  final String table;
  final String title;
  final List<_Col> cols;
  final List<List<String>> examples;
}

final _kinds = <String, _Kind>{
  'products': const _Kind('products', 'Menu items', [
    _Col('category', 'Category', ['category', 'cat', 'group', 'department', 'menu'], required: true),
    _Col('name', 'Name', ['name', 'item', 'product', 'itemname', 'productname', 'menuitem'], required: true),
    _Col('price', 'Price', ['price', 'sellingprice', 'sellprice', 'priceinclvat', 'pricevatincl', 'amount', 'rand'], required: true),
    _Col('description', 'Description', ['description', 'desc', 'details']),
    _Col('vat_type', 'VAT', ['vat', 'vattype', 'tax', 'vatrate']),
    _Col('send_to_kitchen', 'Kitchen', ['kitchen', 'sendtokitchen', 'gotokitchen', 'tokitchen']),
    _Col('active', 'Active', ['active', 'enabled', 'onmenu', 'show']),
    _Col('barcode', 'Barcode', ['barcode', 'ean', 'sku', 'plu', 'code']),
    _Col('allergens', 'Allergens', ['allergens', 'allergen', 'allergies']),
  ], [
    ['Burgers', 'Cheese burger', '75.00', '150g beef patty with cheddar', 'standard', 'yes', 'yes', '', 'gluten, dairy'],
    ['Drinks', 'Soft drink 330ml', '25.00', '', 'standard', 'no', 'yes', '6001234567890', ''],
  ]),
  'stock_items': const _Kind('stock_items', 'Stock items', [
    _Col('name', 'Name', ['name', 'item', 'stockitem', 'ingredient', 'product'], required: true),
    _Col('unit', 'Unit', ['unit', 'uom', 'measure'], required: true),
    _Col('category', 'Category', ['category', 'cat', 'group'], required: true),
    _Col('avg_cost', 'Cost per unit (excl. VAT)', ['cost', 'costperunit', 'unitcost', 'costexclvat', 'price', 'avgcost']),
    _Col('min_level', 'Minimum level', ['min', 'minlevel', 'minimum', 'reorderlevel', 'reorder']),
    _Col('supplier', 'Supplier', ['supplier', 'vendor']),
    _Col('vat_type', 'VAT', ['vat', 'vattype', 'tax']),
    _Col('purchase_unit', 'Pack unit', ['packunit', 'purchaseunit', 'case', 'pack']),
    _Col('purchase_factor', 'Units per pack', ['packsize', 'unitsperpack', 'perpack', 'purchasefactor', 'casesize']),
  ], [
    ['Beef patty 150g', 'pc', 'Meat', '18.50', '40', 'Meat Co', 'standard', 'box', '24'],
    ['Cheddar cheese', 'kg', 'Dairy', '95.00', '2', 'Dairy Fresh', 'standard', '', ''],
  ]),
  'suppliers': const _Kind('suppliers', 'Suppliers', [
    _Col('name', 'Name', ['name', 'supplier', 'company', 'suppliername'], required: true),
    _Col('contact_person', 'Contact person', ['contact', 'contactperson', 'rep']),
    _Col('phone', 'Phone', ['phone', 'tel', 'telephone', 'cell', 'mobile']),
    _Col('email', 'Email', ['email', 'mail', 'emailaddress']),
    _Col('address', 'Address', ['address', 'physicaladdress']),
    _Col('vat_no', 'VAT number', ['vatnumber', 'vatno', 'vatreg', 'vat']),
    _Col('account_ref', 'Our account number', ['account', 'accountnumber', 'accountno', 'ouraccount', 'accountref']),
    _Col('terms_days', 'Payment terms (days)', ['terms', 'termsdays', 'paymentterms', 'days']),
    _Col('bank_details', 'Bank details', ['bank', 'bankdetails', 'banking']),
    _Col('notes', 'Notes', ['notes', 'note', 'comments']),
  ], [
    ['Meat Co', 'Sipho', '011 555 0101', 'orders@meatco.co.za', '12 Main Rd', '4123456789', 'DRZ001', '30', '', ''],
  ]),
};

String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// Import from Excel/CSV, or export to CSV: menu items, stock items and suppliers.
/// Everything is saved on this till first and sent with the normal sync, so it works offline.
class ImportExportScreen extends StatefulWidget {
  const ImportExportScreen({super.key, this.kind = 'products'});
  final String kind;

  static Future<void> open(BuildContext context, {String kind = 'products'}) => Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => ImportExportScreen(kind: kind)));

  @override
  State<ImportExportScreen> createState() => _ImportExportScreenState();
}

class _Row {
  _Row(this.line, this.values);
  final int line;
  final Map<String, String> values;
  String status = 'new'; // new, update, same, error
  String detail = '';
  Map<String, dynamic>? existing;
  Map<String, dynamic> changes = {};
}

class _ImportExportScreenState extends State<ImportExportScreen> {
  late String _kind = widget.kind;
  List<_Row>? _rows;
  String? _file;
  String? _msg;
  bool _err = false;
  bool _busy = false;
  List<String> _unknownHeadings = [];

  _Kind get _k => _kinds[_kind]!;

  void _say(String m, {bool error = false}) => setState(() {
        _msg = m;
        _err = error;
      });

  /// Columns this database can store (newer columns only where the store database has them).
  bool _hasField(String field) {
    if (_kind == 'products' && (field == 'barcode' || field == 'allergens')) {
      final rows = LocalStore.rows('products');
      return DbProfiles.isPostgres || (rows.isNotEmpty && rows.first.containsKey(field));
    }
    if (_kind == 'products' && field == 'send_to_kitchen') return Modules.available;
    return true;
  }

  Future<void> _template() async {
    final cols = _k.cols.where((c) => _hasField(c.field)).toList();
    final idx = [for (final c in cols) _k.cols.indexOf(c)];
    final rows = <List<Object?>>[
      [for (final c in cols) c.label],
      for (final e in _k.examples) [for (final i in idx) i < e.length ? e[i] : ''],
    ];
    await downloadBytes('RestoPOS ${_k.title} template.csv', TableFile.csv(rows), 'text/csv');
  }

  Future<void> _export() async {
    final cols = _k.cols.where((c) => _hasField(c.field)).toList();
    final cats = {for (final c in LocalStore.rows('categories')) c['id']: c['name']};
    final sups = {for (final s in LocalStore.rows('suppliers')) s['id']: s['name']};
    final data = LocalStore.rows(_k.table)..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    String cell(Map<String, dynamic> r, String f) {
      switch (f) {
        case 'category':
          return _kind == 'products' ? '${cats[r['category_id']] ?? ''}' : '${r['category'] ?? ''}';
        case 'supplier':
          return '${sups[r['supplier_id']] ?? ''}';
        case 'send_to_kitchen':
        case 'active':
          return r[f] == false ? 'no' : 'yes';
        case 'allergens':
          final v = r[f];
          return v is List ? v.join(', ') : '${v ?? ''}';
        default:
          return r[f] == null ? '' : '${r[f]}';
      }
    }

    final rows = <List<Object?>>[
      [for (final c in cols) c.label],
      for (final r in data) [for (final c in cols) cell(r, c.field)],
    ];
    await downloadBytes('RestoPOS ${_k.title}.csv', TableFile.csv(rows), 'text/csv');
    _say('${data.length} ${_k.title.toLowerCase()} exported.');
  }

  Future<void> _pick() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: const ['xlsx', 'csv', 'txt'], withData: true);
    final f = res?.files.single;
    if (f == null || f.bytes == null) return;
    try {
      final table = TableFile.read(f.bytes!, f.name);
      if (table.length < 2) {
        _say('That file has no rows under the headings.', error: true);
        return;
      }
      _file = f.name;
      _check(table);
    } catch (e) {
      _say(e is FormatException ? e.message : 'That file could not be read: $e', error: true);
    }
  }

  void _check(List<List<String>> table) {
    final head = table.first.map(_norm).toList();
    final colOf = <String, int>{};
    final unknown = <String>[];
    for (var i = 0; i < head.length; i++) {
      final h = head[i];
      if (h.isEmpty) continue;
      final match = _k.cols.where((c) => _norm(c.label) == h || c.aliases.contains(h)).toList();
      if (match.isEmpty || colOf.containsKey(match.first.field)) {
        unknown.add(table.first[i]);
      } else {
        colOf[match.first.field] = i;
      }
    }
    final missing = _k.cols.where((c) => c.required && !colOf.containsKey(c.field)).map((c) => c.label).toList();
    if (missing.isNotEmpty) {
      _say('The first row must have the headings ${missing.join(', ')}. Download the template to see the layout.', error: true);
      setState(() => _rows = null);
      return;
    }
    final rows = <_Row>[];
    for (var r = 1; r < table.length; r++) {
      final line = table[r];
      rows.add(_Row(r + 1, {
        for (final e in colOf.entries) e.key: e.value < line.length ? line[e.value].trim() : '',
      }));
    }
    _validate(rows);
    setState(() {
      _rows = rows;
      _unknownHeadings = unknown;
      _msg = null;
    });
  }

  static double? _num(String s) {
    final t = s.replaceAll(RegExp(r'[R\s]'), '').replaceAll(',', '.');
    if (t.isEmpty) return null;
    // "1.234.50" from a thousands separator: keep the last dot only.
    final parts = t.split('.');
    final fixed = parts.length > 2 ? '${parts.sublist(0, parts.length - 1).join()}.${parts.last}' : t;
    return double.tryParse(fixed);
  }

  static bool? _yes(String s) {
    final t = s.trim().toLowerCase();
    if (t.isEmpty) return null;
    if (const ['yes', 'y', 'true', '1', 'on', 'ja'].contains(t)) return true;
    if (const ['no', 'n', 'false', '0', 'off', 'nee'].contains(t)) return false;
    return null;
  }

  static String? _vat(String s) {
    final t = s.trim().toLowerCase();
    if (t.isEmpty || t == 'standard' || t == '15' || t == '15%' || t == 'std' || t == 's') return 'standard';
    if (t.startsWith('zero') || t == '0' || t == '0%' || t == 'z') return 'zero';
    if (t.startsWith('exempt') || t == 'e' || t == 'none') return 'exempt';
    return null;
  }

  void _validate(List<_Row> rows) {
    final existing = {for (final r in LocalStore.rows(_k.table)) '${r['name']}'.trim().toLowerCase(): r};
    final cats = {for (final c in LocalStore.rows('categories')) '${c['name']}'.trim().toLowerCase(): c};
    final sups = {for (final s in LocalStore.rows('suppliers')) '${s['name']}'.trim().toLowerCase(): s};
    final seen = <String>{};
    for (final row in rows) {
      final v = row.values;
      final name = v['name'] ?? '';
      String? err;
      final out = <String, dynamic>{};
      if (name.isEmpty) err = 'No name';
      if (err == null && !seen.add(name.toLowerCase())) err = 'The same name is in the file twice';
      if (err == null && name.length > 120) err = 'Name too long';
      if (err == null) {
        for (final c in _k.cols) {
          if (!v.containsKey(c.field) || !_hasField(c.field)) continue;
          final s = v[c.field]!;
          switch (c.field) {
            case 'name':
              out['name'] = name;
            case 'price':
              final p = _num(s);
              if (p == null || p < 0 || p > 1000000) {
                err = 'Price "$s" is not a number';
              } else {
                out['price'] = round2(p);
              }
            case 'avg_cost':
            case 'min_level':
            case 'purchase_factor':
              if (s.isEmpty) break;
              final p = _num(s);
              if (p == null || p < 0) {
                err = '${c.label} "$s" is not a number';
              } else if (c.field == 'purchase_factor' && p == 0) {
                err = 'Units per pack cannot be 0';
              } else {
                out[c.field] = p;
              }
            case 'terms_days':
              if (s.isEmpty) break;
              final d = int.tryParse(s);
              if (d == null || d < 0 || d > 365) {
                err = 'Payment terms "$s" must be a number of days';
              } else {
                out['terms_days'] = d;
              }
            case 'vat_type':
              final t = _vat(s);
              if (t == null) {
                err = 'VAT "$s" must be standard, zero or exempt';
              } else {
                out['vat_type'] = t;
              }
            case 'send_to_kitchen':
            case 'active':
              if (s.isEmpty) break;
              final b = _yes(s);
              if (b == null) {
                err = '${c.label} "$s" must be yes or no';
              } else {
                out[c.field] = b;
              }
            case 'allergens':
              out['allergens'] = s.isEmpty
                  ? <String>[]
                  : s.split(RegExp(r'[,;/]')).map((x) => x.trim().toLowerCase()).where((x) => x.isNotEmpty).toList();
            case 'category':
              if (s.isEmpty) {
                err = 'No category';
              } else {
                out['category'] = s;
              }
            case 'supplier':
              if (s.isEmpty) break;
              final sup = sups[s.toLowerCase()];
              if (sup == null) {
                err = 'Supplier "$s" not found (import suppliers first)';
              } else {
                out['supplier_id'] = sup['id'];
              }
            case 'unit':
              if (s.isEmpty) {
                err = 'No unit';
              } else {
                out['unit'] = s;
              }
            default:
              out[c.field] = s.isEmpty ? null : s;
          }
          if (err != null) break;
        }
      }
      if (err != null) {
        row.status = 'error';
        row.detail = err;
        continue;
      }
      final ex = existing[name.toLowerCase()];
      row.existing = ex;
      if (ex == null) {
        row.status = 'new';
        row.changes = out;
        if (_kind == 'products') {
          final cat = cats['${out['category']}'.toLowerCase()];
          row.detail = cat == null ? 'New item, new category ${out['category']}' : 'New item';
        } else {
          row.detail = 'New';
        }
        continue;
      }
      // Compare with what is there; only real changes are sent.
      final changes = <String, dynamic>{};
      out.forEach((k, val) {
        if (k == 'name') return;
        if (_kind == 'products' && k == 'category') {
          final cat = cats['$val'.toLowerCase()];
          if (cat == null || cat['id'] != ex['category_id']) changes['category'] = val;
          return;
        }
        if (_kind == 'stock_items' && k == 'avg_cost') return; // cost changes only through deliveries
        final old = ex[k];
        final same = (val is num && old != null) ? (n(old) - val).abs() < 0.0001 : '${old ?? ''}' == '${val ?? ''}';
        if (val is List) {
          final o = old is List ? old.map((e) => '$e').toList() : <String>[];
          if (o.join(',') != val.join(',')) changes[k] = val;
          return;
        }
        if (!same) changes[k] = val;
      });
      row.changes = changes;
      if (changes.isEmpty) {
        row.status = 'same';
        row.detail = 'No change';
      } else {
        row.status = 'update';
        row.detail = changes.entries.map((e) {
          final old = e.key == 'category' ? '' : '${ex[e.key] ?? ''}';
          return old.isEmpty ? '${e.key.replaceAll('_', ' ')}: ${e.value}' : '${e.key.replaceAll('_', ' ')}: $old → ${e.value}';
        }).join(', ');
      }
    }
  }

  Future<void> _import() async {
    final rows = _rows;
    if (rows == null) return;
    setState(() => _busy = true);
    var added = 0, updated = 0, cats = 0;
    try {
      final catRows = LocalStore.rows('categories');
      final catByName = {for (final c in catRows) '${c['name']}'.trim().toLowerCase(): c['id'] as String};
      var catOrder = catRows.fold<num>(0, (m, c) => n(c['sort_order']) > m ? n(c['sort_order']) : m).toInt();
      var order = LocalStore.rows(_k.table).fold<num>(0, (m, r) => n(r['sort_order']) > m ? n(r['sort_order']) : m).toInt();
      final stockCats = {for (final c in LocalStore.rows('stock_categories')) '${c['name']}'.trim().toLowerCase()};

      Future<String> catId(String name) async {
        final key = name.trim().toLowerCase();
        final have = catByName[key];
        if (have != null) return have;
        final id = LocalStore.newId();
        await LocalStore.insert('categories', {'id': id, 'name': name.trim(), 'active': true, 'sort_order': ++catOrder});
        catByName[key] = id;
        cats++;
        return id;
      }

      for (final r in rows) {
        if (r.status != 'new' && r.status != 'update') continue;
        final data = Map<String, dynamic>.from(r.changes);
        if (_kind == 'products' && data.containsKey('category')) {
          data['category_id'] = await catId('${data.remove('category')}');
        }
        if (_kind == 'stock_items' && data['category'] != null) {
          final key = '${data['category']}'.trim().toLowerCase();
          if (!stockCats.contains(key)) {
            await LocalStore.insert('stock_categories', {'id': LocalStore.newId(), 'name': '${data['category']}'.trim()});
            stockCats.add(key);
          }
        }
        if (r.status == 'new') {
          final row = <String, dynamic>{
            'id': LocalStore.newId(),
            ...data,
            'active': data['active'] ?? true,
          };
          if (_kind == 'products') {
            row['sort_order'] = ++order;
            row['vat_type'] ??= 'standard';
          }
          if (_kind == 'stock_items') {
            row['vat_type'] ??= 'standard';
            row['min_level'] ??= 0;
          }
          await LocalStore.insert(_k.table, row);
          added++;
        } else {
          await LocalStore.patch(_k.table, r.existing!['id'], data);
          updated++;
        }
      }
      SyncService.instance.refreshAll();
      await SyncService.instance.syncNow();
      setState(() {
        _rows = null;
        _file = null;
      });
      _say([
        '$added added',
        '$updated updated',
        if (cats > 0) '$cats new categor${cats == 1 ? 'y' : 'ies'}',
        if (_kind == 'stock_items' && added > 0) 'Opening quantities: count them under Stock > Stock-take',
      ].join(' · '));
    } catch (e) {
      _say('Importing stopped: $e', error: true);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final counts = <String, int>{};
    for (final r in rows ?? const <_Row>[]) {
      counts[r.status] = (counts[r.status] ?? 0) + 1;
    }
    final todo = (counts['new'] ?? 0) + (counts['update'] ?? 0);
    return Scaffold(
      appBar: AppBar(title: const Text('Import and export')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SegmentedButton<String>(
            segments: [
              for (final e in _kinds.entries) ButtonSegment(value: e.key, label: Text(e.value.title)),
            ],
            selected: {_kind},
            onSelectionChanged: (s) => setState(() {
              _kind = s.first;
              _rows = null;
              _file = null;
              _msg = null;
            }),
          ),
        ]),
        const SizedBox(height: 16),
        Text(
            'Import from Excel (.xlsx) or a CSV file. The first row holds the headings: '
            '${_k.cols.where((c) => _hasField(c.field)).map((c) => c.required ? '${c.label} *' : c.label).join(', ')}. '
            'Items with a name that already exists are updated; new names are added. Nothing is deleted. '
            'It works without internet: the changes reach the other tills with the next sync.',
            style: const TextStyle(color: Brand.muted)),
        const SizedBox(height: 12),
        Wrap(spacing: 12, runSpacing: 12, children: [
          OutlinedButton.icon(onPressed: _template, icon: const Icon(Icons.description_outlined), label: const Text('Download the template')),
          OutlinedButton.icon(onPressed: _export, icon: const Icon(Icons.download), label: Text('Export ${_k.title.toLowerCase()}')),
          FilledButton.icon(onPressed: _busy ? null : _pick, icon: const Icon(Icons.upload_file), label: const Text('Choose a file to import')),
        ]),
        if (_msg != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_msg!, style: TextStyle(color: _err ? Brand.red : Brand.green, fontWeight: FontWeight.w700)),
          ),
        if (rows != null) ...[
          const SizedBox(height: 20),
          Text('$_file: ${rows.length} rows · ${counts['new'] ?? 0} new · ${counts['update'] ?? 0} to update · '
              '${counts['same'] ?? 0} unchanged · ${counts['error'] ?? 0} with problems',
              style: const TextStyle(fontWeight: FontWeight.w800)),
          if (_unknownHeadings.isNotEmpty)
            Text('Columns not used: ${_unknownHeadings.join(', ')}', style: const TextStyle(color: Brand.muted, fontSize: 12)),
          if ((counts['error'] ?? 0) > 0)
            const Text('Rows with problems are skipped. Fix them in the file and import it again (rows already imported '
                'then show as unchanged).', style: TextStyle(color: Brand.red, fontSize: 12)),
          const SizedBox(height: 8),
          Row(children: [
            FilledButton.icon(
              onPressed: todo == 0 || _busy ? null : _import,
              icon: const Icon(Icons.check),
              label: Text('Import $todo row${todo == 1 ? '' : 's'}'),
            ),
            const SizedBox(width: 12),
            TextButton(onPressed: () => setState(() => _rows = null), child: const Text('Cancel')),
          ]),
          const SizedBox(height: 8),
          Card(
            child: Column(children: [
              for (final r in rows.take(500))
                ListTile(
                  dense: true,
                  leading: Icon(
                    switch (r.status) {
                      'new' => Icons.add_circle_outline,
                      'update' => Icons.edit_outlined,
                      'same' => Icons.check,
                      _ => Icons.error_outline,
                    },
                    color: switch (r.status) {
                      'new' => Brand.green,
                      'update' => Brand.navy,
                      'same' => Brand.muted,
                      _ => Brand.red,
                    },
                  ),
                  title: Text('Row ${r.line}: ${r.values['name'] ?? ''}'
                      '${r.values['price'] != null ? ' · ${r.values['price']}' : ''}'),
                  subtitle: Text(r.detail, style: TextStyle(color: r.status == 'error' ? Brand.red : Brand.muted)),
                ),
              if (rows.length > 500) Padding(padding: const EdgeInsets.all(8), child: Text('and ${rows.length - 500} more rows')),
            ]),
          ),
        ],
      ]),
    );
  }
}
