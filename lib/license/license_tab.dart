import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/local_store.dart';
import '../data/repo.dart';
import '../theme.dart';
import 'license_screen.dart';
import 'license_service.dart';
import 'till_registry.dart';

/// Settings > Licence & tills: what the licence covers, this store's code (for a key locked to
/// this store), and every till that has reported in, with its app version and unsent changes.
class LicenseCard extends StatefulWidget {
  const LicenseCard({super.key});

  @override
  State<LicenseCard> createState() => _LicenseCardState();
}

class _LicenseCardState extends State<LicenseCard> {
  List<Map<String, dynamic>>? _tills;
  String? _error;
  bool _loading = false;
  late final TextEditingController _name = TextEditingController(text: TillRegistry.deviceName);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      await TillRegistry.instance.report();
      final rows = await TillRegistry.list();
      if (!mounted) return;
      setState(() {
        _tills = rows;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'The list of tills needs the store server (and the app update on it). $e'.split('\n').first);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _remove(Map<String, dynamic> t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${t['name']}?'),
        content: const Text('Use this for a till that is no longer used (sold, broken or reinstalled). '
            'If it is still in use it adds itself back as the newest till the next time it reports in.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await TillRegistry.remove('${t['id']}');
      await _load();
    } catch (e) {
      setState(() => _error = 'Could not remove it: $e');
    }
  }

  Future<void> _saveName() async {
    await LocalStore.setMeta('device_name', _name.text.trim());
    await _load();
  }

  String _ago(dynamic v) {
    final t = parseTime(v);
    if (t == null) return '-';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 2) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 48) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }

  @override
  Widget build(BuildContext context) {
    final s = LicenseService.instance;
    final code = LicenseService.storeCode;
    final i = s.info;
    final me = TillRegistry.deviceId;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Licence', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Brand.navy)),
            const SizedBox(height: 8),
            if (i == null)
              const Text('No licence key on this till.')
            else ...[
              Text('Licensed to ${s.customer}', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text('From ${LicenseService.fmt(s.starts)} until ${LicenseService.fmt(s.expires)}'
                  '${s.inGrace ? ' (ended, ${s.graceLeft} days of grace left)' : ' (${s.daysLeft} days left)'}'),
              Text(s.planText, style: const TextStyle(color: Brand.muted)),
              if (i.tills > 0 && s.tillCount != null)
                Text('${s.tillCount} of ${i.tills} till${i.tills == 1 ? '' : 's'} in use (last 30 days).',
                    style: TextStyle(color: s.tillCount! > i.tills ? Brand.red : Brand.muted, fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: Text(code == null ? 'Store code: shown once this till is connected to the store database.' : 'Store code: $code',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              if (code != null)
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Store code copied')));
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copy'),
                ),
            ]),
            const Text('Send the store code to your supplier for a key that only works in this store. '
                'A key pasted on any till is shared with every till in the store.',
                style: TextStyle(color: Brand.muted, fontSize: 12)),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (ctx) => LicenseScreen(onClose: () => Navigator.of(ctx).pop()),
              )).then((_) {
                LicenseService.instance.shareWithTills(isAdmin: true);
                if (mounted) setState(() {});
              }),
              icon: const Icon(Icons.vpn_key_outlined),
              label: const Text('Enter a new licence key'),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Expanded(
                child: Text('Tills in this store', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Brand.navy)),
              ),
              IconButton(tooltip: 'Refresh', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
            ]),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'This till\'s name', isDense: true),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(onPressed: _saveName, child: const Text('Save name')),
            ]),
            const SizedBox(height: 8),
            if (_error != null) Text(_error!, style: const TextStyle(color: Brand.red)),
            if (_loading && _tills == null) const LinearProgressIndicator(),
            for (final t in _tills ?? const <Map<String, dynamic>>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(t['is_server'] == true ? Icons.dns_outlined : Icons.point_of_sale_outlined,
                    color: t['id'] == me ? Brand.gold : Brand.navy),
                title: Text('${t['name']}${t['id'] == me ? ' (this till)' : ''}${t['is_server'] == true ? ' · server' : ''}'),
                subtitle: Text([
                  'Version ${t['app_version']}',
                  'seen ${_ago(t['last_seen'])}',
                  if ('${t['last_user'] ?? ''}'.isNotEmpty) 'by ${t['last_user']}',
                  if (n(t['pending']) > 0) '${t['pending']} changes not sent',
                ].join(' · ')),
                trailing: t['id'] == me
                    ? null
                    : IconButton(
                        tooltip: 'Remove this till',
                        icon: const Icon(Icons.delete_outline, color: Brand.red),
                        onPressed: () => _remove(t),
                      ),
              ),
          ]),
        ),
      ),
    ]);
  }
}
