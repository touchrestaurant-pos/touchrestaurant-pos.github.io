import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/widgets.dart';

import '../data/local_store.dart';
import 'boot_time.dart';

/// Notices when RestoPOS did not close properly last time (a power cut, or the PC switched off
/// at the wall). Nothing is lost - every sale is saved on the till as it is made - but managers
/// are told, and changes still waiting are sent as soon as the server answers.
class PowerCheck {
  PowerCheck._();

  /// True only when it looks like a real power cut: the app did not close properly AND the PC
  /// itself restarted since. The app simply being closed or restarted (an update, a crash, the
  /// task killed) is not a power cut and shows no warning.
  static bool uncleanLastTime = false;
  static bool endedAbruptly = false;
  static DateTime? lastStart;
  static AppLifecycleListener? _listener;
  static Timer? _beat;

  static Future<void> start() async {
    endedAbruptly = LocalStore.getMeta('app_running') == true;
    lastStart = DateTime.tryParse('${LocalStore.getMeta('app_started') ?? ''}');
    final lastBeat = DateTime.tryParse('${LocalStore.getMeta('app_beat') ?? ''}') ?? lastStart;
    uncleanLastTime = endedAbruptly && _pcRestartedSince(lastBeat);
    await LocalStore.setMeta('app_running', true);
    await LocalStore.setMeta('app_started', DateTime.now().toIso8601String());
    await LocalStore.setMeta('app_beat', DateTime.now().toIso8601String());
    _beat?.cancel();
    _beat = Timer.periodic(const Duration(minutes: 1),
        (_) => LocalStore.setMeta('app_beat', DateTime.now().toIso8601String()));
    _listener = AppLifecycleListener(onExitRequested: () async {
      await LocalStore.setMeta('app_running', false);
      return AppExitResponse.exit;
    });
  }

  /// Did the PC start up again after [last]? Unknown (no boot time, no last time) counts as yes,
  /// so a real power cut is never hidden.
  static bool _pcRestartedSince(DateTime? last) {
    final boot = systemBootTime();
    if (boot == null || last == null) return true;
    return boot.isAfter(last.subtract(const Duration(seconds: 30)));
  }

  static void dismiss() => uncleanLastTime = false;

  static bool get listening => _listener != null;
}
