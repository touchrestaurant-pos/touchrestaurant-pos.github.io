import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/app_db.dart';
import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../modules/modules.dart';
import 'backup_crypto.dart';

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

  /// A second copy somewhere else: a cloud-synced folder (OneDrive, Google Drive, Dropbox) or a
  /// second USB stick. With a password the copy is encrypted (.rpbk). Cloud folders upload by
  /// themselves when the internet is back, so this works offline too.
  String get offsiteFolder => '${LocalStore.getMeta('backup_offsite') ?? ''}';
  bool get encrypts => '${LocalStore.getMeta('backup_pass') ?? ''}'.isNotEmpty;
  String? get offsiteError => LocalStore.getMeta('backup_offsite_error') as String?;

  Future<void> configureOffsite({String? folder, String? password}) async {
    if (folder != null) await LocalStore.setMeta('backup_offsite', folder.trim());
    if (password != null) await LocalStore.setMeta('backup_pass', password);
    notifyListeners();
  }

  /// Copies [file] to the off-site folder (encrypted when a password is set). Never throws.
  Future<void> _offsite(File file) async {
    final dest = offsiteFolder;
    if (dest.isEmpty) return;
    String? err;
    try {
      final dir = Directory(dest);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final name = file.uri.pathSegments.last;
      final pass = '${LocalStore.getMeta('backup_pass') ?? ''}';
      if (pass.isEmpty) {
        await file.copy('${dir.path}${Platform.pathSeparator}$name');
      } else {
        final bytes = await file.readAsBytes();
        final enc = await compute(BackupCrypto.encrypt, <Object>[bytes, pass]);
        await File('${dir.path}${Platform.pathSeparator}${name.replaceAll('.backup', '.rpbk')}').writeAsBytes(enc, flush: true);
      }
      _prune(dir, pattern: RegExp(r'restopos_\d{4}-\d{2}-\d{2}_\d{4}\.(backup|rpbk)$'));
    } catch (e) {
      err = 'The second copy did not work ($e). Is the folder or USB stick there?';
    }
    await LocalStore.setMeta('backup_offsite_error', err);
  }

  /// Turns an encrypted backup (.rpbk) back into a normal backup file next to it. Returns its path.
  static Future<String> decryptFile(String path, String password) async {
    final bytes = await File(path).readAsBytes();
    final plain = await compute(BackupCrypto.decrypt, <Object>[bytes, password]);
    final out = path.toLowerCase().endsWith('.rpbk') ? '${path.substring(0, path.length - 5)}.backup' : '$path.backup';
    await File(out).writeAsBytes(plain, flush: true);
    return out;
  }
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
    // Cloud databases are backed up by the cloud provider: no warning there.
    if (!Modules.on(Modules.backup) || kIsWeb || !DbProfiles.isPostgres) return null;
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
        final p = await Process.start(
          dump,
          ['-h', DbProfiles.pgHost, '-p', '${DbProfiles.pgPort}', '-U', DbProfiles.pgUsername, '-w', '-F', 'c', '-f', file, DbProfiles.pgDatabase],
          environment: {'PGPASSWORD': DbProfiles.pgPassword},
        );
        final errText = StringBuffer();
        p.stderr.transform(const SystemEncoding().decoder).listen(errText.write);
        p.stdout.drain<void>();
        int code;
        try {
          // A stuck copy (e.g. a USB stick pulled out) is stopped after 20 minutes.
          code = await p.exitCode.timeout(const Duration(minutes: 20));
        } on TimeoutException {
          p.kill();
          code = -1;
          errText.write('it took longer than 20 minutes and was stopped');
        }
        final f = File(file);
        if (code != 0 || !f.existsSync() || f.lengthSync() == 0) {
          error = 'The backup did not work: ${errText.toString().trim().split('\n').first}';
          if (f.existsSync()) f.deleteSync();
        } else {
          await LocalStore.setMeta('backup_last', t.toIso8601String());
          await LocalStore.setMeta('backup_last_file', file);
          await _tellOtherTills(t);
          _prune(dir);
          await _offsite(f);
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

  /// Lets every till know a backup was made (they warn when backups stop). Written straight to the
  /// store database (this PC is next to it), so it does not wait for someone to sign in here.
  Future<void> _tellOtherTills(DateTime t) async {
    final at = t.toUtc().toIso8601String();
    final payload = Modules.changePayload({'backup_last_at': at});
    await LocalStore.setCached('company_settings', 1, {'modules': {...Modules.all, 'backup_last_at': at}});
    try {
      // The database takes only backup_last_at from this (the switches stay as they are).
      await AppDb.timed(AppDb.from('company_settings').update({'modules': payload}).eq('id', 1));
    } catch (_) {
      await LocalStore.sendPatch('company_settings', 1, {'modules': payload});
    }
  }

  void _prune(Directory dir, {RegExp? pattern}) {
    final re = pattern ?? RegExp(r'restopos_\d{4}-\d{2}-\d{2}_\d{4}\.backup$');
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => re.hasMatch(f.path))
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
