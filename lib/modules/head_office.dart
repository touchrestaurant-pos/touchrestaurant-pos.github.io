import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../app_version.dart';
import '../auth/auth_service.dart';
import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../license/license_service.dart';
import '../license/till_registry.dart';
import '../theme.dart';
import 'modules.dart';

/// Head office module: each store's server PC sends its day figures to the head office cloud
/// database whenever it has internet (sales never wait for it), picks up price changes sent by the
/// owner, and stock sent from another store. The owner sees every store on any PC with internet.
class HeadOffice {
  HeadOffice._();
  static final instance = HeadOffice._();

  static const key = 'head_office';
  static bool get enabled => Modules.on(key);
  static String get url => Modules.value<String>('hq_url', '');
  static String get anonKey => Modules.value<String>('hq_key', '');
  static String get storeToken => Modules.value<String>('hq_store_token', '');

  /// The owner's key, kept on the owner's own PC only.
  static String get ownerToken => '${LocalStore.getMeta('hq_owner') ?? ''}';
  static bool get configured => url.startsWith('http') && anonKey.length > 20;

  /// This PC sends the figures (normally the server PC).
  static bool get isUploader => LocalStore.getMeta('hq_uploader') ?? TillRegistry.isServer;

  SupabaseClient? _client;
  String _clientFor = '';
  SupabaseClient get client {
    if (_client == null || _clientFor != '$url|$anonKey') {
      _client = SupabaseClient(url, anonKey);
      _clientFor = '$url|$anonKey';
    }
    return _client!;
  }

  Timer? _timer;
  DateTime? lastUpload;
  String? lastError;
  List<Map<String, dynamic>> incoming = [];
  List<Map<String, dynamic>> otherStores = [];
  String? storeName;

  void start() {
    _timer ??= Timer.periodic(const Duration(minutes: 15), (_) => upload());
    Future.delayed(const Duration(minutes: 2), upload);
  }

  static String _d(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  bool _busy = false;

  /// Sends today's and yesterday's figures, applies price changes, notes stock sent to this store.
  Future<String?> upload({bool force = false}) async {
    if (_busy) return null;
    if (!enabled || !configured || storeToken.length < 24) return 'Head office is not set up on this store yet.';
    if (!force && !isUploader) return null;
    if (!AuthService.instance.signedIn) return 'Sign in first.';
    _busy = true;
    try {
      final now = DateTime.now();
      final days = <Map<String, dynamic>>[];
      for (final d in [now.subtract(const Duration(days: 1)), now]) {
        final f = await AppDb.timed(AppDb.rpc('store_day_summary', params: {'p_date': _d(d)}), seconds: 15);
        if (f is Map) days.add({'date': _d(d), 'figures': f});
      }
      final res = await client.rpc('hq_upload', params: {
        'p_token': storeToken,
        'p_days': days,
        'p_version': appVersion,
        'p_store_code': LicenseService.storeCode,
      }).timeout(const Duration(seconds: 20));
      final m = Map<String, dynamic>.from(res as Map);
      storeName = (m['store'] as Map?)?['name'] as String?;
      otherStores = ((m['stores'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      incoming = ((m['incoming'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      for (final p in ((m['pushes'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map))) {
        final result = await _applyPush(p);
        await client.rpc('hq_push_applied', params: {'p_token': storeToken, 'p_push': p['id'], 'p_result': result});
      }
      lastUpload = DateTime.now();
      lastError = null;
      return null;
    } catch (e) {
      lastError = '$e'.split('\n').first;
      return 'Could not reach head office (internet?): $lastError';
    } finally {
      _busy = false;
    }
  }

  /// Price changes from head office: items matched by name; a missing item is added if the change
  /// names its category.
  Future<String> _applyPush(Map<String, dynamic> p) async {
    final items = ((p['items'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final products = {for (final x in LocalStore.rows('products')) '${x['name']}'.trim().toLowerCase(): x};
    final cats = {for (final c in LocalStore.rows('categories')) '${c['name']}'.trim().toLowerCase(): c['id'] as String};
    var changed = 0, added = 0, skipped = 0;
    for (final it in items) {
      final name = '${it['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final price = it['price'] == null ? null : n(it['price']).toDouble();
      final x = products[name.toLowerCase()];
      if (x != null) {
        final patch = <String, dynamic>{
          if (price != null && price >= 0 && (n(x['price']) - price).abs() > 0.004) 'price': round2(price),
          if (it['active'] is bool && it['active'] != (x['active'] != false)) 'active': it['active'],
        };
        if (patch.isNotEmpty) {
          await LocalStore.patch('products', x['id'], patch);
          changed++;
        }
      } else if (price != null && '${it['category'] ?? ''}'.trim().isNotEmpty) {
        final ck = '${it['category']}'.trim().toLowerCase();
        var cid = cats[ck];
        if (cid == null) {
          cid = LocalStore.newId();
          await LocalStore.insert('categories', {'id': cid, 'name': '${it['category']}'.trim(), 'active': true, 'sort_order': 999});
          cats[ck] = cid;
        }
        await LocalStore.insert('products', {
          'id': LocalStore.newId(),
          'category_id': cid,
          'name': name,
          'price': round2(price),
          'active': true,
          'vat_type': '${it['vat_type'] ?? 'standard'}',
          'sort_order': 999,
        });
        added++;
      } else {
        skipped++;
      }
    }
    SyncService.instance.syncNow();
    return '$changed changed, $added added${skipped > 0 ? ', $skipped not found' : ''}';
  }

  /// Sends stock to another store: it leaves this store's stock now (as an adjustment).
  Future<String?> sendTransfer(String toStore, String toName, List<Map<String, dynamic>> lines, String note) async {
    try {
      final items = [
        for (final l in lines) {'name': l['name'], 'unit': l['unit'], 'qty': l['qty']}
      ];
      await client.rpc('hq_send_transfer', params: {'p_token': storeToken, 'p_to': toStore, 'p_items': items, 'p_note': note});
      for (final l in lines) {
        await AppDb.from('stock_movements').insert({
          'stock_item_id': l['id'],
          'qty_change': -n(l['qty']).toDouble(),
          'reason': 'adjustment',
          'note': 'Sent to $toName${note.isEmpty ? '' : ' - $note'}',
        });
      }
      SyncService.instance.syncAllNow();
      return null;
    } catch (e) {
      return 'Sending failed (internet and the store server are needed): $e';
    }
  }

  /// Takes stock sent by another store into this store's stock (matched by item name).
  Future<String?> receive(Map<String, dynamic> t) async {
    try {
      final items = await client.rpc('hq_receive_transfer', params: {'p_token': storeToken, 'p_id': t['id']});
      final stock = {for (final s in LocalStore.rows('stock_items')) '${s['name']}'.trim().toLowerCase(): s};
      final missing = <String>[];
      for (final it in (items as List).map((e) => Map<String, dynamic>.from(e as Map))) {
        final s = stock['${it['name']}'.trim().toLowerCase()];
        if (s == null) {
          missing.add('${it['name']}');
          continue;
        }
        await AppDb.from('stock_movements').insert({
          'stock_item_id': s['id'],
          'qty_change': n(it['qty']).toDouble(),
          'reason': 'adjustment',
          'note': 'Received from ${t['from']}',
        });
      }
      incoming.removeWhere((x) => x['id'] == t['id']);
      SyncService.instance.syncAllNow();
      return missing.isEmpty ? null : 'Received. Not in this store\'s stock list (add them, then adjust): ${missing.join(', ')}';
    } catch (e) {
      return 'Receiving failed: $e';
    }
  }

  static String newKey() {
    const chars = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return List.generate(32, (_) => chars[r.nextInt(chars.length)]).join();
  }
}

/// Settings > Modules > Head office: link this store, and open the owner's head office screen.
class HeadOfficeSettings extends StatefulWidget {
  const HeadOfficeSettings({super.key});

  @override
  State<HeadOfficeSettings> createState() => _HeadOfficeSettingsState();
}

class _HeadOfficeSettingsState extends State<HeadOfficeSettings> {
  late final _url = TextEditingController(text: HeadOffice.url);
  late final _key = TextEditingController(text: HeadOffice.anonKey);
  late final _token = TextEditingController(text: HeadOffice.storeToken);
  String? _msg;

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    _token.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = HeadOffice.instance;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 12, runSpacing: 8, children: [
        SizedBox(width: 320, child: TextField(controller: _url, decoration: const InputDecoration(labelText: 'Head office address (https://...supabase.co)', isDense: true))),
        SizedBox(width: 320, child: TextField(controller: _key, decoration: const InputDecoration(labelText: 'Head office public key', isDense: true))),
        SizedBox(width: 320, child: TextField(controller: _token, decoration: const InputDecoration(labelText: 'This store\'s key (from the owner)', isDense: true))),
      ]),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: HeadOffice.isUploader,
        onChanged: (v) async {
          await LocalStore.setMeta('hq_uploader', v);
          setState(() {});
        },
        title: const Text('This PC sends the store\'s figures (normally the server PC)'),
      ),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonal(
          onPressed: () async {
            await Modules.set({'hq_url': _url.text.trim().replaceAll(RegExp(r'/+$'), ''), 'hq_key': _key.text.trim(), 'hq_store_token': _token.text.trim()});
            setState(() => _msg = 'Saved.');
          },
          child: const Text('Save'),
        ),
        OutlinedButton.icon(
          onPressed: () async {
            final e = await h.upload(force: true);
            setState(() => _msg = e ?? 'Sent to head office${h.storeName != null ? ' as ${h.storeName}' : ''}.');
          },
          icon: const Icon(Icons.cloud_upload_outlined),
          label: const Text('Send now'),
        ),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HeadOfficeScreen())),
          icon: const Icon(Icons.apartment),
          label: const Text('Open head office (owner)'),
        ),
        if (h.incoming.isNotEmpty || h.otherStores.isNotEmpty)
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StoreTransfersScreen())),
            icon: const Icon(Icons.local_shipping_outlined),
            label: Text('Stock between stores${h.incoming.isNotEmpty ? ' (${h.incoming.length} to receive)' : ''}'),
          ),
      ]),
      if (_msg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_msg!, style: const TextStyle(fontWeight: FontWeight.w700))),
      Text(h.lastUpload == null ? 'Not sent yet from this PC.' : 'Last sent ${h.lastUpload}.'.split('.').first,
          style: const TextStyle(color: Brand.muted, fontSize: 12)),
    ]);
  }
}

/// The owner's view of every store: sales per store for a period, price changes to the stores,
/// stock moved between stores. Needs internet; nothing in the stores waits for it.
class HeadOfficeScreen extends StatefulWidget {
  const HeadOfficeScreen({super.key});

  @override
  State<HeadOfficeScreen> createState() => _HeadOfficeScreenState();
}

class _HeadOfficeScreenState extends State<HeadOfficeScreen> {
  DateTime _from = DateTime.now().subtract(const Duration(days: 6));
  DateTime _to = DateTime.now();
  Map<String, dynamic>? _data;
  String? _err;
  bool _busy = false;

  String get _owner => HeadOffice.ownerToken;

  @override
  void initState() {
    super.initState();
    if (_owner.isNotEmpty && HeadOffice.configured) _load();
  }

  String _d(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final r = await HeadOffice.instance.client
          .rpc('hq_overview', params: {'p_owner': _owner, 'p_from': _d(_from), 'p_to': _d(_to)}).timeout(const Duration(seconds: 20));
      setState(() => _data = Map<String, dynamic>.from(r as Map));
    } catch (e) {
      setState(() => _err = 'Could not open head office (internet? the right owner key?): $e'.split('\n').first);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _setUp() async {
    if (!HeadOffice.configured) {
      setState(() => _err = 'Fill in the head office address and public key first (Settings > Modules > Head office).');
      return;
    }
    final c = TextEditingController();
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Owner key'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('The owner key opens head office. Make a new one the first time, or paste the one you already have. '
              'Keep it safe (a password manager): anyone with it sees every store.'),
          TextField(controller: c, decoration: const InputDecoration(labelText: 'Paste an existing owner key')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          OutlinedButton(onPressed: () => Navigator.pop(ctx, 'new'), child: const Text('Make a new one (first time)')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'paste'), child: const Text('Use the pasted key')),
        ],
      ),
    );
    if (choice == null) return;
    var key = c.text.trim();
    if (choice == 'new') {
      key = HeadOffice.newKey();
      try {
        final ok = await HeadOffice.instance.client.rpc('hq_init', params: {'p_owner': key});
        if (ok != true) {
          setState(() => _err = 'Head office already has an owner key. Paste that key instead.');
          return;
        }
      } catch (e) {
        setState(() => _err = 'Could not reach head office: $e');
        return;
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Your owner key'),
          content: SelectableText(key, style: const TextStyle(fontFamily: 'Consolas', fontSize: 16)),
          actions: [
            TextButton(onPressed: () => Clipboard.setData(ClipboardData(text: key)), child: const Text('Copy')),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('I have saved it')),
          ],
        ),
      );
    }
    if (key.length < 24) return;
    await LocalStore.setMeta('hq_owner', key);
    _load();
  }

  Future<void> _addStore() async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a store'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Store name')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Add')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    try {
      final r = Map<String, dynamic>.from(await HeadOffice.instance.client.rpc('hq_add_store', params: {'p_owner': _owner, 'p_name': name}) as Map);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Key for $name'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('On that store\'s server PC: Settings > Modules > Head office > "This store\'s key". It is shown only now.'),
            const SizedBox(height: 8),
            SelectableText('${r['token']}', style: const TextStyle(fontFamily: 'Consolas', fontSize: 15)),
          ]),
          actions: [
            TextButton(onPressed: () => Clipboard.setData(ClipboardData(text: '${r['token']}')), child: const Text('Copy')),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done')),
          ],
        ),
      );
      _load();
    } catch (e) {
      setState(() => _err = 'Could not add the store: $e');
    }
  }

  Future<void> _pushPrices() async {
    final products = Catalog.products(null);
    final picked = <String, TextEditingController>{};
    final note = TextEditingController(text: 'Price update ${_d(DateTime.now())}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Send prices to every store'),
          content: SizedBox(
            width: 560,
            height: 480,
            child: Column(children: [
              const Text('Tick items and type the new price. Each store changes the item with the same name the next time its '
                  'server PC has internet. Items a store does not have are added there.'),
              TextField(controller: note, decoration: const InputDecoration(labelText: 'Note')),
              Expanded(
                child: ListView(children: [
                  for (final p in products)
                    Row(children: [
                      Checkbox(
                        value: picked.containsKey(p['id']),
                        onChanged: (v) => set(() => v == true
                            ? picked[p['id'] as String] = TextEditingController(text: n(p['price']).toStringAsFixed(2))
                            : picked.remove(p['id'])),
                      ),
                      Expanded(child: Text('${p['name']} (${money(n(p['price']))})')),
                      if (picked.containsKey(p['id']))
                        SizedBox(width: 110, child: TextField(controller: picked[p['id']], decoration: const InputDecoration(prefixText: 'R ', isDense: true))),
                    ]),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Send ${picked.length}')),
          ],
        ),
      ),
    );
    if (ok != true || picked.isEmpty) return;
    final cats = {for (final c in LocalStore.rows('categories')) c['id']: c['name']};
    final items = [
      for (final p in products)
        if (picked.containsKey(p['id']))
          {
            'name': p['name'],
            'price': double.tryParse(picked[p['id']]!.text.replaceAll(',', '.')) ?? n(p['price']),
            'category': cats[p['category_id']],
            'vat_type': p['vat_type'] ?? 'standard',
          }
    ];
    try {
      await HeadOffice.instance.client.rpc('hq_push_prices', params: {'p_owner': _owner, 'p_items': items, 'p_note': note.text.trim()});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${items.length} prices sent to the stores.')));
      _load();
    } catch (e) {
      setState(() => _err = 'Sending failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final stores = ((d?['stores'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final days = ((d?['days'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    double sum(String id, String k) => days.where((x) => x['store_id'] == id).fold(0.0, (s, x) => s + n((x['figures'] as Map?)?[k]).toDouble());
    final today = _d(DateTime.now());
    double todayOf(String id, String k) => days.where((x) => x['store_id'] == id && '${x['date']}'.startsWith(today)).fold(0.0, (s, x) => s + n((x['figures'] as Map?)?[k]).toDouble());
    final total = stores.fold<double>(0, (s, st) => s + sum('${st['id']}', 'sales'));
    return Scaffold(
      appBar: AppBar(title: const Text('Head office'), actions: [
        IconButton(tooltip: 'Refresh', onPressed: _busy || _owner.isEmpty ? null : _load, icon: const Icon(Icons.refresh)),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (_owner.isEmpty) ...[
          const Text('Head office shows every store\'s sales, sends price changes to the stores and moves stock between them. '
              'It uses a cloud database (internet needed here); the stores keep selling without it.'),
          const SizedBox(height: 12),
          FilledButton.icon(onPressed: _setUp, icon: const Icon(Icons.key), label: const Text('Set up or open head office')),
        ] else ...[
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            OutlinedButton(
              onPressed: () async {
                final r = await showDateRangePicker(context: context, firstDate: DateTime(2024), lastDate: DateTime.now(), initialDateRange: DateTimeRange(start: _from, end: _to));
                if (r != null) {
                  _from = r.start;
                  _to = r.end;
                  _load();
                }
              },
              child: Text('${_d(_from)} to ${_d(_to)}'),
            ),
            FilledButton.tonalIcon(onPressed: _addStore, icon: const Icon(Icons.add_business), label: const Text('Add a store')),
            FilledButton.tonalIcon(onPressed: _pushPrices, icon: const Icon(Icons.price_change), label: const Text('Send prices to the stores')),
          ]),
          if (_busy) const LinearProgressIndicator(),
          const SizedBox(height: 12),
          Text('All stores: ${money(total)}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Brand.navy)),
          Card(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(columns: const [
                DataColumn(label: Text('Store')),
                DataColumn(label: Text('Today'), numeric: true),
                DataColumn(label: Text('Period sales'), numeric: true),
                DataColumn(label: Text('Orders'), numeric: true),
                DataColumn(label: Text('Average'), numeric: true),
                DataColumn(label: Text('Cancelled'), numeric: true),
                DataColumn(label: Text('Last report')),
                DataColumn(label: Text('Version')),
              ], rows: [
                for (final st in stores)
                  DataRow(cells: [
                    DataCell(Text('${st['name']}')),
                    DataCell(Text(money(todayOf('${st['id']}', 'sales')))),
                    DataCell(Text(money(sum('${st['id']}', 'sales')))),
                    DataCell(Text(sum('${st['id']}', 'orders').toStringAsFixed(0))),
                    DataCell(Text(sum('${st['id']}', 'orders') > 0 ? money(sum('${st['id']}', 'sales') / sum('${st['id']}', 'orders')) : '-')),
                    DataCell(Text(days
                        .where((x) => x['store_id'] == st['id'])
                        .fold<double>(0, (s, x) => s + n(((x['figures'] as Map?)?['voids'] as Map?)?['count']).toDouble())
                        .toStringAsFixed(0))),
                    DataCell(Text('${st['last_upload_at'] ?? 'never'}'.split('.').first.replaceAll('T', ' '))),
                    DataCell(Text('${st['app_version'] ?? ''}')),
                  ]),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          const Text('Stock between stores', style: TextStyle(fontWeight: FontWeight.w800)),
          for (final t in ((d?['transfers'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)))
            ListTile(
              dense: true,
              leading: Icon(t['status'] == 'received' ? Icons.check_circle : Icons.local_shipping_outlined),
              title: Text('${stores.where((s) => s['id'] == t['from_store']).map((s) => s['name']).firstOrNull ?? '?'} → '
                  '${stores.where((s) => s['id'] == t['to_store']).map((s) => s['name']).firstOrNull ?? '?'}'),
              subtitle: Text('${(t['items'] as List?)?.length ?? 0} items · ${t['status']} · ${'${t['created_at']}'.split('T').first}'),
            ),
        ],
        if (_err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_err!, style: const TextStyle(color: Brand.red))),
      ]),
    );
  }
}

/// A store sends stock to another store, and receives what was sent to it.
class StoreTransfersScreen extends StatefulWidget {
  const StoreTransfersScreen({super.key});

  @override
  State<StoreTransfersScreen> createState() => _StoreTransfersScreenState();
}

class _StoreTransfersScreenState extends State<StoreTransfersScreen> {
  final Map<String, TextEditingController> _qty = {};
  String? _to;
  String? _msg;

  @override
  void dispose() {
    for (final c in _qty.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = HeadOffice.instance;
    final stock = LocalStore.rows('stock_items').where((s) => s['active'] != false).toList()
      ..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
    return Scaffold(
      appBar: AppBar(title: const Text('Stock between stores')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (h.incoming.isNotEmpty) ...[
          const Text('Sent to this store', style: TextStyle(fontWeight: FontWeight.w800)),
          for (final t in List<Map<String, dynamic>>.from(h.incoming))
            Card(
              child: ListTile(
                title: Text('From ${t['from']} · ${(t['items'] as List).length} items'),
                subtitle: Text((t['items'] as List).map((i) => '${(i as Map)['qty']} ${i['unit'] ?? ''} ${i['name']}').join(', ')),
                trailing: FilledButton(
                  onPressed: () async {
                    final e = await h.receive(t);
                    setState(() => _msg = e ?? 'Received into stock.');
                  },
                  child: const Text('Receive'),
                ),
              ),
            ),
          const Divider(),
        ],
        const Text('Send stock to another store', style: TextStyle(fontWeight: FontWeight.w800)),
        DropdownButton<String>(
          value: _to,
          hint: const Text('Which store?'),
          items: [for (final s in h.otherStores) DropdownMenuItem(value: '${s['id']}', child: Text('${s['name']}'))],
          onChanged: (v) => setState(() => _to = v),
        ),
        for (final s in stock)
          Row(children: [
            Expanded(child: Text('${s['name']} (${n(s['qty_on_hand']).toStringAsFixed(2)} ${s['unit']})')),
            SizedBox(
              width: 100,
              child: TextField(
                controller: _qty.putIfAbsent('${s['id']}', () => TextEditingController()),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(isDense: true, suffixText: '${s['unit']}'),
              ),
            ),
          ]),
        const SizedBox(height: 8),
        FilledButton(
          onPressed: _to == null
              ? null
              : () async {
                  final lines = <Map<String, dynamic>>[];
                  for (final s in stock) {
                    final q = double.tryParse(_qty['${s['id']}']?.text.replaceAll(',', '.') ?? '');
                    if (q != null && q > 0) lines.add({'id': s['id'], 'name': s['name'], 'unit': s['unit'], 'qty': q});
                  }
                  if (lines.isEmpty) return;
                  final name = '${h.otherStores.firstWhere((x) => '${x['id']}' == _to)['name']}';
                  final e = await h.sendTransfer(_to!, name, lines, '');
                  setState(() {
                    _msg = e ?? '${lines.length} items sent to $name and taken off this store\'s stock.';
                    if (e == null) {
                      for (final c in _qty.values) {
                        c.clear();
                      }
                    }
                  });
                },
          child: const Text('Send'),
        ),
        if (_msg != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_msg!, style: const TextStyle(fontWeight: FontWeight.w700))),
      ]),
    );
  }
}
