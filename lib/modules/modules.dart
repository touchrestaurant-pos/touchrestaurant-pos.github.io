import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';

/// Optional modules, switched on and off by an admin under Settings > Modules.
///
/// The switches and module settings live in company_settings.modules (one small jsonb value),
/// so every till gets them with the normal sync and they work offline. With a module off, the
/// app behaves exactly as it did before the module existed.
class Modules {
  Modules._();

  static const blindCashup = 'blind_cashup';
  static const kitchenItems = 'kitchen_items';
  static const busyTables = 'busy_tables';
  static const dashboard = 'dashboard_plus';
  static const poSuggestions = 'po_suggestions';
  static const backup = 'auto_backup';
  static const staffHours = 'staff_hours';
  static const cardMachine = 'card_machine';
  static const wholeUnits = 'whole_units';
  static const receiptsLoyalty = 'receipts_loyalty';

  static Map<String, dynamic> get all {
    final m = companyRow()?['modules'];
    return m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
  }

  static bool on(String key) => all[key] == true;

  /// A module setting, e.g. Modules.value('loyalty_needed', 10).
  static T value<T>(String key, T fallback) {
    final v = all[key];
    if (v == null) return fallback;
    if (T == int && v is num) return v.toInt() as T;
    if (T == double && v is num) return v.toDouble() as T;
    return v is T ? v : fallback;
  }

  /// Saves module switches or settings for every till (admin only; synced like other settings).
  static Future<void> set(Map<String, dynamic> changes) async {
    final next = {...all, ...changes};
    if (companyRow()?['id'] == 1) {
      await LocalStore.patch('company_settings', 1, {'modules': next});
    } else {
      await LocalStore.insert('company_settings', {'id': 1, 'modules': next});
    }
    SyncService.instance.syncNow();
  }

  /// Kitchen module: whether an order line goes to the kitchen screen and kitchen slip.
  /// With the module off, everything goes to the kitchen (as before).
  static bool forKitchen(Map<String, dynamic> item) {
    if (!on(kitchenItems)) return true;
    final p = LocalStore.row('products', item['product_id']);
    return p?['send_to_kitchen'] != false;
  }
}
