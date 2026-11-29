import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../data/db_profiles.dart';
import '../data/local_store.dart';

/// Staff who have signed in on this device with their password and chose a PIN,
/// so next time they can tap their name and type the PIN instead.
///
/// The PIN never leaves the device: only a salted, slow hash (PBKDF2-SHA256) is
/// kept, per database profile, in the device's settings. After [maxTries] wrong
/// PINs the person has to sign in with their password again.
class QuickPins {
  QuickPins._();

  static const maxTries = 5;
  static const _key = 'quick_users';
  static const _iterations = 20000;

  static Map<String, Map<String, dynamic>> _all() {
    final raw = LocalStore.getMeta(_key);
    if (raw is! Map) return {};
    return {for (final e in raw.entries) '${e.key}': Map<String, dynamic>.from(e.value as Map)};
  }

  static Future<void> _save(Map<String, Map<String, dynamic>> all) => LocalStore.setMeta(_key, all);

  static String _k(String uid) => '${DbProfiles.activeName}|$uid';

  /// People who can sign in with a PIN on this device (for the current database), newest first.
  static List<Map<String, dynamic>> users() {
    final prefix = '${DbProfiles.activeName}|';
    final list = [
      for (final e in _all().entries)
        if (e.key.startsWith(prefix)) {...e.value, 'uid': e.key.substring(prefix.length)}
    ];
    list.sort((a, b) => '${b['last_used'] ?? ''}'.compareTo('${a['last_used'] ?? ''}'));
    return list;
  }

  static Map<String, dynamic>? user(String uid) => _all()[_k(uid)];

  static bool hasPin(String? uid) => uid != null && _all().containsKey(_k(uid));

  static Uint8List _hash(String pin, Uint8List salt) {
    final d = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))..init(Pbkdf2Parameters(salt, _iterations, 32));
    return d.process(Uint8List.fromList(utf8.encode(pin)));
  }

  static bool validFormat(String pin) => RegExp(r'^[0-9]{4,6}$').hasMatch(pin);

  /// Saves (or changes) the PIN for the signed-in person on this device.
  static Future<void> setPin(String uid, String pin, Map<String, dynamic> profile, {String? session}) async {
    final rnd = Random.secure();
    final salt = Uint8List.fromList(List.generate(16, (_) => rnd.nextInt(256)));
    final all = _all();
    final old = all[_k(uid)];
    all[_k(uid)] = {
      'name': '${profile['full_name'] ?? ''}',
      'role': '${profile['role'] ?? ''}',
      'profile': profile,
      'salt': base64Encode(salt),
      'hash': base64Encode(_hash(pin, salt)),
      'tries': 0,
      'session': session ?? old?['session'],
      'last_used': DateTime.now().toUtc().toIso8601String(),
    };
    await _save(all);
  }

  /// Checks a PIN. Returns null when right, otherwise the message to show.
  /// Too many wrong PINs remove the quick sign-in for that person.
  static Future<String?> check(String uid, String pin) async {
    final all = _all();
    final u = all[_k(uid)];
    if (u == null) return 'Sign in with your username and password.';
    final ok = _equal(_hash(pin, base64Decode('${u['salt']}')), base64Decode('${u['hash']}'));
    if (ok) {
      u['tries'] = 0;
      u['last_used'] = DateTime.now().toUtc().toIso8601String();
      await _save(all);
      return null;
    }
    final tries = ((u['tries'] as num?) ?? 0).toInt() + 1;
    if (tries >= maxTries) {
      all.remove(_k(uid));
      await _save(all);
      return 'Too many wrong PINs. Sign in with your username and password.';
    }
    u['tries'] = tries;
    await _save(all);
    final left = maxTries - tries;
    return 'Wrong PIN. $left ${left == 1 ? 'try' : 'tries'} left.';
  }

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var r = 0;
    for (var i = 0; i < a.length; i++) {
      r |= a[i] ^ b[i];
    }
    return r == 0;
  }

  /// Cloud mode: the saved sign-in that lets this person in again without the password.
  static String? session(String uid) => _all()[_k(uid)]?['session'] as String?;

  static Future<void> saveSession(String uid, String? session) async {
    final all = _all();
    final u = all[_k(uid)];
    if (u == null) return;
    u['session'] = session;
    await _save(all);
  }

  static Future<void> saveProfile(String uid, Map<String, dynamic> profile) async {
    final all = _all();
    final u = all[_k(uid)];
    if (u == null) return;
    u['profile'] = profile;
    u['name'] = '${profile['full_name'] ?? ''}';
    u['role'] = '${profile['role'] ?? ''}';
    await _save(all);
  }

  static Future<void> forget(String uid) async {
    final all = _all();
    all.remove(_k(uid));
    await _save(all);
  }
}
