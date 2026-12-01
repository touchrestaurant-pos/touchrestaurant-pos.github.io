import 'package:supabase_flutter/supabase_flutter.dart';

import 'local_store.dart';
import 'repo.dart';
import 'app_db.dart';

/// Customer accounts ("sale on account"). The balance and the rules live on the
/// server; this only calls it. An account sale needs the internet, because the
/// credit limit has to be checked against the real balance.
class AccountsRepo {

  /// Accounts switched on in Settings.
  static bool get enabled => companyRow()?['accounts_enabled'] == true;

  static List<Map<String, dynamic>> _list(dynamic v) =>
      ((v as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  /// Accounts the till may use, freshly read. Cashiers only get the ones the admin made visible.
  static Future<List<Map<String, dynamic>>> tillAccounts() async {
    final res = _list(await AppDb.rpc('till_accounts'));
    await LocalStore.setMeta('till_accounts', res);
    return res;
  }

  static Future<List<Map<String, dynamic>>> ageing() async => _list(await AppDb.rpc('account_ageing'));

  static Future<String> save(Map<String, dynamic> a) async => '${await AppDb.rpc('save_account', params: {'p': a})}';

  static Future<void> setStatus(String id, String status, String reason) =>
      AppDb.rpc('set_account_status', params: {'p_id': id, 'p_status': status, 'p_reason': reason});

  static Future<Map<String, dynamic>> recordPayment({
    required String account,
    required double amount,
    required String method,
    String? reference,
    String? note,
    required String id,
  }) async =>
      Map<String, dynamic>.from(await AppDb.rpc('record_account_payment', params: {
        'p_account': account,
        'p_amount': amount,
        'p_method': method,
        'p_reference': reference,
        'p_note': note,
        'p_id': id,
      }) as Map);

  /// Pays a customer's credit balance back to them. Admin only.
  static Future<Map<String, dynamic>> refundCredit({
    required String account,
    required double amount,
    required String method,
    String? reference,
    required String id,
  }) async =>
      Map<String, dynamic>.from(await AppDb.rpc('refund_account_credit', params: {
        'p_account': account,
        'p_amount': amount,
        'p_method': method,
        'p_reference': reference,
        'p_id': id,
      }) as Map);

  static Future<void> writeOff(String account, double amount, String reason) =>
      AppDb.rpc('account_writeoff', params: {'p_account': account, 'p_amount': amount, 'p_reason': reason});

  static Future<void> reinstate(String account, double amount, String reason) =>
      AppDb.rpc('account_reinstate', params: {'p_account': account, 'p_amount': amount, 'p_reason': reason});

  static Future<Map<String, dynamic>> statement(String account, DateTime from, DateTime to) async {
    String d(DateTime x) => '${x.year}-${x.month.toString().padLeft(2, '0')}-${x.day.toString().padLeft(2, '0')}';
    return Map<String, dynamic>.from(
        await AppDb.rpc('account_statement', params: {'p_account': account, 'p_from': d(from), 'p_to': d(to)}) as Map);
  }

  /// Turns a server error into a sentence a person can act on.
  static String message(Object e) {
    if (e is PostgrestException) return e.message;
    final s = '$e';
    if (s.contains('SocketException') || s.contains('Failed host lookup') || s.contains('ClientException')) {
      return 'No internet. Account sales and account payments need a connection.';
    }
    // A local store database reports its reason as "Severity.error P0001: <reason>":
    // show only the reason.
    try {
      final m = (e as dynamic).message;
      if (m is String && m.trim().isNotEmpty) return m.trim();
    } catch (_) {}
    return s.replaceFirst(RegExp(r'^Severity\.\w+\s+[A-Z0-9]{5}:\s*'), '');
  }
}
