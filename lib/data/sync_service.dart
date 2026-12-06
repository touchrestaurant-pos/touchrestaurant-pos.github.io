import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

import '../modules/modules.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../auth/auth_service.dart';
import 'db_profiles.dart';
import 'local_store.dart';
import 'outbox_pusher.dart';
import 'pg_client.dart';
import 'postgres_backend.dart';

/// Sends changes to Supabase. A refusal from the server becomes a
/// [RefusedException]; connection problems are passed on unchanged so the
/// upload stops and is tried again later.
class SupabaseBackend implements SyncBackend {
  SupabaseClient get _db => Supabase.instance.client;

  Never _refuseOrRethrow(PostgrestException e) {
    final expired = e.code == 'PGRST301' || e.message.toLowerCase().contains('jwt');
    if (expired) throw Exception('Session expired: ${e.message}');
    throw RefusedException(e.message);
  }

  @override
  Future<void> insert(String table, Map<String, dynamic> row) async {
    try {
      // On a retry the row may already be there: then nothing happens.
      await _db.from(table).upsert(row, onConflict: 'id', ignoreDuplicates: true);
    } on PostgrestException catch (e) {
      _refuseOrRethrow(e);
    }
  }

  @override
  Future<bool> update(String table, dynamic id, Map<String, dynamic> fields) async {
    try {
      final res = await _db.from(table).update(fields).eq('id', id).select('id');
      return res.isNotEmpty;
    } on PostgrestException catch (e) {
      _refuseOrRethrow(e);
    }
  }

  @override
  Future<void> delete(String table, dynamic id) async {
    try {
      await _db.from(table).delete().eq('id', id);
    } on PostgrestException catch (e) {
      _refuseOrRethrow(e);
    }
  }
}

/// Keeps the device copy and the backend in step.
///
/// 1. Sends everything waiting in the outbox (oldest first, changed fields only).
/// 2. Downloads fresh copies of the tables this staff member may see.
/// 3. Listens for live changes (kitchen queue, stock levels) — Supabase mode only.
///
/// If the connection is down nothing breaks: the app keeps using the device copy
/// and tries again every 30 seconds and whenever the connection returns.
class SyncService extends ChangeNotifier {
  SyncService._();
  static final instance = SyncService._();

  /// The active backend — set from main.dart based on the active profile.
  SyncBackend _backend = SupabaseBackend();
  PostgresBackend? _pgBackend;

  void useSupabase() {
    _backend = SupabaseBackend();
    _pgBackend = null;
  }

  void usePostgres(PgClient pg) {
    final b = PostgresBackend(pg);
    _backend = b;
    _pgBackend = b;
  }

  SupabaseClient get _db => Supabase.instance.client;

  /// Order matters: parents before children.
  static const pullTables = [
    'company_settings',
    'staff_profiles',
    'categories',
    'products',
    'modifiers',
    'suppliers',
    'stock_categories',
    'stock_items',
    'recipe_lines',
    'grvs',
    'grv_lines',
    'orders',
    'order_items',
    'payments',
  ];

  // company_settings is one small row: refreshing it often brings module switches to every till quickly.
  static const _busyTables = {'company_settings', 'orders', 'order_items', 'payments', 'stock_items', 'modifiers', 'products'};
  DateTime? _lastFull;

  /// Forces every table to refresh on the next sync (after an admin change).
  void refreshAll() => _lastFull = null;

  /// Tells every screen that this device's data changed (e.g. training mode switched on or off).
  void touch() => notifyListeners();

  /// Pulls every table now and waits for it, even if a background sync is
  /// already running (that one may have started before the change was made).
  /// Use after a change made straight on the server that a screen must show at once.
  Future<void> syncAllNow() async {
    for (var i = 0; i < 100 && syncing; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    refreshAll();
    await syncNow();
  }

  bool online = true;
  bool syncing = false;
  bool _again = false;
  DateTime? lastSync;
  String? lastError;

  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  RealtimeChannel? _channel;

  int get pendingCount => LocalStore.pendingCount;

  /// Changes made by someone else on this device that wait for them (or a manager) to sign in.
  int waitingForOthers = 0;
  int get failedCount => LocalStore.failedCount;

  void start() {
    LocalStore.resetAttempts();
    _connSub ??= Connectivity().onConnectivityChanged.listen((results) {
      final nowOnline = !results.contains(ConnectivityResult.none);
      // A local Postgres store works with no internet at all: whether it is
      // reachable is decided by the sync itself, not by the network adapter.
      if (DbProfiles.isPostgres) {
        syncNow();
        return;
      }
      if (nowOnline != online) {
        online = nowOnline;
        notifyListeners();
      }
      if (nowOnline) syncNow();
    });
    _timer ??= Timer.periodic(const Duration(seconds: 30), (_) => syncNow());
    syncNow();
  }

  /// Safe to call often: a call made while a sync is running schedules one more.
  Future<void> syncNow() async {
    // Guard: need either a Supabase session or a local postgres user. (Nothing is set up at all,
    // e.g. in the automated tests: there is nothing to sync with.)
    try {
      if (DbProfiles.isPostgres) {
        if (AuthService.instance.localUserId == null) return;
      } else {
        if (_db.auth.currentSession == null) return;
      }
    } catch (_) {
      return;
    }
    if (syncing) {
      _again = true;
      return;
    }
    syncing = true;
    notifyListeners();
    try {
      final me = AuthService.instance.currentUserId;
      final role = '${LocalStore.row('staff_profiles', me)?['role'] ?? ''}';
      final pushed = await pushOutbox(_backend, userId: me, manager: role == 'admin' || role == 'supervisor');
      waitingForOthers = pushed.otherUser;
      // Orders and stock change all day; the menu, staff and suppliers rarely do,
      // so those are refreshed every 5 minutes (or straight away after a manual sync).
      final full = _lastFull == null || DateTime.now().difference(_lastFull!) > const Duration(minutes: 5);
      for (final t in pullTables) {
        if (full || _busyTables.contains(t)) await _pull(t);
      }
      // Staff hours module: open shifts and the last few days, so staff can clock out on any till.
      if (Modules.on(Modules.staffHours)) {
        try {
          await _pull('staff_shifts');
        } catch (_) {
          // a database without the modules update yet: never let this stop the rest of the sync
        }
      }
      // Floor plan tables (small; every sync while the module is on). A database without that update skips it.
      if (full || Modules.on('floor_plan')) {
        try {
          await _pull('floor_tables');
        } catch (_) {}
      }
      // Menu extras (combos, happy hour, vouchers) and reservations, only while their module is on.
      final extras = <String>[
        if (Modules.on('menu_extras')) ...['combo_groups', 'combo_options', 'price_rules', 'vouchers'],
        if (Modules.on('reservations')) 'reservations',
      ];
      for (final t in extras) {
        if (!full && t != 'vouchers' && t != 'reservations') continue;
        try {
          await _pull(t);
        } catch (_) {}
      }
      if (full) _lastFull = DateTime.now();
      if (!DbProfiles.isPostgres) _subscribe();
      lastSync = DateTime.now();
      lastError = pushed.lastError;
      online = true;
    } on PostgrestException catch (e) {
      lastError = e.message;
    } catch (_) {
      online = false;
      lastError = 'Offline';
      // Store database: if the main server is gone and the standby server has been switched on, use it.
      if (DbProfiles.isPostgres && DbProfiles.pgStandbyHost.isNotEmpty && !AuthService.instance.usingStandby) {
        AuthService.instance.tryStandby();
      }
    } finally {
      syncing = false;
      notifyListeners();
    }
    if (_again) {
      _again = false;
      await syncNow();
    }
  }

  /// "Retry" on the not-saved list.
  Future<void> retryFailed() async {
    await LocalStore.resetAttempts();
    notifyListeners();
    await syncNow();
  }

  Future<void> discard(String key) async {
    await LocalStore.removePending(key);
    notifyListeners();
    await syncNow();
  }

  Future<void> _pull(String table) async {
    if (DbProfiles.isPostgres && _pgBackend != null) {
      await _pullPostgres(table);
    } else {
      await _pullSupabase(table);
    }
  }

  Future<void> _pullSupabase(String table) async {
    List<dynamic> data;
    if (table == 'staff_shifts') {
      final since = DateTime.now().subtract(const Duration(days: 3)).toUtc().toIso8601String();
      data = await _db.from('staff_shifts').select().or('clock_out.is.null,clock_in.gte.$since');
    } else if (table == 'orders') {
      final since = DateTime.now().subtract(const Duration(days: 2)).toUtc().toIso8601String();
      data = await _db.from('orders').select().gte('created_at', since).order('created_at');
    } else if (table == 'order_items' || table == 'payments') {
      final ids = LocalStore.cachedRows('orders').map((o) => o['id']).toList();
      data = [];
      for (var i = 0; i < ids.length; i += 80) {
        final chunk = ids.sublist(i, i + 80 > ids.length ? ids.length : i + 80);
        data.addAll(await _db.from(table).select().inFilter('order_id', chunk));
      }
    } else {
      data = await _db.from(table).select();
    }
    final server = data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    await LocalStore.setRows(table, withPending(table, server));
    notifyListeners();
  }

  Future<void> _pullPostgres(String table) async {
    List<Map<String, dynamic>> data;
    if (table == 'staff_shifts') {
      data = await _pgBackend!.selectWhere(
          'staff_shifts', "clock_out IS NULL OR clock_in >= now() - interval '3 days'");
    } else if (table == 'orders') {
      data = await _pgBackend!.selectOrders(2);
    } else if (table == 'order_items' || table == 'payments') {
      final ids = LocalStore.cachedRows('orders').map((o) => '${o['id']}').toList();
      data = await _pgBackend!.selectByOrderIds(table, ids);
    } else {
      data = await _pgBackend!.selectAll(table);
    }
    await LocalStore.setRows(table, withPending(table, data));
    notifyListeners();
  }

  /// Puts changes that have not been uploaded yet back on top of the fresh
  /// server copy, so they do not disappear from the screen.
  static List<Map<String, dynamic>> withPending(String table, List<Map<String, dynamic>> server) {
    if (table == 'recipe_lines') return server; // no single id column
    final byId = <dynamic, Map<String, dynamic>>{for (final r in server) r['id']: r};
    for (final entry in LocalStore.pending()) {
      final item = entry.value;
      if (item['table'] != table) continue;
      switch (item['op']) {
        case 'insert':
        case 'upsert':
          final row = Map<String, dynamic>.from(item['row'] as Map);
          byId[row['id']] = {...?byId[row['id']], ...row};
          break;
        case 'update':
          final id = item['id'];
          final existing = byId[id];
          if (existing != null) {
            final fields = Map<String, dynamic>.from(item['fields'] as Map);
            // A module change waiting to be sent: only the switches it changed go on top.
            if (table == 'company_settings' && fields['modules'] is Map) {
              final had = existing['modules'];
              final sent = Map<String, dynamic>.from(fields['modules'] as Map);
              final changed = sent['_changed'] is List ? (sent['_changed'] as List).map((e) => '$e').toSet() : sent.keys.toSet();
              fields['modules'] = {
                if (had is Map) ...Map<String, dynamic>.from(had),
                for (final k in changed)
                  if (k != '_changed' && sent.containsKey(k)) k: sent[k],
              }..remove('_changed');
            }
            byId[id] = {...existing, ...fields};
          }
          break;
        case 'delete':
          byId.remove(item['id']);
          break;
      }
    }
    return byId.values.toList();
  }

  void _subscribe() {
    if (_channel != null) return;
    final ch = _db.channel('live-changes');
    for (final t in ['orders', 'order_items', 'stock_items']) {
      ch.onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: t,
        callback: (_) {
          _pull(t).then((_) {}, onError: (_) {});
        },
      );
    }
    ch.subscribe();
    _channel = ch;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _connSub?.cancel();
    super.dispose();
  }
}
