import '../data/local_store.dart';
import 'cash_drawer.dart';

/// Cash drawer plugged into the slip printer (RJ11). This till only; works with no internet.
/// Mode: 'off' (default), 'pin2' (most drawers) or 'pin5'.
class CashDrawer {
  static String get mode => (LocalStore.getMeta('cash_drawer') as String?) ?? 'off';
  static Future<void> setMode(String m) => LocalStore.setMeta('cash_drawer', m);
  static bool get on => mode != 'off';

  /// Called when cash is taken for a sale. Never throws: a drawer problem must not stop the sale.
  static Future<void> openForCash() async {
    if (!on || LocalStore.training) return;
    try {
      await sendDrawerPulse(LocalStore.getMeta('printer_name') as String?, mode == 'pin5');
    } catch (_) {}
  }

  /// The Test button: tells the person what happened.
  static Future<String> test() async {
    final r = await sendDrawerPulse(LocalStore.getMeta('printer_name') as String?, mode == 'pin5');
    return r ?? 'Sent. The drawer should have opened.';
  }
}
