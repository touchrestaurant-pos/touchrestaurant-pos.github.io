import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Encrypts a backup with a password (AES-256-GCM, key from PBKDF2-SHA256), so a copy kept in a
/// cloud folder or on a USB stick that gets lost cannot be read. File layout:
/// "RPBK1" | salt (16) | nonce (12) | ciphertext + tag.
class BackupCrypto {
  static const _magic = 'RPBK1';
  static const _rounds = 120000;

  static Uint8List _key(String password, Uint8List salt) {
    final d = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))..init(Pbkdf2Parameters(salt, _rounds, 32));
    return d.process(Uint8List.fromList(utf8.encode(password)));
  }

  static Uint8List _random(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List<int>.generate(n, (_) => r.nextInt(256)));
  }

  /// Arguments as a list so it can run in a background isolate: [bytes, password].
  static Uint8List encrypt(List<Object> args) {
    final data = args[0] as Uint8List;
    final password = args[1] as String;
    final salt = _random(16), nonce = _random(12);
    final gcm = GCMBlockCipher(AESEngine())..init(true, AEADParameters(KeyParameter(_key(password, salt)), 128, nonce, Uint8List(0)));
    final out = gcm.process(data);
    return Uint8List.fromList([...ascii.encode(_magic), ...salt, ...nonce, ...out]);
  }

  /// [bytes, password] -> the original backup. Throws when the password is wrong or the file damaged.
  static Uint8List decrypt(List<Object> args) {
    final data = args[0] as Uint8List;
    final password = args[1] as String;
    if (data.length < 5 + 16 + 12 + 16 || ascii.decode(data.sublist(0, 5)) != _magic) {
      throw const FormatException('This is not an encrypted RestoPOS backup (.rpbk).');
    }
    final salt = data.sublist(5, 21), nonce = data.sublist(21, 33);
    final gcm = GCMBlockCipher(AESEngine())..init(false, AEADParameters(KeyParameter(_key(password, salt)), 128, nonce, Uint8List(0)));
    try {
      return gcm.process(data.sublist(33));
    } on InvalidCipherTextException {
      throw const FormatException('Wrong password, or the file is damaged.');
    }
  }
}
