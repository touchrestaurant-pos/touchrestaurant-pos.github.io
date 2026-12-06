import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/db_profiles.dart';

/// First start after the RestoPOS setup: the setup writes this PC's store database connection to
/// connect.json next to the app. It is read once, saved as the database profile, and deleted, so
/// nobody has to type the connection details on each till.
class FirstConnect {
  FirstConnect._();

  static Future<void> importIfThere() async {
    if (kIsWeb || DbProfiles.hasActive) return;
    try {
      final f = File('${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}connect.json');
      if (!f.existsSync()) return;
      final m = jsonDecode(await f.readAsString());
      if (m is Map && '${m['host'] ?? ''}'.isNotEmpty && '${m['password'] ?? ''}'.isNotEmpty) {
        final name = '${m['name'] ?? 'Main store'}';
        await DbProfiles.savePostgres(name, '${m['host']}', '${m['port'] ?? 5432}', '${m['database'] ?? 'restopos'}',
            '${m['username'] ?? 'postgres'}', '${m['password']}',
            standby: '${m['standby'] ?? ''}');
        await DbProfiles.use(name);
      }
      await f.delete();
    } catch (_) {
      // a damaged file: the sign-in screen asks for the database as usual
    }
  }

  /// Looks for the store server on this PC's local network (PostgreSQL port 5432 open).
  /// Returns the addresses that answered, fastest first. About 3 seconds; no internet needed.
  static Future<List<String>> findServers({int port = 5432}) async {
    if (kIsWeb) return const [];
    final found = <String>[];
    final nets = <String>{};
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in i.addresses) {
        final p = a.address.split('.');
        if (p.length == 4 && !a.address.startsWith('127.') && !a.address.startsWith('169.254.')) nets.add('${p[0]}.${p[1]}.${p[2]}');
      }
    }
    final tries = <Future<void>>[];
    for (final n in nets) {
      for (var h = 1; h < 255; h++) {
        final ip = '$n.$h';
        tries.add(Socket.connect(ip, port, timeout: const Duration(milliseconds: 900)).then((s) {
          found.add(ip);
          s.destroy();
        }, onError: (_) {}));
      }
    }
    await Future.wait(tries);
    return found;
  }
}
