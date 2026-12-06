import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../data/db_profiles.dart';
import '../data/local_schema.dart';
import '../data/local_store.dart';
import '../data/pg_client.dart';
import 'quick_pin.dart';

/// Signed-in staff member and their role (cashier, kitchen, stock, admin,
/// supervisor). The staff profile is saved on the device, so someone who has
/// signed in before can open the app again while offline.
class AuthService extends ChangeNotifier {
  AuthService._();
  static final instance = AuthService._();

  /// Postgres connection for local auth — set from main.dart when in postgres mode.
  PgClient? pgClient;

  /// Called after a (re)connect succeeds so main.dart/SyncService can switch to the new client.
  void Function(PgClient pg)? onPgConnected;

  /// Last connection error text (shown on the sign-in screen).
  String? lastConnectError;

  /// Makes sure there is a working Postgres connection, (re)connecting with the
  /// active database profile if needed. Returns null when connected, otherwise
  /// a readable error.
  Future<String?> ensurePgConnected() async {
    final existing = pgClient;
    if (existing != null && existing.isOpen) {
      try {
        await existing.query('SELECT 1');
        return null;
      } catch (_) {
        try {
          await existing.close();
        } catch (_) {}
        pgClient = null;
      }
    }
    try {
      final pg = await PgClient.connect(
        host: usingStandby ? DbProfiles.pgStandbyHost : DbProfiles.pgHost,
        port: DbProfiles.pgPort,
        database: DbProfiles.pgDatabase,
        username: DbProfiles.pgUsername,
        password: DbProfiles.pgPassword,
      ).timeout(const Duration(seconds: 8));
      pgClient = pg;
      lastConnectError = null;
      // Older store databases get any new tables/columns this version needs.
      await LocalSchema.ensure(pg);
      onPgConnected?.call(pg);
      return null;
    } catch (e) {
      lastConnectError = _friendlyPgError(e);
      if (!usingStandby && await tryStandby()) return null;
      return lastConnectError;
    }
  }

  /// Running on the standby server (the main server failed and the standby was switched on).
  bool get usingStandby => _usingStandby;
  bool _usingStandby = false;

  /// The main server cannot be reached: use the standby server, but only if it has been switched
  /// on as the main server (promoted). A standby still copying from the main is read-only and is
  /// never used, so two servers can never both take sales.
  Future<bool> tryStandby() async {
    final host = DbProfiles.pgStandbyHost;
    if (host.isEmpty || _usingStandby) return false;
    try {
      final pg = await PgClient.connect(
        host: host,
        port: DbProfiles.pgPort,
        database: DbProfiles.pgDatabase,
        username: DbProfiles.pgUsername,
        password: DbProfiles.pgPassword,
      ).timeout(const Duration(seconds: 8));
      final rows = await pg.query('select pg_is_in_recovery() as standby');
      if (rows.isNotEmpty && rows.first['standby'] == true) {
        await pg.close();
        lastConnectError = '$lastConnectError The standby server ($host) is ready but has not been switched on as the main server.';
        return false;
      }
      try {
        await pgClient?.close();
      } catch (_) {}
      _usingStandby = true;
      pgClient = pg;
      if (_localUserId != null) await pg.setCurrentUser(_localUserId);
      lastConnectError = null;
      await LocalSchema.ensure(pg);
      onPgConnected?.call(pg);
      return true;
    } catch (_) {
      return false;
    }
  }

  String _friendlyPgError(Object e) {
    final t = e.toString();
    final where = '${DbProfiles.pgHost}:${DbProfiles.pgPort}/${DbProfiles.pgDatabase}';
    if (t.contains('TimeoutException')) {
      return 'Database not connected: no answer from $where.';
    }
    if (t.contains('refused') || t.contains('SocketException')) {
      return 'Database not connected: $where is not reachable. Is PostgreSQL running?';
    }
    if (t.contains('28P01') || t.toLowerCase().contains('password authentication')) {
      return 'Database not connected: wrong database password in the profile.';
    }
    if (t.contains('3D000') || t.toLowerCase().contains('does not exist')) {
      return 'Database not connected: database "${DbProfiles.pgDatabase}" does not exist.';
    }
    return 'Database not connected: $t';
  }

  /// The id of the locally-authenticated user (postgres mode only).
  String? _localUserId;
  String? get localUserId => _localUserId;

  Map<String, dynamic>? profile;

  bool get signedIn {
    if (DbProfiles.isPostgres) return _localUserId != null && profile != null;
    return _supabaseClient.auth.currentSession != null && profile != null;
  }

  String? get currentUserId {
    if (DbProfiles.isPostgres) return _localUserId;
    return _supabaseClient.auth.currentUser?.id;
  }

  String get role => (profile?['role'] ?? '') as String;
  String get fullName => (profile?['full_name'] ?? '') as String;

  SupabaseClient get _supabaseClient => Supabase.instance.client;

  /// Called once at start-up.
  Future<void> restore() async {
    if (DbProfiles.isPostgres) {
      // Restore from cached profile.
      final cached = LocalStore.getMeta('profile');
      if (cached is Map) {
        profile = Map<String, dynamic>.from(cached);
        _localUserId = profile?['id']?.toString();
        // A fresh sign-in sets this on the connection (so auth.uid() and
        // my_role() work inside SQL functions); restoring a remembered
        // session on app start-up has to do the same, or every admin-only
        // function raises "Not allowed" until the next full sign-in.
        if (_localUserId != null) {
          try {
            await pgClient?.setCurrentUser(_localUserId);
          } catch (_) {
            // Database not reachable yet: signIn() will set it once it is.
          }
        }
      }
      return;
    }
    if (_supabaseClient.auth.currentSession == null) return;
    final cached = LocalStore.getMeta('profile');
    if (cached is Map) profile = Map<String, dynamic>.from(cached);
    try {
      await _loadProfile();
    } catch (_) {
      // Offline: keep the cached profile.
    }
  }

  /// Returns null on success, otherwise a message to show the user.
  Future<String?> signIn(String login, String password) async {
    final err = DbProfiles.isPostgres
        ? await _signInPostgres(login, password)
        : await _signInSupabase(login, password);
    if (err == null) {
      final uid = currentUserId;
      if (uid != null && QuickPins.hasPin(uid)) {
        await QuickPins.saveProfile(uid, profile!);
        await _rememberSession();
      }
    }
    return err;
  }

  // ── Quick sign-in with a PIN ──────────────────────────────────────────

  StreamSubscription<AuthState>? _sessionWatch;

  /// Cloud mode: keep each PIN user's saved sign-in up to date as Supabase
  /// renews it, so a PIN still works hours later.
  void watchSessions() {
    if (DbProfiles.isPostgres) return;
    _sessionWatch ??= _supabaseClient.auth.onAuthStateChange.listen((state) {
      final s = state.session;
      if (s != null && QuickPins.hasPin(s.user.id)) {
        QuickPins.saveSession(s.user.id, jsonEncode(s.toJson()));
      }
    });
  }

  Future<void> _rememberSession() async {
    if (DbProfiles.isPostgres) return;
    final s = _supabaseClient.auth.currentSession;
    if (s != null && QuickPins.hasPin(s.user.id)) {
      await QuickPins.saveSession(s.user.id, jsonEncode(s.toJson()));
    }
  }

  /// Steps away from the till: back to the sign-in screen, but this person can
  /// come back with their PIN. In cloud mode the sign-in is kept (not ended on
  /// the server), so unsent sales still upload while the till is locked.
  Future<void> lock() async {
    final uid = currentUserId;
    if (uid == null || !QuickPins.hasPin(uid)) return signOut();
    if (profile != null) await QuickPins.saveProfile(uid, profile!);
    if (DbProfiles.isPostgres) {
      _localUserId = null;
      try {
        await pgClient?.setCurrentUser(null);
      } catch (_) {}
    } else {
      await _rememberSession();
    }
    profile = null;
    await LocalStore.removeMeta('profile');
    notifyListeners();
  }

  /// Signs in someone who set a PIN on this device. Returns null on success,
  /// otherwise the message to show.
  Future<String?> signInWithPin(String uid, String pin) async {
    final wrong = await QuickPins.check(uid, pin);
    if (wrong != null) return wrong;
    final saved = QuickPins.user(uid);
    if (saved == null) return 'Sign in with your username and password.';
    final cached = saved['profile'] is Map ? Map<String, dynamic>.from(saved['profile'] as Map) : null;

    if (DbProfiles.isPostgres) {
      Map<String, dynamic>? fresh;
      if (await ensurePgConnected() == null) {
        try {
          final rows = await pgClient!.query('SELECT * FROM public.staff_profiles WHERE id = @id', {'id': uid});
          if (rows.isEmpty) {
            await QuickPins.forget(uid);
            return 'No staff profile was found for this user.';
          }
          fresh = rows.first;
          await pgClient!.setCurrentUser(uid);
        } catch (_) {/* use the copy on this device */}
      }
      final p = fresh ?? cached;
      if (p == null) return 'Cannot reach the database. Sign in with your password when it is back.';
      if (p['active'] == false) {
        await QuickPins.forget(uid);
        try {
          await pgClient?.setCurrentUser(null);
        } catch (_) {}
        return 'This staff account has been switched off.';
      }
      _localUserId = uid;
      profile = p;
      await QuickPins.saveProfile(uid, p);
      await LocalStore.setMeta('profile', p);
      notifyListeners();
      return null;
    }

    final session = QuickPins.session(uid);
    if (session == null) return 'Sign in with your password once on this till.';
    try {
      await _supabaseClient.auth.recoverSession(session);
    } on AuthException {
      await QuickPins.forget(uid);
      return 'Your saved sign-in has run out. Sign in with your username and password.';
    } catch (_) {
      return 'Cannot reach the server to confirm your sign-in. Check the internet, or sign in with your password.';
    }
    if (_supabaseClient.auth.currentUser?.id != uid) return 'Sign in with your username and password.';
    profile = cached;
    try {
      await _loadProfile();
    } catch (_) {/* offline: keep the copy on this device */}
    if (profile == null) return 'No staff profile was found for this user.';
    if (profile!['active'] == false) {
      await QuickPins.forget(uid);
      await signOut();
      return 'This staff account has been switched off.';
    }
    await QuickPins.saveProfile(uid, profile!);
    await LocalStore.setMeta('profile', profile);
    await _rememberSession();
    notifyListeners();
    return null;
  }

  // ── Supabase (cloud) sign-in ──────────────────────────────────────────

  Future<String?> _signInSupabase(String login, String password) async {
    final typed = login.trim();
    if (typed.isEmpty) return 'Enter your username.';
    final email = typed.contains('@')
        ? typed
        : '${typed.toLowerCase()}@${AppConfig.staffLoginDomain}';
    try {
      await _supabaseClient.auth.signInWithPassword(email: email, password: password);
      await _loadProfile();
      if (profile == null) return 'No staff profile was found for this user.';
      if (profile!['active'] == false) {
        await signOut();
        return 'This staff account has been switched off.';
      }
      return null;
    } on AuthException catch (e) {
      return e.message;
    } catch (_) {
      return 'Cannot reach the server. The first sign-in needs internet.';
    }
  }

  Future<void> _loadProfile() async {
    final uid = _supabaseClient.auth.currentUser?.id;
    if (uid == null) return;
    final row =
        await _supabaseClient.from('staff_profiles').select().eq('id', uid).maybeSingle();
    if (row != null) {
      profile = row;
      await LocalStore.setMeta('profile', row);
      notifyListeners();
    }
  }

  // ── Postgres (local) sign-in ──────────────────────────────────────────

  Future<String?> _signInPostgres(String login, String password) async {
    final typed = login.trim();
    if (typed.isEmpty) return 'Enter your username.';
    final connErr = await ensurePgConnected();
    if (connErr != null) return connErr;

    final email = typed.contains('@')
        ? typed
        : '${typed.toLowerCase()}@store.local';

    try {
      // Look up the user in auth.users (created by local_create_admin.sql or the admin screen).
      final users = await pgClient!.query(
        "SELECT id, encrypted_password FROM auth.users WHERE email = @email",
        {'email': email},
      );
      if (users.isEmpty) return 'No account found for that username.';
      final row = users.first;
      final hash = row['encrypted_password'] as String? ?? '';

      // Verify the password against the bcrypt hash using pgcrypto in PostgreSQL.
      final check = await pgClient!.query(
        "SELECT (encrypted_password = crypt(@password, encrypted_password)) AS ok "
        "FROM auth.users WHERE email = @email",
        {'email': email, 'password': password},
      );
      if (check.isEmpty || check.first['ok'] != true) return 'Wrong password.';

      final uid = row['id'].toString();
      _localUserId = uid;

      // Set the current user for auth.uid() in SQL triggers/functions.
      await pgClient!.setCurrentUser(uid);

      // Load staff profile.
      final profiles = await pgClient!.query(
        "SELECT * FROM public.staff_profiles WHERE id = @id",
        {'id': uid},
      );
      if (profiles.isEmpty) return 'No staff profile was found for this user.';

      profile = profiles.first;
      if (profile!['active'] == false) {
        await signOut();
        return 'This staff account has been switched off.';
      }
      await LocalStore.setMeta('profile', profile);
      notifyListeners();
      return null;
    } catch (e) {
      return 'Database error: $e';
    }
  }

  /// Signs out completely. Anyone signing out this way also loses PIN sign-in on
  /// this device (in cloud mode their saved sign-in is ended on the server).
  Future<void> signOut() async {
    final uid = currentUserId;
    if (uid != null) await QuickPins.forget(uid);
    if (DbProfiles.isPostgres) {
      _localUserId = null;
      try {
        await pgClient?.setCurrentUser(null);
      } catch (_) {}
    } else {
      try {
        await _supabaseClient.auth.signOut(scope: SignOutScope.local);
      } catch (_) {}
    }
    profile = null;
    await LocalStore.removeMeta('profile');
    notifyListeners();
  }
}
