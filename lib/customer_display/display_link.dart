import '../data/repo.dart';
import '../widgets/brand_mark.dart';
import 'display_link_io.dart' if (dart.library.js_interop) 'display_link_web.dart' as impl;

/// The till side of the customer display: a second window (same app, started
/// with `--customer-display`) on the other monitor that shows the order being
/// rung up. The till sends it the order over a private connection on this PC.
///
/// Whether a PC has a customer display is a setting of that PC only
/// (Settings > Customer display), because not every till has a second screen.
class CustomerDisplay {
  CustomerDisplay._();
  static final instance = CustomerDisplay._();

  /// True on platforms that can show a second window (the Windows till).
  bool get supported => impl.supported;

  /// Is the customer display switched on for this PC?
  bool get enabled => impl.isEnabled();

  Future<void> setEnabled(bool on) async {
    await impl.setEnabled(on);
    if (on && !_sent) showIdle();
  }

  /// Opens the display window if this PC has it switched on. Call once at start-up.
  Future<void> startIfEnabled() async {
    await impl.startIfEnabled();
    if (!_sent) showIdle();
  }

  /// Shows (or re-shows) the display window.
  Future<void> open() async {
    await impl.open();
    if (!_sent) showIdle();
  }

  /// Whether the display window is running now.
  bool get running => impl.running;

  DateTime? _thanksUntil;
  bool _sent = false;

  /// Current order. An empty [lines] list shows the welcome screen.
  void showOrder({
    required List<Map<String, dynamic>> lines,
    required double total,
    required double discount,
    required double vat,
    String? orderType,
    String? table,
  }) {
    if (!enabled) return;
    if (lines.isEmpty && _thanksUntil != null && DateTime.now().isBefore(_thanksUntil!)) return;
    if (lines.isNotEmpty) _thanksUntil = null;
    _sent = true;
    impl.send({
      'mode': lines.isEmpty ? 'idle' : 'order',
      'company': companyDisplayName(),
      'logo': '${companyRow()?['logo_url'] ?? ''}',
      'lines': lines,
      'total': total,
      'discount': discount,
      'vat': vat,
      'order_type': orderType,
      'table': table,
    });
  }

  /// After payment: thank the customer and show any change due.
  void showThanks({required double total, required double change}) {
    if (!enabled) return;
    _thanksUntil = DateTime.now().add(const Duration(seconds: 10));
    impl.send({
      'mode': 'paid',
      'company': companyDisplayName(),
      'logo': '${companyRow()?['logo_url'] ?? ''}',
      'total': total,
      'change': change,
    });
  }

  /// Welcome screen.
  void showIdle() => showOrder(lines: const [], total: 0, discount: 0, vat: 0);
}
