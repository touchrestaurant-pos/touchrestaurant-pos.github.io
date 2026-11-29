import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'display_link_io.dart' show displayPort;

/// Connects to the till on this PC and reports every order update.
/// Keeps retrying; the window closes itself if the till stays away for 30 seconds.
void runDisplayClient(void Function(Map<String, dynamic>) onState, void Function(bool) onLink) {
  var lastSeen = DateTime.now();
  Timer.periodic(const Duration(seconds: 5), (_) {
    if (DateTime.now().difference(lastSeen).inSeconds > 30) exit(0);
  });
  Future<void> loop() async {
    while (true) {
      try {
        final ws = await WebSocket.connect('ws://127.0.0.1:$displayPort');
        onLink(true);
        final done = Completer<void>();
        ws.listen((m) {
          lastSeen = DateTime.now();
          try {
            final data = jsonDecode('$m');
            if (data is Map<String, dynamic>) {
              if (data['mode'] == 'close') exit(0);
              onState(data);
            }
          } catch (_) {}
        }, onDone: () => done.complete(), onError: (_) => done.complete());
        final beat = Timer.periodic(const Duration(seconds: 5), (_) => lastSeen = DateTime.now());
        await done.future;
        beat.cancel();
        onLink(false);
      } catch (_) {
        onLink(false);
      }
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    }
  }

  loop();
}

void quitDisplay() => exit(0);
