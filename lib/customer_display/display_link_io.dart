import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/local_store.dart';
import '../platform/error_log.dart';

/// Port used between the till and its own customer display (this PC only).
const displayPort = 47831;
const _metaKey = 'customer_display';

bool get supported => Platform.isWindows;
bool isEnabled() => supported && LocalStore.getMeta(_metaKey) == true;

HttpServer? _server;
final _clients = <WebSocket>[];
String? _last;
String? _lastWall;
Process? _child;

Future<void> setEnabled(bool on) async {
  await LocalStore.setMeta(_metaKey, on);
  if (on) {
    await open();
  } else {
    _child?.kill();
    _child = null;
    for (final c in List<WebSocket>.of(_clients)) {
      c.add(jsonEncode({'mode': 'close'}));
      await c.close();
    }
    _clients.clear();
    await _server?.close(force: true);
    _server = null;
  }
}

Future<void> startIfEnabled() async {
  if (isEnabled()) await open();
}

bool get running => _child != null || _clients.isNotEmpty;

Future<void> open() async {
  if (!supported) return;
  try {
    if (_server == null) {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, displayPort, shared: false);
      _server!.listen((req) async {
        if (!WebSocketTransformer.isUpgradeRequest(req)) {
          req.response.statusCode = 404;
          await req.response.close();
          return;
        }
        final ws = await WebSocketTransformer.upgrade(req);
        _clients.add(ws);
        if (_lastWall != null) ws.add(_lastWall!);
        if (_last != null) ws.add(_last!);
        ws.listen((_) {}, onDone: () => _clients.remove(ws), onError: (_) => _clients.remove(ws));
      });
    }
    if (_clients.isEmpty && _child == null) {
      _child = await Process.start(Platform.resolvedExecutable, ['--customer-display']);
      _child!.stdout.drain<void>();
      _child!.stderr.drain<void>();
      _child!.exitCode.then((_) => _child = null);
    }
  } catch (e, s) {
    ErrorLog.record(e, s);
  }
}

void send(Map<String, dynamic> state) {
  final text = jsonEncode(state);
  if (state['mode'] == 'wallpapers') {
    _lastWall = text;
  } else {
    if (text == _last) return;
    _last = text;
  }
  for (final c in List<WebSocket>.of(_clients)) {
    try {
      c.add(text);
    } catch (_) {}
  }
}
