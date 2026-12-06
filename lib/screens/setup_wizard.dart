import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../auth/auth_service.dart';
import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../data/logo_store.dart';
import '../data/repo.dart';
import '../data/starter_menus.dart';
import '../data/sync_service.dart';
import '../modules/modules.dart';
import '../theme.dart';
import '../widgets/change_password_dialog.dart';

/// First-run setup for a new store: business details, VAT, logo, a starter menu, tables and
/// payment methods, optional modules and the admin password. Everything is saved on this device
/// first and sent with the normal sync, so it works without internet.
class SetupWizard {
  SetupWizard._();

  /// True when an admin signs in to a store that has not been set up yet.
  static bool get needed {
    if (AuthService.instance.role != 'admin') return false;
    final c = companyRow();
    if (c == null) return false;
    if ('${c['company_name'] ?? ''}'.trim().isNotEmpty) return false;
    if (Modules.value<bool>('setup_done', false)) return false;
    return LocalStore.getMeta('setup_later') != true;
  }

  static bool _shown = false;

  /// Opens the wizard once per app start when it is needed.
  static void maybeShow(BuildContext context) {
    if (_shown || !needed) return;
    _shown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) open(context);
    });
  }

  static Future<void> open(BuildContext context) => Navigator.of(context).push(
        MaterialPageRoute(fullscreenDialog: true, builder: (_) => const SetupWizardScreen()),
      );
}

class SetupWizardScreen extends StatefulWidget {
  const SetupWizardScreen({super.key});

  @override
  State<SetupWizardScreen> createState() => _SetupWizardScreenState();
}

class _SetupWizardScreenState extends State<SetupWizardScreen> {
  int _step = 0;
  static const _titles = [
    'Welcome',
    'Your business',
    'VAT and slips',
    'Logo',
    'Menu',
    'Tables and payments',
    'Extras',
    'Finish',
  ];

  final _name = TextEditingController();
  final _trading = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _address = TextEditingController();
  final _reg = TextEditingController();
  final _vatNo = TextEditingController();
  final _vatRate = TextEditingController(text: '15');
  final _footer = TextEditingController(text: 'Thank you for your visit!');
  final _tables = TextEditingController(text: '12');
  bool _vatRegistered = false;
  bool _cash = true;
  bool _card = true;
  bool _eft = false;
  String? _logo;
  String _menu = 'none';
  final Set<String> _modules = {};
  String? _error;
  bool _saving = false;

  static const _moduleChoices = <String, String>{
    Modules.kitchenItems: 'Keep drinks off the kitchen screen',
    Modules.busyTables: 'Busy tables and open orders',
    Modules.dashboard: 'Fuller dashboard',
    Modules.backup: 'Nightly backup',
    Modules.staffHours: 'Staff clock-in and hours',
    Modules.cardMachine: 'Card machine slip details',
    Modules.blindCashup: 'Blind cash-up',
    Modules.poSuggestions: 'Purchase order suggestions',
    Modules.wholeUnits: 'Whole units for pieces',
    Modules.receiptsLoyalty: 'WhatsApp receipts and loyalty card',
  };

  @override
  void initState() {
    super.initState();
    final c = companyRow() ?? {};
    _name.text = '${c['company_name'] ?? ''}';
    _trading.text = '${c['trading_name'] ?? ''}';
    _phone.text = '${c['phone'] ?? ''}';
    _email.text = '${c['email'] ?? ''}';
    _address.text = '${c['address'] ?? ''}';
    _reg.text = '${c['reg_number'] ?? ''}';
    _vatNo.text = '${c['vat_number'] ?? ''}';
    _vatRegistered = _vatNo.text.trim().isNotEmpty;
    if (c['vat_rate'] != null) _vatRate.text = '${n(c['vat_rate'])}';
    if ('${c['receipt_footer'] ?? ''}'.trim().isNotEmpty) _footer.text = '${c['receipt_footer']}';
    if (c['table_count'] != null) _tables.text = '${c['table_count']}';
    _cash = c['accept_cash'] != false;
    _card = c['accept_card_manual'] != false;
    _eft = c['accept_eft'] == true;
    _logo = c['logo_url'] as String?;
    for (final k in _moduleChoices.keys) {
      if (Modules.on(k)) _modules.add(k);
    }
    if (LocalStore.rows('products').isEmpty) _menu = 'none';
  }

  @override
  void dispose() {
    for (final c in [_name, _trading, _phone, _email, _address, _reg, _vatNo, _vatRate, _footer, _tables]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _check(int step) {
    switch (step) {
      case 1:
        if (_name.text.trim().isEmpty) return 'Type the business name (the registered or owner\'s name).';
        final email = _email.text.trim();
        if (email.isNotEmpty && !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) return 'That email address does not look right.';
        return null;
      case 2:
        final rate = double.tryParse(_vatRate.text.trim().replaceAll(',', '.'));
        if (rate == null || rate < 0 || rate > 100) return 'VAT rate must be a number between 0 and 100.';
        if (_vatRegistered) {
          final v = _vatNo.text.replaceAll(RegExp(r'\s'), '');
          if (!RegExp(r'^4\d{9}$').hasMatch(v)) return 'A South African VAT number has 10 digits and starts with 4.';
        }
        return null;
      case 5:
        final t = int.tryParse(_tables.text.trim());
        if (t == null || t < 0 || t > 200) return 'Number of tables must be between 0 and 200 (0 = no tables).';
        if (!_cash && !_card && !_eft) return 'Keep at least one way to pay switched on.';
        return null;
    }
    return null;
  }

  void _next() {
    final err = _check(_step);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _error = null;
      if (_step < _titles.length - 1) _step++;
    });
  }

  void _back() => setState(() {
        _error = null;
        if (_step > 0) _step--;
      });

  Future<void> _later() async {
    await LocalStore.setMeta('setup_later', true);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _pickLogo() async {
    final res = await FilePicker.platform.pickFiles(
        type: FileType.custom, allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'], withData: true);
    final file = res?.files.single;
    final bytes = file?.bytes;
    if (file == null || bytes == null) return;
    if (bytes.length > 2 * 1024 * 1024) {
      setState(() => _error = 'That picture is bigger than 2 MB. Choose a smaller one.');
      return;
    }
    try {
      String? url;
      if (DbProfiles.isPostgres) {
        url = await LogoStore.dataUri(bytes);
      } else {
        final ext = (file.extension ?? 'png').toLowerCase();
        final storage = Supabase.instance.client.storage.from('company-assets');
        final path = 'logo-${DateTime.now().millisecondsSinceEpoch}.$ext';
        await storage.uploadBinary(path, bytes,
            fileOptions: FileOptions(contentType: ext == 'png' ? 'image/png' : 'image/jpeg', upsert: true));
        url = storage.getPublicUrl(path);
      }
      if (url == null) {
        setState(() => _error = 'That file is not a picture the till can read.');
        return;
      }
      setState(() {
        _logo = url;
        _error = null;
      });
    } catch (_) {
      setState(() => _error = DbProfiles.isPostgres
          ? 'The logo could not be read. Try a PNG or JPG file.'
          : 'Uploading a logo to the cloud database needs internet. You can add it later under Settings.');
    }
  }

  Future<void> _finish() async {
    for (var s = 1; s < _titles.length; s++) {
      final err = _check(s);
      if (err != null) {
        setState(() {
          _step = s;
          _error = err;
        });
        return;
      }
    }
    setState(() => _saving = true);
    final fields = <String, dynamic>{
      'company_name': _name.text.trim(),
      'trading_name': _trading.text.trim(),
      'phone': _phone.text.trim(),
      'email': _email.text.trim(),
      'address': _address.text.trim(),
      'reg_number': _reg.text.trim(),
      'vat_number': _vatRegistered ? _vatNo.text.replaceAll(RegExp(r'\s'), '') : '',
      'vat_rate': double.parse(_vatRate.text.trim().replaceAll(',', '.')),
      'show_vat_on_slip': _vatRegistered,
      'receipt_footer': _footer.text.trim(),
      'table_count': int.parse(_tables.text.trim()),
      'accept_cash': _cash,
      'accept_card_manual': _card,
      'accept_eft': _eft,
      'logo_url': _logo,
    };
    var added = 0;
    try {
      if (companyRow()?['id'] == 1) {
        await LocalStore.patch('company_settings', 1, fields);
      } else {
        await LocalStore.insert('company_settings', {'id': 1, ...fields});
      }
      final menu = starterMenus.where((m) => m.key == _menu).toList();
      if (menu.isNotEmpty) added = await loadStarterMenu(menu.first);
      if (Modules.available) {
        await Modules.set({
          for (final k in _moduleChoices.keys) k: _modules.contains(k),
          'setup_done': true,
        });
      } else {
        await LocalStore.setMeta('setup_later', true);
      }
      await SyncService.instance.syncNow();
    } catch (e) {
      setState(() {
        _saving = false;
        _error = 'Saving failed: $e';
      });
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('The store is set up'),
        content: Text([
          '${_name.text.trim()} is ready to sell.',
          if (added > 0) '$added menu items were added. Change prices and add your own items under Menu.',
          'Next: add your staff under Staff, each with their own sign-in and PIN.',
        ].join('\n\n')),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Start selling'))],
      ),
    );
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Set up your store · ${_titles[_step]}'),
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            onPressed: _saving ? null : _later,
            child: const Text('Set up later', style: TextStyle(color: Brand.gold)),
          ),
        ],
      ),
      body: Column(children: [
        LinearProgressIndicator(value: (_step + 1) / _titles.length, minHeight: 4, color: Brand.gold),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(padding: const EdgeInsets.all(24), children: [
                _stepBody(),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(_error!, style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
                  ),
              ]),
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: Row(children: [
              Text('Step ${_step + 1} of ${_titles.length}', style: const TextStyle(color: Brand.muted)),
              const Spacer(),
              if (_step > 0) OutlinedButton(onPressed: _saving ? null : _back, child: const Text('Back')),
              const SizedBox(width: 12),
              if (_step < _titles.length - 1)
                FilledButton(onPressed: _next, child: Text(_step == 0 ? 'Start' : 'Next'))
              else
                FilledButton.icon(
                  onPressed: _saving ? null : _finish,
                  icon: _saving
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.check),
                  label: const Text('Finish setup'),
                ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _h(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(text, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
      );

  Widget _p(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(text, style: const TextStyle(color: Brand.muted, height: 1.4)),
      );

  Widget _field(TextEditingController c, String label, {String? hint, int lines = 1, TextInputType? type}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          maxLines: lines,
          keyboardType: type,
          decoration: InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder()),
        ),
      );

  Widget _stepBody() {
    switch (_step) {
      case 0:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Welcome to RestoPOS'),
          _p('A few questions and this store is ready to sell. It takes about five minutes, and everything can be '
              'changed later under Settings and Menu.'),
          _p('Nothing here needs the internet: it is saved on this till and reaches the other tills through the store server.'),
          const ListTile(leading: Icon(Icons.storefront), title: Text('Business name, contact details and VAT')),
          const ListTile(leading: Icon(Icons.image_outlined), title: Text('Logo and the message on the slip')),
          const ListTile(leading: Icon(Icons.restaurant_menu), title: Text('A ready-made menu to start from (optional)')),
          const ListTile(leading: Icon(Icons.table_restaurant_outlined), title: Text('Tables and ways to pay')),
          const ListTile(leading: Icon(Icons.extension_outlined), title: Text('Optional extras, and a new admin password')),
        ]);
      case 1:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Your business'),
          _p('These details print on slips and invoices.'),
          _field(_name, 'Business name *', hint: 'e.g. Sunrise Foods (Pty) Ltd'),
          _field(_trading, 'Trading name (shown at the top of the till and slips)', hint: 'e.g. Sunrise Cafe'),
          _field(_phone, 'Phone', type: TextInputType.phone),
          _field(_email, 'Email', type: TextInputType.emailAddress),
          _field(_address, 'Address', lines: 3),
          _field(_reg, 'Company registration number (optional)'),
        ]);
      case 2:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('VAT and slips'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _vatRegistered,
            onChanged: (v) => setState(() => _vatRegistered = v),
            title: const Text('The business is registered for VAT'),
            subtitle: const Text('Slips then print as TAX INVOICE with your VAT number.'),
          ),
          if (_vatRegistered) _field(_vatNo, 'VAT number', hint: '10 digits, starts with 4', type: TextInputType.number),
          _field(_vatRate, 'VAT rate %', type: const TextInputType.numberWithOptions(decimal: true)),
          _p('Prices on the menu include VAT. The VAT part is worked out on every slip and report.'),
          _field(_footer, 'Message at the bottom of the slip', lines: 2),
        ]);
      case 3:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Logo'),
          _p('Shown on the till, the slips and the customer display. PNG or JPG, up to 2 MB. You can skip this.'),
          Row(children: [
            Container(
              width: 120,
              height: 120,
              decoration: BoxDecoration(border: Border.all(color: Brand.border), borderRadius: BorderRadius.circular(12)),
              child: _logo == null
                  ? const Icon(Icons.image_outlined, size: 48, color: Brand.muted)
                  : Builder(builder: (_) {
                      final bytes = LogoStore.bytesOf(_logo!);
                      return bytes != null
                          ? Image.memory(bytes, fit: BoxFit.contain)
                          : Image.network(_logo!, fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) => const Icon(Icons.check_circle, color: Brand.green));
                    }),
            ),
            const SizedBox(width: 16),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              FilledButton.tonalIcon(onPressed: _pickLogo, icon: const Icon(Icons.upload_file), label: const Text('Choose a picture')),
              if (_logo != null)
                TextButton(onPressed: () => setState(() => _logo = null), child: const Text('Remove')),
            ]),
          ]),
        ]);
      case 4:
        final count = LocalStore.rows('products').length;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Start with a ready-made menu?'),
          _p(count > 0
              ? 'This store already has $count menu items. A ready-made menu only adds items that are not there yet.'
              : 'Pick the one closest to your business. Prices are a starting point: change them, and add or remove items, '
                  'under Menu. You can also import your own menu from Excel later (Menu > Import).'),
          RadioListTile<String>(
            contentPadding: EdgeInsets.zero,
            value: 'none',
            groupValue: _menu,
            onChanged: (v) => setState(() => _menu = v!),
            title: const Text('No thanks, I will add my own menu'),
          ),
          for (final m in starterMenus)
            RadioListTile<String>(
              contentPadding: EdgeInsets.zero,
              value: m.key,
              groupValue: _menu,
              onChanged: (v) => setState(() => _menu = v!),
              title: Text(m.name),
              subtitle: Text('${m.blurb} · ${m.itemCount} items'),
            ),
        ]);
      case 5:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Tables and ways to pay'),
          _field(_tables, 'Number of tables (0 if you only do takeaways)', type: TextInputType.number),
          _p('You can draw your own floor plan later under Settings > Floor plan.'),
          const SizedBox(height: 8),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _cash, onChanged: (v) => setState(() => _cash = v), title: const Text('Cash')),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _card, onChanged: (v) => setState(() => _card = v), title: const Text('Card (card machine)')),
          SwitchListTile(contentPadding: EdgeInsets.zero, value: _eft, onChanged: (v) => setState(() => _eft = v), title: const Text('EFT (bank transfer)')),
        ]);
      case 6:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Optional extras'),
          _p(Modules.available
              ? 'Tick what this business needs. Each extra can be switched on or off later under Settings > Modules, '
                  'and all of them work without internet.'
              : 'This database has not had the modules update yet; extras can be switched on later under Settings > Modules.'),
          for (final e in _moduleChoices.entries)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _modules.contains(e.key),
              onChanged: Modules.available
                  ? (v) => setState(() => v == true ? _modules.add(e.key) : _modules.remove(e.key))
                  : null,
              title: Text(e.value),
            ),
        ]);
      default:
        final menu = starterMenus.where((m) => m.key == _menu).toList();
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _h('Nearly done'),
          _p('Check the details, then press Finish setup.'),
          _summary('Business', [_name.text.trim(), if (_trading.text.trim().isNotEmpty) 'trading as ${_trading.text.trim()}'].join(' ')),
          _summary('VAT', _vatRegistered ? 'Registered · ${_vatNo.text.trim()} · ${_vatRate.text.trim()}%' : 'Not registered'),
          _summary('Logo', _logo == null ? 'None' : 'Chosen'),
          _summary('Menu', menu.isEmpty ? 'My own' : '${menu.first.name} (${menu.first.itemCount} items)'),
          _summary('Tables', _tables.text.trim()),
          _summary('Ways to pay', [if (_cash) 'Cash', if (_card) 'Card', if (_eft) 'EFT'].join(', ')),
          _summary('Extras', _modules.isEmpty ? 'None' : _modules.map((k) => _moduleChoices[k]).join(', ')),
          const SizedBox(height: 20),
          const Text('Admin password', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          const SizedBox(height: 6),
          _p('A new store starts with the password 1234. Change it now so only you can make admin changes.'),
          OutlinedButton.icon(
            onPressed: () => showChangePasswordDialog(context),
            icon: const Icon(Icons.lock_reset),
            label: const Text('Change my password'),
          ),
        ]);
    }
  }

  Widget _summary(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 120, child: Text(label, style: const TextStyle(color: Brand.muted))),
          Expanded(child: Text(value, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
      );
}
