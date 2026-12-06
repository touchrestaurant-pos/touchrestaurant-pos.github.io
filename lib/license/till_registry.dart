import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import '../app_version.dart';
import '../auth/auth_service.dart';
import '../data/app_db.dart';
import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../data/sync_service.dart';
import 'license_service.dart';

/// Each till tells the store database it is here every few minutes: its name, app version,
/// who is signed in and how many changes are still waiting to be sent. The answer says where
/// this till stands among the store's tills, for the licence's till limit. Without a connection
/// nothing happens and the last answer is kept, so a till never locks because it is offline.
class TillRegistry {
  TillRegistry._();
  static final instance = TillRegistry._();

  Timer? _timer;
  DateTime? lastReport;
  String? lastError;

  /// This device's own id, made once.
  static String get deviceId {
    var id = LocalStore.getMeta('device_id');
    if (id is! String || id.isEmpty) {
      id = LocalStore.newId();
      LocalStore.setMeta('device_id', id);
    }
    return id;
  }

  /// The name shown for this till (PC name unless changed under Settings).
  static String get deviceName {
    final saved = LocalStore.getMeta('device_name');
    if (saved is String && saved.trim().isNotEmpty) return saved.trim();
    if (kIsWeb) return 'Browser';
    try {
      return Platform.localHostname;
    } catch (_) {
      return 'Till';
    }
  }

  static String get platform {
    if (kIsWeb) return 'web';
    try {
      return Platform.operatingSystem;
    } catch (_) {
      return '';
    }
  }

  /// True on the PC that holds the store database.
  static bool get isServer {
    if (!DbProfiles.isPostgres) return false;
    final h = DbProfiles.pgHost.trim().toLowerCase();
    return h == '127.0.0.1' || h == 'localhost' || h == '::1';
  }

  void start() {
    _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => report());
    Future.delayed(const Duration(seconds: 20), report);
  }

  bool _busy = false;

  Future<void> report() async {
    if (_busy || !DbProfiles.hasActive) return;
    if (!AuthService.instance.signedIn) return;
    if (DbProfiles.isPostgres && AuthService.instance.pgClient == null) return;
    _busy = true;
    try {
      final res = await AppDb.timed(AppDb.rpc('device_seen', params: {
        'p_id': deviceId,
        'p_code': LocalStore.getMeta('device_code') ?? '',
        'p_name': deviceName,
        'p_version': appVersion,
        'p_platform': platform,
        'p_server': isServer,
        'p_user': AuthService.instance.fullName,
        'p_pending': LocalStore.pendingCount,
        'p_info': {
          'failed': LocalStore.failedCount,
          'last_sync': SyncService.instance.lastSync?.toUtc().toIso8601String(),
          'built': appBuildDate,
        },
      }));
      if (res is Map) {
        final rank = (res['rank'] as num?)?.toInt();
        final count = (res['count'] as num?)?.toInt();
        if (rank != null && count != null) await LicenseService.instance.setTillRank(rank, count);
      }
      lastReport = DateTime.now();
      lastError = null;
    } catch (e) {
      // An older database without the update, or no connection: keep the last answer.
      lastError = '$e';
    } finally {
      _busy = false;
    }
  }

  /// Takes a till off the list (admin). If it is still in use it adds itself again as the newest.
  static Future<void> remove(String id) async {
    await AppDb.timed(AppDb.from('devices').delete().eq('id', id));
  }

  static Future<List<Map<String, dynamic>>> list() async {
    final rows = await AppDb.timed(AppDb.from('devices').select().order('first_seen'));
    return (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }
}
