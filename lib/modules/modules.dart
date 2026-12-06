import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../license/license_service.dart';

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
    return m is Map ? (Map<String, dynamic>.from(m)..remove('_changed')) : <String, dynamic>{};
  }

  /// What is sent to the database for a change: everything this till knows, plus the list of
  /// switches that changed. The database takes only those (so an old copy here never undoes a
  /// change made on another till); a database without that update simply stores it all, as before.
  static Map<String, dynamic> changePayload(Map<String, dynamic> changes) =>
      {...all, ...changes, '_changed': changes.keys.toList()};

  /// Switched on by an admin and included in the licence (old licence keys include everything).
  static bool on(String key) => all[key] == true && LicenseService.instance.allowsModule(key);

  /// Whether the licence includes this module (it can then be switched on under Settings > Modules).
  static bool licensed(String key) => LicenseService.instance.allowsModule(key);

  /// False when the database has not had the modules update (041) yet: switches cannot be saved.
  static bool get available => companyRow()?.containsKey('modules') ?? false;

  /// A module setting, e.g. Modules.value('loyalty_needed', 10).
  static T value<T>(String key, T fallback) {
    final v = all[key];
    if (v == null) return fallback;
    if (T == int && v is num) return v.toInt() as T;
    if (T == double && v is num) return v.toDouble() as T;
    return v is T ? v : fallback;
  }

  /// Saves module switches or settings for every till (admin only; synced like other settings).
  /// Each change is its own upload naming the switches it changed, so two tills changing different
  /// switches (or one with an old copy) never undo each other.
  static Future<void> set(Map<String, dynamic> changes) async {
    final next = {...all, ...changes};
    if (companyRow()?['id'] == 1) {
      await LocalStore.setCached('company_settings', 1, {'modules': next});
      await LocalStore.sendPatch('company_settings', 1, {'modules': changePayload(changes)});
    } else {
      await LocalStore.insert('company_settings', {'id': 1, 'modules': next});
    }
    _offKitchenAt = null;
    SyncService.instance.syncNow();
  }

  /// Blind cash-up module: whether the person counting must not see the expected amount.
  /// Anyone but an admin always counts blind (even after saving). An admin counts blind only with
  /// "Admins count blind too" on, and only until the count is saved.
  static bool blindCount({required bool isAdmin, required bool saved}) {
    if (!on(blindCashup)) return false;
    if (!isAdmin) return true;
    return value<bool>('blind_cashup_admins', false) && !saved;
  }

  // Products kept off the kitchen, worked out at most every 2 seconds (the kitchen screen asks often).
  static Set<dynamic> _offKitchen = const {};
  static DateTime? _offKitchenAt;
  static Set<dynamic> get _offKitchenIds {
    final now = DateTime.now();
    if (_offKitchenAt == null || now.difference(_offKitchenAt!) > const Duration(seconds: 2)) {
      _offKitchen = {
        for (final p in LocalStore.rows('products'))
          if (p['send_to_kitchen'] == false) p['id'],
      };
      _offKitchenAt = now;
    }
    return _offKitchen;
  }

  /// Forgets the worked-out kitchen list (it is worked out again on the next check).
  static void forgetKitchenList() => _offKitchenAt = null;

  /// Kitchen module: whether an order line goes to the kitchen screen and kitchen slip.
  /// With the module off, everything goes to the kitchen (as before).
  static bool forKitchen(Map<String, dynamic> item) {
    if (!on(kitchenItems)) return true;
    return !_offKitchenIds.contains(item['product_id']);
  }
}
