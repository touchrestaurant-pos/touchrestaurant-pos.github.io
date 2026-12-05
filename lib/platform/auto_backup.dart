import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../modules/modules.dart';

/// Backups module: a full copy of the store database every night, made by the PC it is set up on
/// (normally the server PC, which has the PostgreSQL tools), into a folder of your choice such as a
/// USB stick or a second drive. Works with no internet. Old copies beyond "keep" are removed.
///
/// If the PC is off at backup time, the copy is made as soon as RestoPOS opens again.
class AutoBackup extends ChangeNotifier {
  AutoBackup._();
  static final instance = AutoBackup._();

  Timer? _timer;
  bool running = false;

  bool get supported => !kIsWeb && Platform.isWindows && DbProfiles.isPostgres;

  // Settings for this PC (the PC that makes the copies).
  String get folder => '${LocalStore.getMeta('backup_folder') ?? ''}';
  String get time => '${LocalStore.getMeta('backup_time') ?? '23:00'}';
  int get keep => int.tryParse('${LocalStore.getMeta('backup_keep') ?? 14}') ?? 14;
  DateTime? get lastOnThisPc => DateTime.tryParse('${LocalStore.getMeta('backup_last') ?? ''}');
  String? get lastError => LocalStore.getMeta('backup_error') as String?;

  Future<void> configure({String? folder, String? time, int? keep}) async {
    if (folder != null) await LocalStore.setMeta('backup_folder', folder.trim());
    if (time != null) await LocalStore.setMeta('backup_time', time);
    if (keep != null) await LocalStore.setMeta('backup_keep', keep.clamp(1, 365));
    notifyListeners();
  }

  /// The last backup made by any PC (shared through the module settings).
  DateTime? get lastAnywhere {
    final shared = DateTime.tryParse(Modules.value<String>('backup_last_at', ''));
    final mine = lastOnThisPc;
    if (shared == null) return mine;
    if (mine == null) return shared;
    return mine.isAfter(shared) ? mine : shared;
  }

  /// A warning for managers when the module is on and no backup was made for 2 days.
  String? get warning {
    if (!Modules.on(Modules.backup)) return null;
    final last = lastAnywhere;
    if (last == null) return 'No automatic backup has been made yet. Set the backup folder under Settings > Backups & tools.';
    final days = DateTime.now().difference(last).inHours / 24;
    if (days < 2) return null;
    return 'The last backup was ${days.floor()} days ago. Check the backup PC is on and its backup folder or USB stick is plugged in.';
  }

  void start() {
    if (!supported) return;
    _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => runIfDue());
    Future.delayed(const Duration(seconds: 20), runIfDue);
  }

  /// Makes the nightly copy when it is due on this PC (the module is on and a folder is set here).
  Future<void> runIfDue() async {
    if (!supported || running || !Modules.on(Modules.backup) || folder.isEmpty) return;
    final now = DateTime.now();
    final parts = time.split(':');
    final due = DateTime(now.year, now.month, now.day, int.tryParse(parts.first) ?? 23,
        int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0);
    final last = lastOnThisPc;
    // Today's time has passed and there is no copy since then (or none at all in the last day).
    final dueTime = now.isBefore(due) ? due.subtract(const Duration(days: 1)) : due;
    if (last != null && !last.isBefore(dueTime)) return;
    await backupNow();
  }

  static String? _pgDump() {
    final roots = [
      Platform.environment['ProgramFiles'] ?? r'C:\Program Files',
      Platform.environment['ProgramW6432'] ?? r'C:\Program Files',
    ];
    String? best;
    var bestVer = -1;
    for (final r in roots.toSet()) {
      final dir = Directory('$r\\PostgreSQL');
      if (!dir.existsSync()) continue;
      for (final v in dir.listSync().whereType<Directory>()) {
        final exe = File('${v.path}\\bin\\pg_dump.exe');
        final ver = int.tryParse(v.path.split(Platform.pathSeparator).last.split('.').first) ?? 0;
        if (exe.existsSync() && ver > bestVer) {
          best = exe.path;
          bestVer = ver;
        }
      }
    }
    return best;
  }

  /// Makes a copy now. Returns null when it worked, otherwise what went wrong.
  Future<String?> backupNow() async {
    if (!supported) return 'Automatic backups need the Windows till connected to a store database.';
    if (folder.isEmpty) return 'Choose the backup folder first.';
    if (running) return 'A backup is already running.';
    running = true;
    notifyListeners();
    String? error;
    try {
      final dump = _pgDump();
      if (dump == null) {
        error = 'PostgreSQL tools were not found on this PC. Set up backups on the server PC.';
      } else {
        final dir = Directory(folder);
        if (!dir.existsSync()) dir.createSync(recursive: true);
        final t = DateTime.now();
        String two(int x) => x.toString().padLeft(2, '0');
        final name = 'restopos_${t.year}-${two(t.month)}-${two(t.day)}_${two(t.hour)}${two(t.minute)}.backup';
        final file = '${dir.path}${Platform.pathSeparator}$name';
        final r = await Process.run(
          dump,
          ['-h', DbProfiles.pgHost, '-p', '${DbProfiles.pgPort}', '-U', DbProfiles.pgUsername, '-w', '-F', 'c', '-f', file, DbProfiles.pgDatabase],
          environment: {'PGPASSWORD': DbProfiles.pgPassword},
        );
        final f = File(file);
        if (r.exitCode != 0 || !f.existsSync() || f.lengthSync() == 0) {
          error = 'The backup did not work: ${'${r.stderr}'.trim().split('\n').first}';
          if (f.existsSync()) f.deleteSync();
        } else {
          await LocalStore.setMeta('backup_last', t.toIso8601String());
          await LocalStore.setMeta('backup_last_file', file);
          // Let every till know a backup was made (they warn when backups stop).
          await Modules.set({'backup_last_at': t.toUtc().toIso8601String()});
          _prune(dir);
        }
      }
    } catch (e) {
      error = 'The backup did not work. Is the backup folder or USB stick there? ($e)';
    }
    await LocalStore.setMeta('backup_error', error);
    running = false;
    notifyListeners();
    return error;
  }

  void _prune(Directory dir) {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => RegExp(r'restopos_\d{4}-\d{2}-\d{2}_\d{4}\.backup$').hasMatch(f.path))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final f in files.skip(keep)) {
        f.deleteSync();
      }
    } catch (_) {
      // never let tidying up stop the till
    }
  }
}
