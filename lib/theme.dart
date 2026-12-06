import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';

import 'data/local_store.dart';

/// The app's colours. Navy and gold are the standard ones; an admin can choose another theme under
/// Settings > Company (see [AppTheme]). Paid / cancelled / warning colours never change.
class Brand {
  static Palette get _p => AppTheme.instance.palette;
  static Color get navy => _p.navy; // main colour: top bar, headings, selected items
  static Color get navyLight => _p.navyLight;
  static Color get navyDark => _p.navyDark;
  static Color get gold => _p.gold; // accent: main buttons, highlights
  static Color get onGold => _p.onGold; // text on the accent colour
  static Color get background => _p.background;
  static Color get border => _p.border;
  static Color get muted => _p.muted;
  static Color get tint => _p.tint; // very light panel colour
  static Color get line => _p.line; // stronger light line
  static const green = Color(0xFF17794A);
  static const red = Color(0xFFC8283A);
  static const amber = Color(0xFFF2B230);
}

class Palette {
  final Color navy, navyLight, navyDark, gold, onGold, background, border, muted, tint, line;
  const Palette({
    required this.navy,
    required this.navyLight,
    required this.navyDark,
    required this.gold,
    required this.onGold,
    required this.background,
    required this.border,
    required this.muted,
    required this.tint,
    required this.line,
  });

  /// The standard navy and gold, exactly as the app has always looked.
  static const standard = Palette(
    navy: Color(0xFF1A2F6C),
    navyLight: Color(0xFF2C4585),
    navyDark: Color(0xFF101E48),
    gold: Color(0xFFE8A900),
    onGold: Color(0xFF1A2F6C),
    background: Color(0xFFE9EDF5),
    border: Color(0xFFD5DBE8),
    muted: Color(0xFF4F5F83),
    tint: Color(0xFFF0F3FA),
    line: Color(0xFFB8C3DE),
  );

  static Color _mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;

  /// Works the rest of the colours out of a main colour and an accent colour, keeping text readable.
  static Palette derive(Color primary, Color accent) {
    var p = primary;
    // The main colour carries white text: make it dark enough.
    for (var i = 0; i < 12 && _contrast(p, Colors.white) < 4.5; i++) {
      p = _mix(p, Colors.black, 0.1);
    }
    var a = accent;
    // The accent carries text in the main colour: keep them apart.
    for (var i = 0; i < 40 && _contrast(a, p) < 3.5; i++) {
      a = _mix(a, Colors.white, 0.1);
    }
    const grey = Color(0xFF7B8190);
    return Palette(
      navy: p,
      navyLight: _mix(p, Colors.white, 0.14),
      navyDark: _mix(p, Colors.black, 0.35),
      gold: a,
      onGold: _contrast(a, p) >= 4.5 ? p : (_contrast(a, Colors.black) > _contrast(a, Colors.white) ? Colors.black : Colors.white),
      background: _mix(Colors.white, p, 0.09),
      border: _mix(Colors.white, p, 0.17),
      muted: _mix(p, grey, 0.4),
      tint: _mix(Colors.white, p, 0.05),
      line: _mix(Colors.white, p, 0.30),
    );
  }

  static double _contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }
}

class ThemeChoice {
  final String id, name;
  final int primary, accent;
  const ThemeChoice(this.id, this.name, this.primary, this.accent);
}

/// The colour theme of this store. Saved with the company settings (Modules table key "ui_theme"), so every
/// till gets it; a copy is kept on each device so the till starts in the right colours with no connection.
class AppTheme extends ChangeNotifier {
  AppTheme._();
  static final instance = AppTheme._();

  static const choices = [
    ThemeChoice('standard', 'Navy & gold', 0xFF1A2F6C, 0xFFE8A900),
    ThemeChoice('forest', 'Forest green', 0xFF14532D, 0xFFF2B230),
    ThemeChoice('charcoal', 'Charcoal & orange', 0xFF2B2F36, 0xFFF28C28),
    ThemeChoice('burgundy', 'Burgundy & gold', 0xFF7A1F2E, 0xFFF0B429),
    ThemeChoice('teal', 'Teal & coral', 0xFF0F5E63, 0xFFF4A259),
    ThemeChoice('plum', 'Plum & yellow', 0xFF4B2A7B, 0xFFF2C94C),
    ThemeChoice('ocean', 'Ocean blue', 0xFF0B4F8A, 0xFFFFB703),
    ThemeChoice('black', 'Black & yellow', 0xFF1B1B1B, 0xFFFFD400),
  ];

  Palette palette = Palette.standard;
  String id = 'standard';
  String _last = '';
  DateTime? _localAt; // when an admin last chose a theme on this till

  Palette _make(String id, int? primary, int? accent) {
    if (id == 'standard') return Palette.standard;
    if (id == 'custom' && primary != null && accent != null) return Palette.derive(Color(primary), Color(accent));
    for (final c in choices) {
      if (c.id == id) return Palette.derive(Color(c.primary), Color(c.accent));
    }
    return Palette.standard;
  }

  /// Takes a saved theme ({preset, primary, accent}); does nothing when it is the one already showing.
  void applyConfig(dynamic cfg, {bool cache = true, bool fromUser = false}) {
    if (fromUser) _localAt = DateTime.now();
    var pid = 'standard';
    int? pr, ac;
    if (cfg is Map) {
      pid = '${cfg['preset'] ?? 'standard'}';
      pr = int.tryParse('${cfg['primary'] ?? ''}');
      ac = int.tryParse('${cfg['accent'] ?? ''}');
    }
    final key = '$pid/$pr/$ac';
    if (key == _last) return;
    _last = key;
    id = pid;
    palette = _make(pid, pr, ac);
    if (cache) {
      try {
        LocalStore.setMeta('ui_theme', jsonEncode({'preset': pid, 'primary': pr, 'accent': ac}));
      } catch (_) {}
    }
    notifyListeners();
    // Widgets that read colours while they build are rebuilt, wherever they are on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      void rebuild(Element e) {
        e.markNeedsBuild();
        e.visitChildren(rebuild);
      }

      final root = WidgetsBinding.instance.rootElement;
      if (root != null) rebuild(root);
    });
  }

  /// At start, from the copy kept on this device.
  void loadCache() {
    try {
      final c = LocalStore.getMeta('ui_theme');
      if (c is String && c.isNotEmpty) applyConfig(jsonDecode(c), cache: false);
    } catch (_) {}
  }

  /// From the company settings whenever they change.
  void syncFrom(Map<String, dynamic>? company) {
    // Just chosen on this till: an older copy still arriving from the server must not undo it.
    final at = _localAt;
    if (at != null && DateTime.now().difference(at) < const Duration(seconds: 45)) return;
    final m = company?['modules'];
    if (m is Map && m.containsKey('ui_theme')) {
      applyConfig(m['ui_theme']);
    } else if (m is Map) {
      applyConfig(null);
    }
  }

  /// A custom colour pair as the colours the app will really show (after the readability check).
  static Palette preview(int primary, int accent) => Palette.derive(Color(primary), Color(accent));
}

ThemeData buildTheme() {
  final scheme = ColorScheme(
    brightness: Brightness.light,
    primary: Brand.navy,
    onPrimary: Colors.white,
    secondary: Brand.gold,
    onSecondary: Brand.onGold,
    error: Brand.red,
    onError: Colors.white,
    surface: Colors.white,
    onSurface: Brand.navy,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: Brand.background,
    appBarTheme: AppBarTheme(
      backgroundColor: Brand.navy,
      foregroundColor: Colors.white,
      elevation: 0,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Brand.gold,
        foregroundColor: Brand.onGold,
        minimumSize: const Size(0, 52),
        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: Brand.border),
      ),
    ),
  );
}
