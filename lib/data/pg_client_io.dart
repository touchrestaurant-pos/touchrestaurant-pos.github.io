import 'dart:convert';
import 'package:postgres/postgres.dart';

/// Wraps the `postgres` package connection with a simpler API that matches
/// what the POS sync and auth layers need.
class PgClient {
  PgClient._(this._conn, this._endpoint);

  Connection _conn;
  final Endpoint _endpoint;
  bool _closed = false;
  String? _userId;
  Future<void>? _reconnecting;

  static Future<PgClient> connect({
    required String host,
    required int port,
    required String database,
    required String username,
    required String password,
  }) async {
    final ep = Endpoint(host: host, port: port, database: database, username: username, password: password);
    final conn = await Connection.open(ep, settings: ConnectionSettings(sslMode: SslMode.disable));
    return PgClient._(conn, ep);
  }

  /// Opens a fresh connection if the old one dropped (server restart, PC asleep, network blip)
  /// and puts the signed-in user back on it.
  Future<void> _ensureOpen() async {
    if (_closed || _conn.isOpen) return;
    _reconnecting ??= () async {
      try {
        _conn = await Connection.open(_endpoint, settings: ConnectionSettings(sslMode: SslMode.disable));
        if (_userId != null) await _conn.execute("SET app.current_user_id = '$_userId'");
      } finally {
        _reconnecting = null;
      }
    }();
    await _reconnecting;
  }

  static bool _dropped(Object e) {
    final t = '$e';
    return t.contains('Connection is not open') ||
        t.contains('connection is closed') ||
        t.contains('Connection closed') ||
        t.contains('SocketException') ||
        t.contains('Broken pipe') ||
        t.contains('Connection reset');
  }

  Future<T> _withRetry<T>(Future<T> Function() run) async {
    await _ensureOpen();
    try {
      return await run();
    } catch (e) {
      if (_closed || !_dropped(e)) rethrow;
      // The connection died mid-call: reconnect and try once more.
      try {
        await _conn.close();
      } catch (_) {}
      await _ensureOpen();
      return await run();
    }
  }

  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      await _conn.close();
    }
  }

  bool get isOpen => !_closed;

  /// Sets the current user id for auth.uid() in SQL functions.
  /// Uses a session-level SET (not SET LOCAL) so the value survives across
  /// separate statements/transactions for the lifetime of this connection —
  /// SET LOCAL would reset after the very next implicit transaction and
  /// silently break every auth.uid()-dependent function and policy.
  Future<void> setCurrentUser(String? userId) async {
    _userId = userId;
    await _withRetry(() async {
      if (userId != null) {
        await _conn.execute("SET app.current_user_id = '$userId'");
      } else {
        await _conn.execute("RESET app.current_user_id");
      }
    });
  }

  /// Runs a SELECT and returns the rows as maps.
  Future<List<Map<String, dynamic>>> query(String sql, [Map<String, dynamic>? params]) async {
    final Result result = await _withRetry(() => (params != null && params.isNotEmpty)
        ? _conn.execute(Sql.named(sql), parameters: params)
        : _conn.execute(sql));
    if (result.schema.columns.isEmpty) return [];
    final columns = result.schema.columns.map((c) => c.columnName ?? '').toList();
    return result.map((row) {
      final map = <String, dynamic>{};
      for (var i = 0; i < columns.length; i++) {
        map[columns[i]] = _dartValue(row[i]);
      }
      return map;
    }).toList();
  }

  /// Runs a non-SELECT statement (INSERT, UPDATE, DELETE, etc.).
  Future<void> execute(String sql, [Map<String, dynamic>? params]) async {
    await _withRetry(() => (params != null && params.isNotEmpty)
        ? _conn.execute(Sql.named(sql), parameters: params)
        : _conn.execute(sql));
  }

  /// Reconnect if the connection was lost.
  Future<void> reconnectIfNeeded({
    required String host,
    required int port,
    required String database,
    required String username,
    required String password,
  }) async {
    if (_closed) {
      _conn = await Connection.open(
        Endpoint(host: host, port: port, database: database, username: username, password: password),
        settings: ConnectionSettings(sslMode: SslMode.disable),
      );
      _closed = false;
    }
  }

  /// Convert Postgres types to Dart-friendly values.
  static dynamic _dartValue(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v.toUtc().toIso8601String();
    if (v is BigInt) return v.toInt();
    if (v is double || v is int || v is bool || v is String) return v;
    if (v is List) return v.map(_dartValue).toList();
    if (v is UndecodedBytes) {
      String s;
      try {
        s = utf8.decode(v.bytes);
      } catch (_) {
        return v.bytes.toString();
      }
      // jsonb/json columns (and RPC results) arrive as undecoded text;
      // parse them back into a Map/List so callers get real objects.
      final trimmed = s.trimLeft();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          return json.decode(s);
        } catch (_) {/* not actually JSON, fall through */}
      }
      return s;
    }
    if (v is Map) return v;
    return '$v';
  }
}
