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

enum LicenseState { missing, invalid, notYet, expired, valid }

/// Checks the license key the store pasted in. Works fully offline.
///
/// A key carries the customer name, a start date and an expiry date, signed by the
/// keygen. The app is locked before the start date and after the expiry date until
/// a new key is entered. The newest date the app has ever seen is remembered so
/// turning the PC clock back does not buy extra days.
class LicenseService extends ChangeNotifier {
  LicenseService._();
  static final instance = LicenseService._();

  static const warnDays = 14;
  static const _prefix = 'RPOS1-';
  static final _epoch = DateTime.utc(2024, 1, 1);

  LicenseState state = LicenseState.missing;
  String customer = '';
  DateTime? starts;
  DateTime? expires;
  int daysLeft = 0;
  Timer? _timer;

  bool get locked => state != LicenseState.valid;
  bool get expiringSoon => state == LicenseState.valid && daysLeft <= warnDays;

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

  void evaluate() {
    final old = state;
    final oldLeft = daysLeft;
    final key = LocalStore.getMeta('license_key');
    if (key is! String || key.isEmpty) {
      state = LicenseState.missing;
    } else {
      final info = _parse(key);
      if (info == null) {
        state = LicenseState.invalid;
      } else {
        customer = info.name;
        starts = _dateOf(info.from);
        expires = _dateOf(info.to);
        final today = _today();
        daysLeft = info.to - today;
        if (today < info.from) {
          state = LicenseState.notYet;
        } else if (today > info.to) {
          state = LicenseState.expired;
        } else {
          state = LicenseState.valid;
        }
      }
    }
    if (old != state || oldLeft != daysLeft) notifyListeners();
  }

  /// Saves a pasted key. Returns an error message, or null when it was accepted.
  Future<String?> activate(String pasted) async {
    final key = pasted.replaceAll(RegExp(r'\s'), '');
    final info = _parse(key);
    if (info == null) return 'That key is not valid. Check it was copied completely.';
    final today = _today();
    if (info.to < today) return 'That key has already expired (${_fmt(_dateOf(info.to))}). Ask for a new one.';
    await LocalStore.setMeta('license_key', key);
    evaluate();
    notifyListeners();
    return null;
  }

  static String fmt(DateTime? d) => d == null ? '' : _fmt(d);
  static String _fmt(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ── key parsing and signature check ────────────────────────────────────

  /// For tests: returns 'name|from|to' (as dates) when the signature is good, else null.
  @visibleForTesting
  String? inspect(String key) {
    final i = _parse(key.replaceAll(RegExp(r'\s'), ''));
    return i == null ? null : '${i.name}|${_fmt(_dateOf(i.from))}|${_fmt(_dateOf(i.to))}';
  }

  _Info? _parse(String key) {
    try {
      if (!key.startsWith(_prefix)) return null;
      var b64 = key.substring(_prefix.length);
      b64 += '=' * ((4 - b64.length % 4) % 4);
      final bytes = base64Url.decode(b64);
      if (bytes.length < 10 + 64) return null;
      final payload = Uint8List.fromList(bytes.sublist(0, bytes.length - 64));
      final sig = bytes.sublist(bytes.length - 64);
      if (!_verify(payload, sig)) return null;
      if (payload[0] != 1) return null;
      final from = (payload[5] << 8) | payload[6];
      final to = (payload[7] << 8) | payload[8];
      final n = payload[9];
      if (payload.length != 10 + n) return null;
      final name = utf8.decode(payload.sublist(10, 10 + n));
      return _Info(name, from, to);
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

class _Info {
  _Info(this.name, this.from, this.to);
  final String name;
  final int from;
  final int to;
}
