import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../auth/auth_service.dart';
import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import 'modules.dart';

/// WhatsApp receipts and loyalty stamp card module.
///
/// A stamp is one row in loyalty_stamps (+1 earned, -N for a reward used). Rows are only ever
/// added, never changed, so tills working offline cannot overwrite each other, and the balance
/// is simply the sum for that phone number. New rows wait in this till's outbox like sales do.
class Loyalty {
  Loyalty._();

  static bool get _module => Modules.on(Modules.receiptsLoyalty);
  static bool get enabled => _module && Modules.value<bool>('loyalty_on', true);
  static bool get whatsapp => _module && Modules.value<bool>('whatsapp_receipts', true);

  static int get needed => Modules.value<int>('loyalty_needed', 10).clamp(1, 1000);
  static double get minSpend => Modules.value<double>('loyalty_min_spend', 50);
  static double get reward => Modules.value<double>('loyalty_reward', 50);
  static String get rewardName {
    final v = Modules.value<String>('loyalty_reward_name', '').trim();
    return v.isEmpty ? '${money(reward)} off your order' : v;
  }

  /// Discount reason used for a reward (also how a reward is recognised when the order is sent).
  static const reason = 'Loyalty reward';

  static String get _country {
    final v = Modules.value<String>('phone_country_code', '27').replaceAll(RegExp(r'\D'), '');
    return v.isEmpty ? '27' : v;
  }

  /// One form for every phone number: digits only, in international form (082 123 4567 -> 27821234567).
  static String normalise(String? phone) {
    var d = '${phone ?? ''}'.replaceAll(RegExp(r'\D'), '');
    if (d.startsWith('00')) d = d.substring(2);
    if (d.startsWith('0')) d = '$_country${d.substring(1)}';
    return d;
  }

  static bool valid(String? phone) => normalise(phone).length >= 10;

  // ---- balance ----------------------------------------------------------------

  /// Stamps waiting in this till's outbox for a phone number (not in the database yet).
  /// A stamp the database refused is not counted.
  static int _pending(String p) {
    var sum = 0;
    for (final e in LocalStore.pending()) {
      final v = e.value;
      if (v['table'] != 'loyalty_stamps' || v['op'] != 'insert' || LocalStore.isFailed(v)) continue;
      final row = v['row'] as Map;
      if (row['phone'] == p) sum += n(row['stamps']).toInt();
    }
    return sum;
  }

  // Balances known on this till, by phone number: one small map, trimmed so it never grows without end.
  static Map<String, dynamic> get _balances {
    final v = LocalStore.getMeta('loyalty_balances');
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  static Future<void> _setBalance(String p, int v) async {
    final m = _balances..remove(p);
    m[p] = v; // newest last
    while (m.length > 3000) {
      m.remove(m.keys.first);
    }
    await LocalStore.setMeta('loyalty_balances', m);
  }

  /// The best known balance on this till: the last one read from the database plus the stamps
  /// given or used here since. Used on receipts and when the database cannot be reached.
  static int? cached(String phone) {
    final v = _balances[normalise(phone)];
    return v is num ? v.toInt() : null;
  }

  /// Returns (stamps, fromDatabase). Gives up on the database after 4 seconds and uses the last
  /// known balance, so a till without internet never waits.
  static Future<(int, bool)> balance(String phone) async {
    final p = normalise(phone);
    try {
      final server = n(await AppDb.timed(AppDb.rpc('loyalty_balance', params: {'p_phone': p}))).toInt();
      final total = server + _pending(p); // stamps given here that have not been sent yet
      await _setBalance(p, total);
      return (total, true);
    } catch (_) {
      return (cached(p) ?? _pending(p), false);
    }
  }

  static Future<void> _add(String orderId, String phone, String? name, int stamps, String kind) async {
    final p = normalise(phone);
    await LocalStore.sendOnly('loyalty_stamps', {
      // An order earns one stamp: the same id each time, so a second try is saved once.
      'id': kind == 'earn' ? LocalStore.idFor('loyalty-earn:$orderId') : LocalStore.newId(),
      'phone': p,
      'customer_name': (name ?? '').trim().isEmpty ? null : name!.trim(),
      'order_id': orderId,
      'stamps': stamps,
      'kind': kind,
      'created_by': AuthService.instance.currentUserId,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    await _setBalance(p, (cached(p) ?? 0) + stamps);
    SyncService.instance.syncNow();
  }

  /// Gives the order its stamp once it is fully paid (once per order, and only above the minimum spend).
  /// Returns the new balance, or null when no stamp was given.
  static Future<int?> earnFor(String orderId) async {
    if (!enabled) return null;
    final o = LocalStore.row('orders', orderId);
    if (o == null || o['status'] == 'void' || !valid('${o['customer_phone'] ?? ''}')) return null;
    if (OrderRepo.balance(orderId) > tenderSlack) return null;
    if (n(o['total']) + tenderSlack < minSpend) return null;
    // Orders that already earned a stamp on this till (the last 500 are remembered).
    final earned = List<String>.from((LocalStore.getMeta('loyalty_earned') as List?) ?? const []);
    if (earned.contains(orderId)) return null;
    earned.add(orderId);
    await LocalStore.setMeta('loyalty_earned', earned.length > 500 ? earned.sublist(earned.length - 500) : earned);
    await _add(orderId, '${o['customer_phone']}', '${o['customer_name'] ?? ''}', 1, 'earn');
    return cached('${o['customer_phone']}');
  }

  /// Managers: cards that went below zero (the same reward used on two tills without a connection).
  /// Returns null when the database cannot be reached.
  static Future<List<Map<String, dynamic>>?> belowZero() async {
    try {
      final res = await AppDb.timed(AppDb.rpc('loyalty_below_zero'), seconds: 6);
      return (res as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return null;
    }
  }

  /// Managers: puts a card back to zero (a correction, kept in the stamp history).
  static Future<void> setToZero(String phone, int stamps, String? name) async {
    if (stamps >= 0) return;
    final p = normalise(phone);
    await LocalStore.sendOnly('loyalty_stamps', {
      'id': LocalStore.newId(),
      'phone': p,
      'customer_name': name,
      'order_id': null,
      'stamps': -stamps,
      'kind': 'adjust',
      'note': 'fix',
      'created_by': AuthService.instance.currentUserId,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    await _setBalance(p, 0);
    SyncService.instance.syncNow();
  }

  /// Uses a reward on an order (takes the stamps off).
  static Future<void> redeemFor(String orderId, String phone, String? name) =>
      _add(orderId, phone, name, -needed, 'redeem');

  // ---- WhatsApp / SMS -------------------------------------------------------------

  /// Opens WhatsApp with the receipt written out. The WhatsApp app is tried first (it keeps the
  /// message and sends it when the internet is back); otherwise WhatsApp on the web.
  static Future<bool> sendWhatsApp(String phone, String text) async {
    final p = normalise(phone);
    final t = Uri.encodeComponent(text);
    try {
      if (await launchUrl(Uri.parse('whatsapp://send?phone=$p&text=$t'), mode: LaunchMode.externalApplication)) {
        return true;
      }
    } catch (_) {
      // no WhatsApp app on this device
    }
    return launchUrl(Uri.parse('https://wa.me/$p?text=$t'), mode: LaunchMode.externalApplication);
  }

  /// Opens the phone's messages app (Android tills) with the receipt.
  static Future<bool> sendSms(String phone, String text) =>
      launchUrl(Uri.parse('sms:+${normalise(phone)}?body=${Uri.encodeComponent(text)}'));

  /// Asks for (or confirms) the phone number, then sends. Returns a message to show when it did not work.
  static Future<String?> askAndSend(BuildContext context, {String? phone, required String text, bool sms = false}) async {
    final c = TextEditingController(text: phone ?? '');
    final to = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(sms ? 'Send receipt by SMS' : 'Send receipt on WhatsApp'),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(labelText: "Customer's cell number", hintText: 'e.g. 082 123 4567'),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
            const SizedBox(height: 8),
            Text(
                sms
                    ? 'This opens the messages app with the receipt written out. Press send there.'
                    : 'This opens WhatsApp with the receipt written out. Press send there. Needs internet.',
                style: const TextStyle(color: Brand.muted, fontSize: 12)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Open')),
        ],
      ),
    );
    if (to == null) return null;
    if (!valid(to)) return 'That cell number does not look right.';
    try {
      final ok = sms ? await sendSms(to, text) : await sendWhatsApp(to, text);
      return ok ? null : (sms ? 'Could not open the messages app on this device.' : 'Could not open WhatsApp on this device.');
    } catch (_) {
      return sms ? 'Could not open the messages app on this device.' : 'Could not open WhatsApp on this device.';
    }
  }
}

/// The loyalty line under the customer's phone number on the order screen: stamps so far and
/// a "Use reward" button when there are enough.
class LoyaltyLine extends StatefulWidget {
  const LoyaltyLine({super.key, required this.phone, required this.rewardUsed, required this.onUseReward});
  final String phone;
  final bool rewardUsed;
  final VoidCallback onUseReward;

  @override
  State<LoyaltyLine> createState() => _LoyaltyLineState();
}

class _LoyaltyLineState extends State<LoyaltyLine> {
  String _for = '';
  int? _stamps;
  bool _live = true;
  Timer? _wait;

  @override
  void didUpdateWidget(covariant LoyaltyLine old) {
    super.didUpdateWidget(old);
    _check();
  }

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  void _check() {
    final p = Loyalty.normalise(widget.phone);
    if (p == _for) return;
    _for = p;
    _stamps = null;
    _wait?.cancel();
    if (!Loyalty.valid(widget.phone)) return;
    _wait = Timer(const Duration(milliseconds: 400), () async {
      final (s, live) = await Loyalty.balance(p);
      if (!mounted || _for != p) return;
      setState(() {
        _stamps = s;
        _live = live;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!Loyalty.valid(widget.phone)) {
      return const Padding(
        padding: EdgeInsets.only(top: 4),
        child: Text('Add a cell number for a loyalty stamp.', style: TextStyle(color: Brand.muted, fontSize: 12)),
      );
    }
    if (_stamps == null) {
      return const Padding(
          padding: EdgeInsets.only(top: 4), child: Text('Checking stamps...', style: TextStyle(color: Brand.muted, fontSize: 12)));
    }
    final s = _stamps!;
    final need = Loyalty.needed;
    final enough = s >= need;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        const Icon(Icons.loyalty, size: 18, color: Brand.gold),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            enough
                ? 'Reward ready'
                : s < 0
                ? 'Card is ${-s} stamp${s == -1 ? '' : 's'} behind (a reward was used twice)'
                : s == 0
                ? 'New loyalty card ($need stamp${need == 1 ? '' : 's'} for ${Loyalty.rewardName})'
                : '$s of $need stamp${need == 1 ? '' : 's'}${_live ? '' : ' (last known)'}',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: s < 0 ? Brand.red : null),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (enough)
          widget.rewardUsed
              ? const Text('Reward used', style: TextStyle(color: Brand.green, fontWeight: FontWeight.w800))
              : FilledButton.tonal(
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: widget.onUseReward,
                  child: Text('Use reward: ${money(Loyalty.reward)} off'),
                ),
      ]),
    );
  }
}
