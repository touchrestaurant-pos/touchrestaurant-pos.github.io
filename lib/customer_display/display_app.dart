import 'dart:async';
import 'dart:convert';

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../platform/window_mode.dart';
import '../widgets/wallpaper_slideshow.dart';

import 'display_client_io.dart' if (dart.library.js_interop) 'display_client_web.dart';

/// The window the customer sees: what they are buying and the total.
/// Started by the till with `--customer-display`; it keeps no data of its own.
// The customer screen is deliberately NOT themed: always the same plain, high-contrast look
// (dark text on white, one big total) so it is easy to read whatever colours the till uses.
const _ink = Color(0xFF111111);
const _soft = Color(0xFF555555);
const _page = Color(0xFFF4F5F7);
const _bar = Color(0xFF1F2933);
const _ok = Color(0xFF1B7F3B);

final _displayNavigator = GlobalKey<NavigatorState>();

void runCustomerDisplay() {
  WidgetsFlutterBinding.ensureInitialized();
  // Fill the customer's screen (the one that is not the main screen). With one screen only it
  // stays a normal window. Esc asks before leaving full screen, F11 goes back.
  WindowMode.instance.installKeys(_displayNavigator);
  WindowMode.instance.screens().then((n) {
    if (n > 1) WindowMode.instance.set(true, target: 'secondary');
  });
  runApp(const _DisplayApp());
}

String _rand(num v) {
  final neg = v < 0;
  final s = v.abs().toStringAsFixed(2);
  final parts = s.split('.');
  final whole = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ' ');
  return '${neg ? '-' : ''}R$whole.${parts[1]}';
}

class _DisplayApp extends StatelessWidget {
  const _DisplayApp();

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Customer display',
        navigatorKey: _displayNavigator,
        debugShowCheckedModeBanner: false,
        theme: ThemeData(useMaterial3: true, colorScheme: ColorScheme.fromSeed(seedColor: _bar), scaffoldBackgroundColor: _page),
        home: const _DisplayScreen(),
      );
}

class _DisplayScreen extends StatefulWidget {
  const _DisplayScreen();

  @override
  State<_DisplayScreen> createState() => _DisplayScreenState();
}

class _DisplayScreenState extends State<_DisplayScreen> {
  Map<String, dynamic> _s = const {'mode': 'idle'};
  List<Uint8List> _walls = const [];
  int _wallSeconds = 8;
  Timer? _back;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    runDisplayClient(_onState, (_) {});
  }

  void _onState(Map<String, dynamic> s) {
    if (s['mode'] == 'wallpapers') {
      if (!mounted) return;
      setState(() {
        _walls = [for (final i in (s['images'] as List? ?? const [])) base64Decode('$i')];
        _wallSeconds = ((s['seconds'] as num?) ?? 8).toInt();
      });
      return;
    }
    _back?.cancel();
    if (s['mode'] == 'paid') {
      _back = Timer(const Duration(seconds: 10), () {
        if (mounted) setState(() => _s = {..._s, 'mode': 'idle', 'lines': const []});
      });
    }
    if (!mounted) return;
    setState(() => _s = s);
    if (s['mode'] == 'order') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      });
    }
  }

  @override
  void dispose() {
    _back?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Widget _logo(double size) {
    final url = '${_s['logo'] ?? ''}';
    final name = '${_s['company'] ?? ''}'.trim();
    final initials = name.isEmpty
        ? 'R'
        : name.split(RegExp(r'\s+')).take(2).map((w) => w[0].toUpperCase()).join();
    Widget fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: _bar, borderRadius: BorderRadius.circular(size * 0.26)),
      child: Text(initials,
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: size * 0.42)),
    );
    Widget? img;
    if (url.startsWith('http')) {
      img = Image.network(url, width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, __, ___) => fallback);
    } else if (url.startsWith('data:')) {
      try {
        img = Image.memory(base64Decode(url.substring(url.indexOf(',') + 1)),
            width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, __, ___) => fallback);
      } catch (_) {}
    }
    return img == null ? fallback : ClipRRect(borderRadius: BorderRadius.circular(size * 0.26), child: img);
  }

  @override
  Widget build(BuildContext context) {
    final mode = '${_s['mode']}';
    final w = MediaQuery.of(context).size.width;
    final k = (w / 1280).clamp(0.6, 2.5); // scale text with the screen
    final company = '${_s['company'] ?? ''}';

    Widget body;
    if (mode == 'order') {
      final lines = (_s['lines'] as List? ?? const []).cast<Map>();
      final discount = ((_s['discount'] as num?) ?? 0).toDouble();
      final vat = ((_s['vat'] as num?) ?? 0).toDouble();
      final total = ((_s['total'] as num?) ?? 0).toDouble();
      body = Column(children: [
        Expanded(
          child: Container(
            margin: EdgeInsets.fromLTRB(40 * k, 8, 40 * k, 0),
            padding: EdgeInsets.symmetric(horizontal: 28 * k, vertical: 12 * k),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18)),
            child: ListView.separated(
              controller: _scroll,
              itemCount: lines.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final l = lines[i];
                final notes = '${l['notes'] ?? ''}'.trim();
                return Padding(
                  padding: EdgeInsets.symmetric(vertical: 12 * k),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                        width: 70 * k,
                        child: Text('${l['qty']} x',
                            style: TextStyle(fontSize: 26 * k, fontWeight: FontWeight.w700, color: _soft))),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${l['name']}',
                            style: TextStyle(fontSize: 28 * k, fontWeight: FontWeight.w700, color: _ink)),
                        if (notes.isNotEmpty)
                          Text(notes, style: TextStyle(fontSize: 20 * k, color: _soft)),
                        if ((l['qty'] as num) > 1)
                          Text('${_rand(l['unit'] as num)} each',
                              style: TextStyle(fontSize: 20 * k, color: _soft)),
                      ]),
                    ),
                    Text(_rand(l['total'] as num),
                        style: TextStyle(fontSize: 28 * k, fontWeight: FontWeight.w700, color: _ink)),
                  ]),
                );
              },
            ),
          ),
        ),
        Container(
          width: double.infinity,
          color: _bar,
          padding: EdgeInsets.fromLTRB(40 * k, 18 * k, 40 * k, 24 * k),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            if (discount > 0.005 || vat > 0.005)
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (discount > 0.005)
                    Text('Discount  -${_rand(discount)}',
                        style: TextStyle(fontSize: 22 * k, color: Colors.white)),
                  if (vat > 0.005)
                    Text('Includes VAT  ${_rand(vat)}', style: TextStyle(fontSize: 22 * k, color: Colors.white)),
                ]),
              )
            else
              const Spacer(),
            Text('TOTAL  ', style: TextStyle(fontSize: 34 * k, fontWeight: FontWeight.w700, color: Colors.white)),
            Text(_rand(total), style: TextStyle(fontSize: 76 * k, fontWeight: FontWeight.w800, color: Colors.white)),
          ]),
        ),
      ]);
    } else if (mode == 'paid') {
      final change = ((_s['change'] as num?) ?? 0).toDouble();
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.check_circle, size: 120 * k, color: _ok),
          SizedBox(height: 16 * k),
          Text('Thank you!', style: TextStyle(fontSize: 72 * k, fontWeight: FontWeight.w800, color: _ink)),
          SizedBox(height: 12 * k),
          Text('Paid  ${_rand(((_s['total'] as num?) ?? 0))}',
              style: TextStyle(fontSize: 34 * k, color: _soft)),
          if (change > 0.005) ...[
            SizedBox(height: 28 * k),
            Text('Your change', style: TextStyle(fontSize: 30 * k, color: _soft)),
            Text(_rand(change), style: TextStyle(fontSize: 80 * k, fontWeight: FontWeight.w800, color: _ink)),
          ],
        ]),
      );
    } else {
      final fg = _walls.isEmpty ? _ink : Colors.white;
      final welcome = Column(mainAxisSize: MainAxisSize.min, children: [
        _logo(160 * k),
        SizedBox(height: 28 * k),
        Text('Welcome', style: TextStyle(fontSize: 80 * k, fontWeight: FontWeight.w800, color: fg)),
        if (company.isNotEmpty)
          Text(company, style: TextStyle(fontSize: 36 * k, color: fg, fontWeight: FontWeight.w600)),
      ]);
      body = _walls.isEmpty
          ? Center(child: welcome)
          : Stack(fit: StackFit.expand, children: [
              WallpaperSlideshow(images: _walls, seconds: _wallSeconds),
              Container(color: const Color(0x66061433)),
              Center(
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 56 * k, vertical: 32 * k),
                  decoration: BoxDecoration(
                      color: const Color(0xCC1F2933), borderRadius: BorderRadius.circular(28 * k)),
                  child: welcome,
                ),
              ),
            ]);
    }

    return Scaffold(
      backgroundColor: _page,
      body: SafeArea(
        child: Column(children: [
          if (mode == 'order')
            Padding(
              padding: EdgeInsets.fromLTRB(40 * k, 24 * k, 40 * k, 12 * k),
              child: Row(children: [
                _logo(56 * k),
                SizedBox(width: 16 * k),
                Expanded(
                  child: Text(company,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 32 * k, fontWeight: FontWeight.w800, color: _ink)),
                ),
                Text('Your order', style: TextStyle(fontSize: 28 * k, fontWeight: FontWeight.w700, color: _soft)),
              ]),
            ),
          Expanded(child: body),
        ]),
      ),
    );
  }
}
