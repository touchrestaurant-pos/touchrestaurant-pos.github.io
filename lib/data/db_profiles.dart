import '../config.dart';
import 'local_store.dart';

/// Which database this device talks to. "Online" is the built-in cloud database;
/// the admin can add others (for example the store's own local server) on the sign-in screen.
/// The choice is saved on this device and used the next time the app starts.
/// A new install has NO database chosen: the sign-in screen asks for one first
/// (the cloud is one of the choices, never picked by default).
///
/// Profile types:
///   'supabase' — connects via Supabase REST (url + anon key).
///   'postgres' — connects via native TCP (host + port + database + username + password).
class DbProfiles {
  static const onlineName = 'Online (cloud)';

  static List<Map<String, String>> get saved => [
        for (final p in (LocalStore.getMeta('db_profiles') as List? ?? const []))
          {for (final e in (p as Map).entries) '${e.key}': '${e.value}'}
      ];

  static List<Map<String, String>> get all => [
        {'name': onlineName, 'type': 'supabase', 'url': AppConfig.supabaseUrl, 'key': AppConfig.supabaseKey},
        ...saved,
      ];

  /// '' when this device has not been pointed at a database yet.
  static String get activeName {
    final n = LocalStore.getMeta('db_active') as String?;
    return all.any((p) => p['name'] == n) ? n! : '';
  }

  static bool get hasActive => activeName.isNotEmpty;

  static Map<String, String> get active =>
      all.firstWhere((p) => p['name'] == activeName, orElse: () => const {'name': '', 'type': 'none'});

  /// Devices set up before there was a choice used the cloud without saving that.
  /// Keep them on it (their unsent sales must still reach it); only a brand-new,
  /// empty install starts with no database.
  static Future<void> keepOldDefault() async {
    if (LocalStore.getMeta('db_active') != null) return;
    final used = LocalStore.pendingCount > 0 ||
        LocalStore.getMeta('brand') != null ||
        LocalStore.rows('staff_profiles').isNotEmpty ||
        LocalStore.rows('orders').isNotEmpty;
    if (used) await LocalStore.setMeta('db_active', onlineName);
  }

  /// Whether the active profile uses a direct Postgres connection.
  static bool get isPostgres => active['type'] == 'postgres';

  // Supabase-mode accessors (unchanged).
  static String get url => active['url']!;
  static String get key => active['key']!;

  // Postgres-mode accessors.
  static String get pgHost => active['host'] ?? '127.0.0.1';
  static int get pgPort => int.tryParse(active['port'] ?? '') ?? 5432;
  static String get pgDatabase => active['database'] ?? 'restopos';
  static String get pgUsername => active['username'] ?? 'postgres';
  static String get pgPassword => active['password'] ?? '';

  /// Standby server: a second PC with a live copy of the store database. Used only after it has
  /// been switched on as the main server (promoted), never while the main server is still the main.
  static String get pgStandbyHost => (active['standby'] ?? '').trim();

  /// Null when fine, otherwise what is wrong.
  static bool _taken(String name, String? editing) =>
      name.trim() == onlineName || saved.any((p) => p['name'] == name.trim() && p['name'] != editing);

  static String? check(String name, String url, String key, {String? editing}) {
    if (name.trim().isEmpty) return 'Give it a name, for example "Main store".';
    if (_taken(name, editing)) return 'That name is already used. Pick another name.';
    final u = Uri.tryParse(url.trim());
    if (u == null || !(u.isScheme('http') || u.isScheme('https')) || u.host.isEmpty) {
      return 'The address must start with http:// or https://, for example http://192.168.1.10:54321';
    }
    if (key.trim().length < 20) return 'Paste the key from connection.txt in the Store Kit folder.';
    return null;
  }

  /// Validate a postgres-type profile.
  static String? checkPostgres(String name, String host, String port, String database, String username, String password,
      {String? editing}) {
    if (name.trim().isEmpty) return 'Give it a name, for example "Main store".';
    if (_taken(name, editing)) return 'That name is already used. Pick another name.';
    if (host.trim().isEmpty) return 'Enter the host (e.g. 127.0.0.1 or 192.168.1.10).';
    final p = int.tryParse(port.trim());
    if (p == null || p < 1 || p > 65535) return 'Port must be a number between 1 and 65535.';
    if (database.trim().isEmpty) return 'Enter the database name (e.g. restopos).';
    if (username.trim().isEmpty) return 'Enter the PostgreSQL username (e.g. postgres).';
    if (password.isEmpty) return 'Enter the database password.';
    return null;
  }

  /// Adds a profile, or replaces [editing] (keeping its place in the list and, when it
  /// is the one in use, keeping it in use under its new name).
  static Future<void> _put(Map<String, String> profile, {String? editing}) async {
    final list = saved;
    final i = list.indexWhere((p) => p['name'] == (editing ?? profile['name']));
    if (i >= 0) {
      list[i] = profile;
    } else {
      list.add(profile);
    }
    await LocalStore.setMeta('db_profiles', list);
    if (editing != null && LocalStore.getMeta('db_active') == editing) {
      await LocalStore.setMeta('db_active', profile['name']);
    }
  }

  static Future<void> save(String name, String url, String key, {String? editing}) => _put(
      {'name': name.trim(), 'type': 'supabase', 'url': url.trim().replaceAll(RegExp(r'/+$'), ''), 'key': key.trim()},
      editing: editing);

  static Future<void> savePostgres(String name, String host, String port, String database, String username, String password,
          {String? editing, String standby = ''}) =>
      _put({
        'name': name.trim(),
        'type': 'postgres',
        'host': host.trim(),
        'port': port.trim(),
        'database': database.trim(),
        'username': username.trim(),
        'password': password,
        if (standby.trim().isNotEmpty) 'standby': standby.trim(),
      }, editing: editing);

  /// Removes a saved database from this device (nothing is deleted on the server).
  /// Removing the one in use also clears this device's copy of its data and leaves
  /// the device with no database chosen.
  static Future<void> remove(String name) async {
    final wasActive = LocalStore.getMeta('db_active') == name;
    await LocalStore.setMeta('db_profiles', saved..removeWhere((p) => p['name'] == name));
    if (wasActive) {
      await LocalStore.clearData();
      await LocalStore.setMeta('db_active', '');
    }
  }

  /// True when only the name or password differ. Any other change to the database in
  /// use (address, port, database, user) may point at different data, so this device's
  /// copy is cleared and downloaded again; that is refused while changes are unsent.
  static bool sameConnection(Map<String, String> a, Map<String, String> b) {
    for (final k in const ['type', 'host', 'port', 'database', 'username', 'url', 'key']) {
      if ((a[k] ?? '') != (b[k] ?? '')) return false;
    }
    return true;
  }

  /// Switches database. The copy of the old database on this device is removed so the two never mix.
  /// Refused while changes are still waiting to be sent.
  static Future<String?> use(String name) async {
    if (name == activeName) return null;
    if (hasActive && LocalStore.pendingCount > 0) {
      return '${LocalStore.pendingCount} changes have not been sent to the current database yet. '
          'Sign in and let them sync first, otherwise they would be lost.';
    }
    await LocalStore.clearData();
    await LocalStore.setMeta('db_active', name);
    return null;
  }
}
