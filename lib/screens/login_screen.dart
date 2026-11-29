import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../auth/auth_service.dart';
import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../data/media_store.dart';
import '../data/repo.dart';
import '../auth/quick_pin.dart';
import '../widgets/pin_pad.dart';
import '../widgets/wallpaper_slideshow.dart';
import '../license/license_screen.dart';
import '../license/license_service.dart';
import '../theme.dart';
import '../widgets/brand_mark.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadBrand();
  }

  /// Company name and logo are public, so the login screen can show them.
  Future<void> _loadBrand() async {
    if (DbProfiles.isPostgres) return; // Skip Supabase call in postgres mode.
    try {
      final row = await Supabase.instance.client
          .from('company_settings')
          .select()
          .maybeSingle();
      if (row != null) {
        await LocalStore.setMeta('brand', row);
        if (mounted) setState(() {});
      }
    } catch (_) {
      // Offline: use the saved copy.
    }
  }

  bool _restart = false;

  /// Pick which database this device uses, or add another one.
  Future<void> _chooseDatabase() async {
    final started = DbProfiles.activeName;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        Future<void> addSupabase() async {
          final name = TextEditingController(), url = TextEditingController(), key = TextEditingController();
          String? err;
          final ok = await showDialog<bool>(
            context: ctx,
            builder: (d) => StatefulBuilder(
              builder: (d, set2) => AlertDialog(
                title: const Text('Add Supabase database'),
                content: SizedBox(
                  width: 420,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextField(controller: name, decoration: const InputDecoration(labelText: 'Name (for example Main store)')),
                    const SizedBox(height: 8),
                    TextField(
                        controller: url,
                        decoration: const InputDecoration(labelText: 'Address', hintText: 'http://127.0.0.1:54321')),
                    const SizedBox(height: 8),
                    TextField(controller: key, maxLines: 3, minLines: 1, decoration: const InputDecoration(labelText: 'Key')),
                    const SizedBox(height: 6),
                    const Text('Both are in connection.txt in the Store Kit folder on the store computer.',
                        style: TextStyle(color: Brand.muted, fontSize: 12)),
                    if (err != null)
                      Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: const TextStyle(color: Brand.red))),
                  ]),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        final e = DbProfiles.check(name.text, url.text, key.text);
                        if (e != null) {
                          set2(() => err = e);
                        } else {
                          Navigator.pop(d, true);
                        }
                      },
                      child: const Text('Save')),
                ],
              ),
            ),
          );
          if (ok == true) {
            await DbProfiles.save(name.text, url.text, key.text);
            set(() {});
          }
        }

        Future<void> addPostgres() async {
          final name = TextEditingController();
          final host = TextEditingController(text: '127.0.0.1');
          final port = TextEditingController(text: '5432');
          final database = TextEditingController(text: 'restopos');
          final username = TextEditingController(text: 'postgres');
          final password = TextEditingController();
          String? err;
          final ok = await showDialog<bool>(
            context: ctx,
            builder: (d) => StatefulBuilder(
              builder: (d, set2) => AlertDialog(
                title: const Text('Add local database'),
                content: SizedBox(
                  width: 420,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    TextField(controller: name, decoration: const InputDecoration(labelText: 'Name (for example Main store)')),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(child: TextField(controller: host, decoration: const InputDecoration(labelText: 'Host'))),
                      const SizedBox(width: 8),
                      SizedBox(width: 80, child: TextField(controller: port, decoration: const InputDecoration(labelText: 'Port'))),
                    ]),
                    const SizedBox(height: 8),
                    TextField(controller: database, decoration: const InputDecoration(labelText: 'Database name')),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(child: TextField(controller: username, decoration: const InputDecoration(labelText: 'Username'))),
                      const SizedBox(width: 8),
                      Expanded(
                          child: TextField(
                              controller: password,
                              obscureText: true,
                              decoration: const InputDecoration(labelText: 'Password'))),
                    ]),
                    const SizedBox(height: 6),
                    const Text('These are the PostgreSQL connection details on the store computer.',
                        style: TextStyle(color: Brand.muted, fontSize: 12)),
                    if (err != null)
                      Padding(padding: const EdgeInsets.only(top: 8), child: Text(err!, style: const TextStyle(color: Brand.red))),
                  ]),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () {
                        final e = DbProfiles.checkPostgres(
                            name.text, host.text, port.text, database.text, username.text, password.text);
                        if (e != null) {
                          set2(() => err = e);
                        } else {
                          Navigator.pop(d, true);
                        }
                      },
                      child: const Text('Save')),
                ],
              ),
            ),
          );
          if (ok == true) {
            await DbProfiles.savePostgres(name.text, host.text, port.text, database.text, username.text, password.text);
            set(() {});
          }
        }

        String subtitle(Map<String, String> p) {
          if (p['type'] == 'postgres') return '${p['host']}:${p['port']}/${p['database']}';
          return p['url'] ?? '';
        }

        return AlertDialog(
          title: const Text('Which database?'),
          content: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final p in DbProfiles.all)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(p['name'] == DbProfiles.activeName ? Icons.radio_button_checked : Icons.radio_button_off,
                      color: Brand.navy),
                  title: Text(p['name']!, style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(subtitle(p), style: const TextStyle(fontSize: 12)),
                  trailing: p['name'] == DbProfiles.onlineName
                      ? null
                      : IconButton(
                          tooltip: 'Remove from this device',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: p['name'] == DbProfiles.activeName
                              ? null
                              : () async {
                                  await DbProfiles.remove(p['name']!);
                                  set(() {});
                                }),
                  onTap: () async {
                    final err = await DbProfiles.use(p['name']!);
                    if (err != null && ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(content: Text(err)));
                    }
                    set(() {});
                  },
                ),
              const SizedBox(height: 6),
              Wrap(spacing: 8, children: [
                OutlinedButton.icon(
                    onPressed: addPostgres, icon: const Icon(Icons.dns), label: const Text('Add local database')),
                OutlinedButton.icon(
                    onPressed: addSupabase, icon: const Icon(Icons.cloud), label: const Text('Add cloud database')),
              ]),
              const SizedBox(height: 8),
              const Text(
                  'Each database has its own staff, menu, stock and sales. Switching removes this device\'s copy of the old one (nothing is deleted on the server).',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
        );
      }),
    );
    if (mounted) setState(() => _restart = _restart || DbProfiles.activeName != started);
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await AuthService.instance.signIn(_email.text, _password.text);
    if (mounted) {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Brand.navy,
      body: ListenableBuilder(
        listenable: MediaStore.instance,
        builder: (context, _) {
          final walls = MediaStore.instance.wallpapers;
          final form = Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: _form()),
            ),
          );
          if (walls.isEmpty) return form;
          final secs = ((companyRow()?['wallpaper_seconds'] as num?) ?? 8).toInt();
          return LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 860;
            return Stack(fit: StackFit.expand, children: [
              Positioned.fill(right: wide ? 440 : 0, child: WallpaperSlideshow(images: walls, seconds: secs)),
              if (wide)
                Positioned(top: 0, bottom: 0, right: 0, width: 440, child: ColoredBox(color: Brand.navy, child: form))
              else
                ColoredBox(color: const Color(0x8C000000), child: form),
            ]);
          });
        },
      ),
    );
  }

  /// People who set a PIN on this till: tap a name, type the PIN.
  Widget _quickUsers() {
    final users = QuickPins.users();
    if (users.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Tap your name to sign in with your PIN',
          textAlign: TextAlign.center, style: TextStyle(color: Color(0xFFB8C3DE))),
      const SizedBox(height: 12),
      Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 10, children: [
        for (final u in users)
          Material(
            color: Brand.navyLight,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _busy || _restart
                  ? null
                  : () => showPinPad(context,
                      title: '${u['name']}',
                      subtitle: 'Type your PIN',
                      onSubmit: (pin) => AuthService.instance.signInWithPin('${u['uid']}', pin)).then((_) {
                        if (mounted) setState(() {});
                      }),
              onLongPress: () => _forget(u),
              child: SizedBox(
                width: 112,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                  child: Column(children: [
                    InitialsAvatar('${u['name']}'),
                    const SizedBox(height: 6),
                    Text('${u['name']}',
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                    Text(_roleLabel('${u['role']}'),
                        style: const TextStyle(color: Color(0xFFB8C3DE), fontSize: 12)),
                  ]),
                ),
              ),
            ),
          ),
      ]),
      const SizedBox(height: 6),
      const Text('Press and hold a name to remove it from this till.',
          textAlign: TextAlign.center, style: TextStyle(color: Color(0x99B8C3DE), fontSize: 11)),
      const SizedBox(height: 16),
      const Row(children: [
        Expanded(child: Divider(color: Color(0x33FFFFFF))),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 10),
          child: Text('or use your password', style: TextStyle(color: Color(0xFFB8C3DE), fontSize: 12)),
        ),
        Expanded(child: Divider(color: Color(0x33FFFFFF))),
      ]),
      const SizedBox(height: 14),
    ]);
  }

  static String _roleLabel(String r) =>
      const {'cashier': 'Cashier', 'kitchen': 'Kitchen', 'stock': 'Stock', 'admin': 'Admin', 'supervisor': 'Supervisor'}[r] ??
      r;

  Future<void> _forget(Map<String, dynamic> u) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${u['name']} from this till?'),
        content: const Text('They can still sign in with their username and password, and set a new PIN.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (go != true) return;
    await QuickPins.forget('${u['uid']}');
    if (mounted) setState(() {});
  }

  Widget _form() {
    return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: BrandMark(size: 72)),
                const SizedBox(height: 16),
                Text(
                  companyDisplayName(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Sign in to start your shift',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFB8C3DE)),
                ),
                const SizedBox(height: 28),
                _quickUsers(),
                TextField(
                  controller: _email,
                  autocorrect: false,
                  autofillHints: const [AutofillHints.username],
                  decoration: const InputDecoration(labelText: 'Username'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _password,
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                  onSubmitted: (_) => _signIn(),
                  decoration: const InputDecoration(labelText: 'Password'),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!,
                      style: const TextStyle(color: Color(0xFFFFB4BC))),
                ],
                const SizedBox(height: 20),
                if (_restart)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('Database changed. Close the app completely and open it again to sign in.',
                        textAlign: TextAlign.center, style: TextStyle(color: Brand.gold, fontWeight: FontWeight.w700)),
                  ),
                FilledButton(
                  onPressed: _busy || _restart ? null : _signIn,
                  child: Text(_busy ? 'Signing in...' : 'Sign in'),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Forgot your password? Ask your admin to set a new one.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFB8C3DE), fontSize: 13),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: _chooseDatabase,
                  icon: Icon(
                    DbProfiles.isPostgres ? Icons.dns : Icons.cloud,
                    size: 16,
                    color: const Color(0xFFB8C3DE),
                  ),
                  label: Text('Database: ${DbProfiles.activeName}',
                      style: const TextStyle(color: Color(0xFFB8C3DE), fontSize: 13)),
                ),
                ListenableBuilder(
                  listenable: LicenseService.instance,
                  builder: (context, _) {
                    final l = LicenseService.instance;
                    final soon = l.expiringSoon;
                    return TextButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (ctx) => LicenseScreen(onClose: () => Navigator.of(ctx).pop()))),
                      icon: Icon(Icons.vpn_key, size: 16, color: soon ? Brand.gold : const Color(0xFFB8C3DE)),
                      label: Text(
                          soon
                              ? 'License ends in ${l.daysLeft < 1 ? 'less than a day' : '${l.daysLeft} day${l.daysLeft == 1 ? '' : 's'}'} - tap to enter a new key'
                              : 'License until ${LicenseService.fmt(l.expires)}',
                          style: TextStyle(
                              color: soon ? Brand.gold : const Color(0xFFB8C3DE),
                              fontSize: 13,
                              fontWeight: soon ? FontWeight.w700 : FontWeight.w400)),
                    );
                  },
                ),
              ],
            );
  }
}
