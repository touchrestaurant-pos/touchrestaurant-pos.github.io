import 'dart:ui' show AppExitResponse;

import 'package:flutter/widgets.dart';

import '../data/local_store.dart';

/// Notices when RestoPOS did not close properly last time (a power cut, or the PC switched off
/// at the wall). Nothing is lost - every sale is saved on the till as it is made - but managers
/// are told, and changes still waiting are sent as soon as the server answers.
class PowerCheck {
  PowerCheck._();

  static bool uncleanLastTime = false;
  static DateTime? lastStart;
  static AppLifecycleListener? _listener;

  static Future<void> start() async {
    uncleanLastTime = LocalStore.getMeta('app_running') == true;
    lastStart = DateTime.tryParse('${LocalStore.getMeta('app_started') ?? ''}');
    await LocalStore.setMeta('app_running', true);
    await LocalStore.setMeta('app_started', DateTime.now().toIso8601String());
    _listener = AppLifecycleListener(onExitRequested: () async {
      await LocalStore.setMeta('app_running', false);
      return AppExitResponse.exit;
    });
  }

  static void dismiss() => uncleanLastTime = false;

  static bool get listening => _listener != null;
}
