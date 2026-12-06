import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import 'license_service.dart';

/// Shown instead of the app when there is no valid license. Also opened from the
/// sign-in screen so a key can be replaced before it runs out.
class LicenseScreen extends StatefulWidget {
  const LicenseScreen({super.key, this.onClose});

  /// Set when opened voluntarily (shows a Close button).
  final VoidCallback? onClose;

  @override
  State<LicenseScreen> createState() => _LicenseScreenState();
}

class _LicenseScreenState extends State<LicenseScreen> {
  final _key = TextEditingController();
  String? _error;
  bool _busy = false;

  Future<void> _paste() async {
    final d = await Clipboard.getData('text/plain');
    if (d?.text != null) setState(() => _key.text = d!.text!.trim());
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await LicenseService.instance.activate(_key.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
    if (err == null) {
      _key.clear();
      widget.onClose?.call();
    }
  }

  String _headline(LicenseService s) {
    switch (s.state) {
      case LicenseState.expired:
        return 'Your license expired on ${LicenseService.fmt(s.expires)}';
      case LicenseState.notYet:
        return 'This license starts on ${LicenseService.fmt(s.starts)}';
      case LicenseState.invalid:
        return 'The saved license key is not valid';
      case LicenseState.missing:
        return 'Enter your license key';
      case LicenseState.valid:
        return 'License active until ${LicenseService.fmt(s.expires)}';
      case LicenseState.wrongStore:
        return 'This license key is for another store';
      case LicenseState.tooManyTills:
        return 'All the tills on this license are in use';
    }
  }

  String _explain(LicenseService s) {
    switch (s.state) {
      case LicenseState.wrongStore:
        return 'The key was made for a different store database. Send your supplier this store\'s code '
            '(below) and paste the key made for it.';
      case LicenseState.tooManyTills:
        return 'This license covers ${s.info?.tills ?? 0} till${(s.info?.tills ?? 0) == 1 ? '' : 's'} and this is till '
            'number ${s.tillRank ?? '?'}. On another till an admin can remove a till that is no longer used '
            '(Settings > Licence & tills), or ask your supplier for a key with more tills.';
      default:
        return 'Paste the license key you were given. Your sales and data are not touched. '
            'The till opens again as soon as a valid key is saved.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = LicenseService.instance;
    return Scaffold(
      backgroundColor: Brand.navy,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Icon(Icons.vpn_key, color: Brand.gold, size: 44),
                    const SizedBox(height: 12),
                    Text(_headline(s),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Brand.navy)),
                    if (s.customer.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text('Licensed to ${s.customer}',
                          textAlign: TextAlign.center, style: const TextStyle(color: Brand.muted)),
                    ],
                    const SizedBox(height: 12),
                    Text(_explain(s), textAlign: TextAlign.center, style: const TextStyle(color: Brand.muted)),
                    if (LicenseService.storeCode != null) ...[
                      const SizedBox(height: 10),
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        SelectableText('Store code: ${LicenseService.storeCode}',
                            style: const TextStyle(fontWeight: FontWeight.w800, color: Brand.navy, fontSize: 16)),
                        IconButton(
                          tooltip: 'Copy the store code',
                          icon: const Icon(Icons.copy, size: 18),
                          onPressed: () => Clipboard.setData(ClipboardData(text: LicenseService.storeCode!)),
                        ),
                      ]),
                    ],
                    const SizedBox(height: 16),
                    TextField(
                      controller: _key,
                      minLines: 3,
                      maxLines: 5,
                      style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
                      decoration: const InputDecoration(
                        labelText: 'License key',
                        hintText: 'RPOS2-... or RPOS1-...',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Text(_error!, style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w600)),
                    ],
                    const SizedBox(height: 12),
                    Row(children: [
                      OutlinedButton.icon(
                        onPressed: _paste,
                        icon: const Icon(Icons.content_paste, size: 18),
                        label: const Text('Paste'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: _busy ? null : _save,
                          child: Text(_busy ? 'Checking...' : 'Save license key'),
                        ),
                      ),
                    ]),
                    if (widget.onClose != null)
                      TextButton(onPressed: widget.onClose, child: const Text('Close')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
