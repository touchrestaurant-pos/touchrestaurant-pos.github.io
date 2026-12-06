import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'auth/auth_service.dart';
import 'customer_display/display_app.dart';
import 'customer_display/display_link.dart';
import 'config.dart';
import 'data/db_profiles.dart';
import 'data/local_store.dart';
import 'data/media_store.dart';
import 'data/pg_client.dart';
import 'data/repo.dart';
import 'data/sync_service.dart';
import 'license/license_screen.dart';
import 'license/license_service.dart';
import 'license/till_registry.dart';
import 'modules/owner_summary.dart';
import 'modules/head_office.dart';
import 'platform/error_log.dart';
import 'platform/tab_guard.dart';
import 'screens/login_screen.dart';
import 'data/logo_store.dart';
import 'platform/window_mode.dart';
import 'platform/auto_backup.dart';
import 'platform/power_check.dart';
import 'platform/app_updater.dart';
import 'platform/first_connect.dart';
import 'screens/shell.dart';
import 'widgets/touch_keyboard.dart';
import 'theme.dart';

/// Global PgClient for the app — null when using Supabase.
PgClient? globalPgClient;

Future<void> main(List<String> args) async {
  // The customer display window is this same app, started with an argument; it keeps no data.
  if (args.contains('--customer-display')) {
    runCustomerDisplay();
    return;
  }
  WidgetsFlutterBinding.ensureInitialized();
  await LocalStore.init();
  // Did the app close properly last time? (power cut / PC switched off at the wall)
  await PowerCheck.start();
  await MediaStore.instance.init();
  LicenseService.instance.start();

  await DbProfiles.keepOldDefault();
  // A new install: the setup left this PC's database connection next to the app (connect.json).
  await FirstConnect.importIfThere();
  if (!DbProfiles.hasActive) {
    await _initNoDatabase();
  } else if (DbProfiles.isPostgres) {
    await _initPostgres();
  } else {
    await _initSupabase();
  }

  await AuthService.instance.restore();
  AuthService.instance.watchSessions();

  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    ErrorLog.record(details.exception, details.stack);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    ErrorLog.record(error, stack);
    return true;
  };
  TabGuard.instance.start();

  if (DbProfiles.hasActive && !DbProfiles.isPostgres) {
    Supabase.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.session != null) {
        SyncService.instance.syncNow();
        MediaStore.instance.refresh(force: true);
      }
    });
  }
  SyncService.instance.start();
  // A licence key saved on another till, or this store's id, arrives with the sync.
  SyncService.instance.addListener(LicenseService.instance.evaluate);
  TillRegistry.instance.start();
  // Owner's daily summary module: the email from the PC that sends it.
  OwnerSummary.instance.start();
  // App updates loaded into the store database by an admin.
  AppUpdater.instance.start();
  // Head office module: the server PC sends the day's figures when it has internet.
  HeadOffice.instance.start();
  // Pictures and wallpapers: fetch what is new now, then check again as the app syncs.
  MediaStore.instance.refresh(force: true);
  SyncService.instance.addListener(() => MediaStore.instance.refresh());

  // A logo saved as a file on one PC by an older version: put it in the database for every till.
  LogoStore.moveFileLogoIntoDatabase();
  TouchKeyboard.instance.start();
  // Backups module: the nightly copy of the store database (only on the PC it is set up on).
  AutoBackup.instance.start();
  WindowMode.instance.installKeys(appNavigator);
  // Full screen on the main screen (no title bar or taskbar) unless switched off for this PC.
  if (LocalStore.getMeta('start_full_screen') != false) {
    await WindowMode.instance.set(true, target: 'primary');
  }
  // The colour theme: from the copy kept on this PC now, then from the company settings as they arrive.
  AppTheme.instance.loadCache();
  SyncService.instance.addListener(() => AppTheme.instance.syncFrom(companyRow()));
  runApp(const PosApp());
  CustomerDisplay.instance.startIfEnabled();
}

/// A new install: no database chosen yet. Nothing connects; the sign-in screen asks
/// for the store's database (then the app is restarted on it).
Future<void> _initNoDatabase() async {
  LocalStore.currentUser = () => null;
  await Supabase.initialize(
    url: 'http://127.0.0.1:0',
    anonKey: 'eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.eyJpc3MiOiIiLCJpYXQiOjAsImV4cCI6MjAwMDAwMDAwMCwicm9sZSI6ImFub24ifQ.placeholder-key-for-offline-mode-not-used',
  );
}

Future<void> _initSupabase() async {
  LocalStore.currentUser = () => Supabase.instance.client.auth.currentUser?.id;
  await Supabase.initialize(
    url: DbProfiles.url,
    anonKey: DbProfiles.key,
  );
  SyncService.instance.useSupabase();
}

Future<void> _initPostgres() async {
  // currentUser reads from AuthService in postgres mode.
  LocalStore.currentUser = () => AuthService.instance.localUserId;
  // Whenever a connection is made (now, or later when signing in), hand it to the sync layer.
  AuthService.instance.onPgConnected = (pg) {
    globalPgClient = pg;
    SyncService.instance.usePostgres(pg);
  };
  // If the database isn't ready yet, sign-in retries the connection and shows the reason.
  final err = await AuthService.instance.ensurePgConnected();
  if (err != null) ErrorLog.record(err, StackTrace.current);

  // Supabase still needs to be initialized (many widgets reference it), but
  // we use a dummy url/key so it never actually connects.
  await Supabase.initialize(
    url: 'http://127.0.0.1:0',
    anonKey: 'eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.eyJpc3MiOiIiLCJpYXQiOjAsImV4cCI6MjAwMDAwMDAwMCwicm9sZSI6ImFub24ifQ.placeholder-key-for-offline-mode-not-used',
  );
}

/// The app's navigator, so Esc / F11 (full screen) can tell whether a dialog is open.
final appNavigator = GlobalKey<NavigatorState>();

class PosApp extends StatelessWidget {
  const PosApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppTheme.instance,
      builder: (context, _) => _app(),
    );
  }

  Widget _app() {
    return MaterialApp(
      title: 'RestoPOS',
      navigatorKey: appNavigator,
      debugShowCheckedModeBanner: false,
      builder: (context, child) => TouchKeyboardHost(child: child ?? const SizedBox.shrink()),
      theme: buildTheme(),
      home: ListenableBuilder(
        listenable: LicenseService.instance,
        builder: (context, _) => LicenseService.instance.locked
            ? const LicenseScreen()
            : ValueListenableBuilder<bool>(
                valueListenable: TabGuard.instance.blocked,
                builder: (context, blocked, _) => blocked
                    ? const _OtherTabScreen()
                    : ListenableBuilder(
                        listenable: AuthService.instance,
                        builder: (context, _) =>
                            AuthService.instance.signedIn ? const Shell() : const LoginScreen(),
                      ),
              ),
      ),
    );
  }
}

/// Shown in an older browser tab when the app was opened in a newer one.
class _OtherTabScreen extends StatelessWidget {
  const _OtherTabScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Brand.navy,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.tab, color: Brand.gold, size: 56),
            const SizedBox(height: 16),
            const Text('RestoPOS is open in another tab',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(
                'Use one tab per device so orders and offline changes are not mixed up. Close this tab, or use it here instead.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Brand.line)),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () {
                TabGuard.instance.takeOver();
                SyncService.instance.syncNow();
              },
              child: const Text('Use it here instead'),
            ),
          ]),
        ),
      ),
    );
  }
}
