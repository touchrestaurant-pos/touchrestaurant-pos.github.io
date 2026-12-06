import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

import '../data/local_store.dart';

/// Public half of the signing key (ECDSA P-256). Only the keygen tool holds the
/// private half, so keys can be checked here but never made here.
/// To use your own key pair: open the keygen, press "Create new signing keys" and
/// replace these two lines with what it shows, then rebuild the app.
const _pubX = '8f49def2e8f9989eee223141ba1472ad971ac8e37d65028bf1ce812b09441bb8';
const _pubY = '3021a80c67557549f8e85e8487d3104982653b421507a8f6bfaa26f1d758d8ad';

enum LicenseState { missing, invalid, notYet, expired, valid, wrongStore, tooManyTills }

/// What a key says. Version 1 keys (RPOS1-) carry the name and dates only and allow everything;
/// version 2 keys (RPOS2-) also carry the number of tills, the modules included, the store the key
/// is locked to and the days of grace after the end date.
class LicenseInfo {
  LicenseInfo(this.version, this.name, this.from, this.to,
      {this.tills = 0, this.modules = 0xFFFFFFFF, this.lock = 0, this.grace = 0});
  final int version;
  final String name;
  final int from;
  final int to;

  /// 0 = any number of tills.
  final int tills;

  /// One bit per optional module (see [LicenseService.moduleBits]); all bits set = everything.
  final int modules;

  /// First 4 bytes of the store code, or 0 when the key works for any store.
  final int lock;

  /// Days the till keeps working after the end date (with a warning).
  final int grace;
}

/// Checks the license key the store pasted in. Works fully offline.
///
/// A key carries the customer name, a start date and an expiry date, signed by the
/// keygen. The app is locked before the start date and after the expiry date (plus any
/// grace days) until a new key is entered. The newest date the app has ever seen is
/// remembered so turning the PC clock back does not buy extra days.
///
/// The key pasted on any till is also kept in the store database (company_settings.license_key),
/// so every till picks it up by itself.
class LicenseService extends ChangeNotifier {
  LicenseService._();
  static final instance = LicenseService._();

  static const warnDays = 14;
  static const _prefix1 = 'RPOS1-';
  static const _prefix2 = 'RPOS2-';
  static final _epoch = DateTime.utc(2024, 1, 1);

  /// Optional modules a version 2 key can include or leave out. A module not listed here is
  /// always allowed. The keygen uses the same numbers.
  static const moduleBits = <String, int>{
    'blind_cashup': 0,
    'kitchen_items': 1,
    'busy_tables': 2,
    'dashboard_plus': 3,
    'po_suggestions': 4,
    'auto_backup': 5,
    'staff_hours': 6,
    'card_machine': 7,
    'whole_units': 8,
    'receipts_loyalty': 9,
    'floor_plan': 10,
    'menu_extras': 11,
    'delivery_channels': 12,
    'head_office': 13,
    'accounting_export': 14,
    'owner_summary': 15,
    'reservations': 16,
    'barcodes': 17,
    'waiter_mode': 18,
  };

  LicenseState state = LicenseState.missing;
  String customer = '';
  DateTime? starts;
  DateTime? expires;
  int daysLeft = 0;
  LicenseInfo? info;

  /// After the end date but within the key's grace days: still working, with a warning.
  bool inGrace = false;
  int graceLeft = 0;
  Timer? _timer;

  bool get locked => state != LicenseState.valid;
  bool get expiringSoon => state == LicenseState.valid && (inGrace || daysLeft <= warnDays);

  /// The till limit, as the database last reported it (kept for offline use).
  int? get tillRank => LocalStore.getMeta('till_rank') as int?;
  int? get tillCount => LocalStore.getMeta('till_count') as int?;

  void start() {
    evaluate();
    _timer ??= Timer.periodic(const Duration(minutes: 1), (_) => evaluate());
  }

  static int _dayOf(DateTime d) => DateTime.utc(d.year, d.month, d.day).difference(_epoch).inDays;
  static DateTime _dateOf(int day) => _epoch.add(Duration(days: day));

  /// Today's date, but never earlier than the newest date seen before.
  int _today() {
    var today = _dayOf(DateTime.now());
    final seen = LocalStore.getMeta('license_seen');
    if (seen is int && seen > today) {
      today = seen;
    } else {
      LocalStore.setMeta('license_seen', today);
    }
    return today;
  }

  // ── the store this database belongs to ────────────────────────────────

  static Map<String, dynamic>? _company() {
    final rows = LocalStore.rows('company_settings');
    return rows.isEmpty ? null : rows.first;
  }

  /// The store database's fixed id (set by the database), or null when not known yet.
  static String? get installId {
    final v = _company()?['install_id'];
    return v == null || '$v'.isEmpty ? null : '$v'.toLowerCase();
  }

  static int lockOf(String installId) {
    final d = SHA256Digest().process(Uint8List.fromList(utf8.encode(installId.trim().toLowerCase())));
    return (d[0] << 24) | (d[1] << 16) | (d[2] << 8) | d[3];
  }

  /// The code a store sends to its supplier to get a key locked to this store, e.g. "3F9A-12BC".
  static String? get storeCode {
    final id = installId;
    if (id == null) return null;
    final h = lockOf(id).toRadixString(16).padLeft(8, '0').toUpperCase();
    return '${h.substring(0, 4)}-${h.substring(4)}';
  }

  /// Whether the licence includes this optional module (old keys include everything).
  bool allowsModule(String key) {
    final i = info;
    final bit = moduleBits[key];
    if (i == null || i.version < 2 || bit == null) return true;
    return (i.modules >> bit) & 1 == 1;
  }

  // ── checking ──────────────────────────────────────────────────────────

  void evaluate() {
    final old = state;
    final oldLeft = daysLeft;
    final oldInfo = info;
    final local = LocalStore.getMeta('license_key');
    final fromDb = _company()?['license_key'];
    final localKey = local is String && local.isNotEmpty ? local : null;
    final dbKey = fromDb is String && fromDb.isNotEmpty ? fromDb.replaceAll(RegExp(r'\s'), '') : null;
    // A newer key saved on another till reaches this one through the database.
    if (dbKey != null && dbKey != localKey) {
      final dbInfo = _parse(dbKey);
      final localInfo = localKey == null ? null : _parse(localKey);
      if (dbInfo != null && (localInfo == null || dbInfo.to > localInfo.to)) {
        LocalStore.setMeta('license_key', dbKey);
      }
    }
    final key = LocalStore.getMeta('license_key');
    inGrace = false;
    graceLeft = 0;
    if (key is! String || key.isEmpty) {
      state = LicenseState.missing;
      info = null;
    } else {
      final i = _parse(key);
      info = i;
      if (i == null) {
        state = LicenseState.invalid;
      } else {
        customer = i.name;
        starts = _dateOf(i.from);
        expires = _dateOf(i.to);
        final today = _today();
        daysLeft = i.to - today;
        final id = installId;
        final rank = tillRank;
        if (today < i.from) {
          state = LicenseState.notYet;
        } else if (today > i.to + i.grace) {
          state = LicenseState.expired;
        } else if (i.lock != 0 && id != null && lockOf(id) != i.lock) {
          state = LicenseState.wrongStore;
        } else if (i.tills > 0 && rank != null && rank > i.tills) {
          state = LicenseState.tooManyTills;
        } else {
          state = LicenseState.valid;
          if (today > i.to) {
            inGrace = true;
            graceLeft = i.to + i.grace - today;
          }
        }
      }
    }
    if (old != state || oldLeft != daysLeft || oldInfo?.modules != info?.modules) notifyListeners();
  }

  /// Called when the database reports where this till stands among the store's tills.
  Future<void> setTillRank(int rank, int count) async {
    if (rank == tillRank && count == tillCount) return;
    await LocalStore.setMeta('till_rank', rank);
    await LocalStore.setMeta('till_count', count);
    evaluate();
  }

  /// Saves a pasted key. Returns an error message, or null when it was accepted.
  Future<String?> activate(String pasted) async {
    final key = pasted.replaceAll(RegExp(r'\s'), '');
    final i = _parse(key);
    if (i == null) return 'That key is not valid. Check it was copied completely.';
    final today = _today();
    if (i.to + i.grace < today) return 'That key has already expired (${_fmt(_dateOf(i.to))}). Ask for a new one.';
    final id = installId;
    if (i.lock != 0 && id != null && lockOf(id) != i.lock) {
      return 'That key is for another store (this store\'s code is $storeCode). Ask for a key made for this code.';
    }
    await LocalStore.setMeta('license_key', key);
    evaluate();
    notifyListeners();
    return null;
  }

  /// Puts this till's key in the store database so the other tills pick it up (admin signed in).
  Future<void> shareWithTills({required bool isAdmin}) async {
    if (!isAdmin) return;
    final c = _company();
    if (c == null || !c.containsKey('license_key') || c['id'] != 1) return;
    final key = LocalStore.getMeta('license_key');
    if (key is! String || _parse(key) == null) return;
    final dbKey = c['license_key'];
    if (dbKey == key) return;
    final dbInfo = dbKey is String ? _parse(dbKey.replaceAll(RegExp(r'\s'), '')) : null;
    if (dbInfo != null && dbInfo.to >= _parse(key)!.to) return;
    await LocalStore.patch('company_settings', 1, {'license_key': key});
  }

  static String fmt(DateTime? d) => d == null ? '' : _fmt(d);
  static String _fmt(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Short description of what the key includes, e.g. "3 tills · 12 of 19 modules · this store only".
  String get planText {
    final i = info;
    if (i == null) return '';
    if (i.version < 2) return 'All tills and modules';
    final included = moduleBits.values.where((b) => (i.modules >> b) & 1 == 1).length;
    return [
      i.tills == 0 ? 'Any number of tills' : '${i.tills} till${i.tills == 1 ? '' : 's'}',
      included == moduleBits.length ? 'all modules' : '$included of ${moduleBits.length} modules',
      if (i.lock != 0) 'this store only',
      if (i.grace > 0) '${i.grace} days grace',
    ].join(' · ');
  }

  // ── key parsing and signature check ────────────────────────────────────

  /// For tests: returns 'name|from|to' (as dates) when the signature is good, else null.
  @visibleForTesting
  String? inspect(String key) {
    final i = _parse(key.replaceAll(RegExp(r'\s'), ''));
    return i == null ? null : '${i.name}|${_fmt(_dateOf(i.from))}|${_fmt(_dateOf(i.to))}';
  }

  /// For tests: the parsed key, or null.
  @visibleForTesting
  LicenseInfo? parseForTest(String key) => _parse(key.replaceAll(RegExp(r'\s'), ''));

  // Checking a signature takes a moment, and the same key is checked after every sync.
  final Map<String, LicenseInfo?> _parsed = {};

  LicenseInfo? _parse(String key) {
    if (_parsed.containsKey(key)) return _parsed[key];
    if (_parsed.length > 20) _parsed.clear();
    return _parsed[key] = _parseNow(key);
  }

  LicenseInfo? _parseNow(String key) {
    try {
      final v2 = key.startsWith(_prefix2);
      if (!v2 && !key.startsWith(_prefix1)) return null;
      var b64 = key.substring(_prefix1.length);
      b64 += '=' * ((4 - b64.length % 4) % 4);
      final bytes = base64Url.decode(b64);
      if (bytes.length < 10 + 64) return null;
      final p = Uint8List.fromList(bytes.sublist(0, bytes.length - 64));
      final sig = bytes.sublist(bytes.length - 64);
      if (!_verify(p, sig)) return null;
      final from = (p[5] << 8) | p[6];
      final to = (p[7] << 8) | p[8];
      if (!v2) {
        if (p[0] != 1) return null;
        final n = p[9];
        if (p.length != 10 + n) return null;
        return LicenseInfo(1, utf8.decode(p.sublist(10, 10 + n)), from, to);
      }
      // Version 2: [0]=2 [1-4] random [5-6] from [7-8] to [9] tills [10-13] modules
      // [14-17] store lock [18] grace days [19] name length [20..] name
      if (p[0] != 2 || p.length < 20) return null;
      final n = p[19];
      if (p.length != 20 + n) return null;
      int u32(int i) => (p[i] << 24) | (p[i + 1] << 16) | (p[i + 2] << 8) | p[i + 3];
      return LicenseInfo(2, utf8.decode(p.sublist(20, 20 + n)), from, to,
          tills: p[9], modules: u32(10), lock: u32(14), grace: p[18]);
    } catch (_) {
      return null;
    }
  }

  static BigInt _big(List<int> b) {
    var r = BigInt.zero;
    for (final x in b) {
      r = (r << 8) | BigInt.from(x);
    }
    return r;
  }

  static bool _verify(Uint8List payload, List<int> sig) {
    final params = ECDomainParameters('secp256r1');
    final q = params.curve.createPoint(BigInt.parse(_pubX, radix: 16), BigInt.parse(_pubY, radix: 16));
    final signer = ECDSASigner(SHA256Digest())
      ..init(false, PublicKeyParameter<ECPublicKey>(ECPublicKey(q, params)));
    return signer.verifySignature(payload, ECSignature(_big(sig.sublist(0, 32)), _big(sig.sublist(32))));
  }
}
