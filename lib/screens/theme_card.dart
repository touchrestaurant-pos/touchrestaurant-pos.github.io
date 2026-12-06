import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dart:typed_data';

import '../data/logo_colors.dart';
import '../data/logo_store.dart';
import '../data/repo.dart';
import '../modules/modules.dart';
import '../theme.dart';

/// Settings > Company: the colours of the app for every till of the store.
class ThemeCard extends StatefulWidget {
  const ThemeCard({super.key});

  @override
  State<ThemeCard> createState() => _ThemeCardState();
}

class _ThemeCardState extends State<ThemeCard> {
  static const _mains = [
    0xFF1A2F6C, 0xFF14532D, 0xFF2B2F36, 0xFF7A1F2E, 0xFF0F5E63, 0xFF4B2A7B,
    0xFF0B4F8A, 0xFF1B1B1B, 0xFF5B3A1E, 0xFF7A2E5A, 0xFF1F3B2D, 0xFF2C2C54,
  ];
  static const _accents = [
    0xFFE8A900, 0xFFF2B230, 0xFFF28C28, 0xFFF0B429, 0xFFF4A259, 0xFFFFD400,
    0xFFFFB703, 0xFFE4572E, 0xFF2EC4B6, 0xFF8BC34A, 0xFFFF6F91, 0xFF5FA8FF,
  ];

  late int _main;
  late int _accent;
  final _mainHex = TextEditingController();
  final _accentHex = TextEditingController();
  String? _note;

  @override
  void initState() {
    super.initState();
    final c = AppTheme.instance.palette;
    _main = c.navy.toARGB32();
    _accent = c.gold.toARGB32();
    _syncHex();
  }

  @override
  void dispose() {
    _mainHex.dispose();
    _accentHex.dispose();
    super.dispose();
  }

  String _hex(int c) => (c & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  void _syncHex() {
    _mainHex.text = _hex(_main);
    _accentHex.text = _hex(_accent);
  }

  int? _parse(String t) {
    final h = t.trim().replaceAll('#', '');
    if (h.length != 6) return null;
    final v = int.tryParse(h, radix: 16);
    return v == null ? null : 0xFF000000 | v;
  }

  Future<void> _save(Map<String, dynamic> cfg) async {
    AppTheme.instance.applyConfig(cfg, fromUser: true);
    if (!Modules.available) {
      setState(() => _note = 'Applied on this till only: the store database needs its update before the colours can be shared with other tills.');
      return;
    }
    try {
      await Modules.set({'ui_theme': cfg});
      if (mounted) setState(() => _note = 'Saved. Every till shows these colours within a minute.');
    } catch (_) {
      if (mounted) setState(() => _note = 'Applied here. It could not be saved for the other tills just now.');
    }
  }

  bool _reading = false;

  /// Takes the main and accent colour from the company logo (the colours are only filled in below;
  /// nothing changes until "Use these colours" is pressed).
  Future<void> _fromLogo() async {
    final url = '${companyRow()?['logo_url'] ?? ''}';
    if (url.isEmpty) {
      setState(() => _note = 'There is no logo yet. Upload one under Company details above, then try again.');
      return;
    }
    setState(() {
      _reading = true;
      _note = null;
    });
    Uint8List? bytes = LogoStore.bytesOf(url);
    if (bytes == null && url.startsWith('http')) {
      try {
        bytes = (await NetworkAssetBundle(Uri.parse(url)).load('')).buffer.asUint8List();
      } catch (_) {}
    }
    LogoColors? c;
    if (bytes != null) c = await LogoColors.fromBytes(bytes);
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (c == null) {
        _note = bytes == null
            ? 'The logo could not be read just now (a logo kept online needs internet).'
            : 'No clear colours were found in the logo. Pick colours below instead.';
        return;
      }
      _main = c.primary;
      _accent = c.accent ?? Palette.standard.gold.toARGB32();
      _syncHex();
      _note = c.accent == null
          ? 'The logo has one main colour, so the accent is the standard gold. Check the preview, then press "Use these colours".'
          : 'Colours taken from your logo. Check the preview, then press "Use these colours".';
    });
  }

  Widget _swatch(int color, bool selected, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: Color(color),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? Brand.gold : Brand.border, width: selected ? 3 : 1),
          ),
        ),
      );

  Widget _choice(ThemeChoice c) {
    final sel = AppTheme.instance.id == c.id;
    return InkWell(
      onTap: () => _save({'preset': c.id}),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 170,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sel ? Brand.gold : Brand.border, width: sel ? 3 : 1),
        ),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 44,
              height: 44,
              child: Row(children: [
                Expanded(child: Container(color: Color(c.primary))),
                Expanded(child: Container(color: Color(c.accent))),
              ]),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
          if (sel) Icon(Icons.check_circle, color: Brand.green, size: 18),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppTheme.preview(_main, _accent);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Colour theme', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('Choose the colours of the app. Every till of the store shows them, with no internet needed. '
              'Paid (green) and cancelled (red) never change, and receipts stay black and white.',
              style: TextStyle(color: Brand.muted, fontSize: 12)),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [for (final c in AppTheme.choices) _choice(c)]),
          const SizedBox(height: 18),
          Text(AppTheme.instance.id == 'custom' ? 'Your own colours (in use)' : 'Or pick your own colours',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _reading ? null : _fromLogo,
            icon: const Icon(Icons.image_search_outlined),
            label: Text(_reading ? 'Reading the logo...' : 'Use colours from my logo'),
          ),
          const SizedBox(height: 10),
          Text('Main colour (top bar, headings)', style: TextStyle(color: Brand.muted, fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in _mains)
              _swatch(c, _main == c, () => setState(() {
                    _main = c;
                    _syncHex();
                  })),
          ]),
          const SizedBox(height: 10),
          Text('Accent colour (main buttons, highlights)', style: TextStyle(color: Brand.muted, fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final c in _accents)
              _swatch(c, _accent == c, () => setState(() {
                    _accent = c;
                    _syncHex();
                  })),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            SizedBox(
              width: 150,
              child: TextField(
                controller: _mainHex,
                decoration: const InputDecoration(labelText: 'Main colour', prefixText: '#', isDense: true),
                onChanged: (t) {
                  final v = _parse(t);
                  if (v != null) setState(() => _main = v);
                },
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 150,
              child: TextField(
                controller: _accentHex,
                decoration: const InputDecoration(labelText: 'Accent colour', prefixText: '#', isDense: true),
                onChanged: (t) {
                  final v = _parse(t);
                  if (v != null) setState(() => _accent = v);
                },
              ),
            ),
          ]),
          const SizedBox(height: 12),
          // How it will look (after the readability check).
          Container(
            height: 56,
            decoration: BoxDecoration(color: p.background, borderRadius: BorderRadius.circular(10), border: Border.all(color: p.border)),
            child: Row(children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(color: p.navy, borderRadius: const BorderRadius.horizontal(left: Radius.circular(10))),
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: const Text('Your store', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  decoration: BoxDecoration(color: p.gold, borderRadius: BorderRadius.circular(10)),
                  child: Text('Pay R120.00', style: TextStyle(color: p.onGold, fontWeight: FontWeight.w800)),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 4),
          Text('Colours that would be hard to read are lightened or darkened for you.',
              style: TextStyle(color: Brand.muted, fontSize: 12)),
          const SizedBox(height: 12),
          Row(children: [
            FilledButton(
              onPressed: () => _save({
                'preset': 'custom',
                'primary': _main,
                'accent': _accent,
              }),
              child: const Text('Use these colours'),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: () {
                _save({'preset': 'standard'});
                setState(() {
                  final c = Palette.standard;
                  _main = c.navy.toARGB32();
                  _accent = c.gold.toARGB32();
                  _syncHex();
                });
              },
              child: const Text('Back to navy & gold'),
            ),
          ]),
          if (_note != null) ...[
            const SizedBox(height: 8),
            Text(_note!, style: TextStyle(color: Brand.green, fontWeight: FontWeight.w600)),
          ],
        ]),
      ),
    );
  }
}
