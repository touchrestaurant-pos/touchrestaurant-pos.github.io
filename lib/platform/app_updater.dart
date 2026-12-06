import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pointycastle/export.dart' show SHA256Digest;

import '../app_version.dart';
import '../auth/auth_service.dart';
import '../data/app_db.dart';
import '../data/local_store.dart';
import '../theme.dart';

/// App updates without internet in the store: an admin loads the update zip once (from a USB stick
/// or a download), it is kept in the store database, and every till sees "Update ready" and can
/// install it with one tap. The till keeps a copy of the version it replaced, so it can go back.
class AppUpdater extends ChangeNotifier {
  AppUpdater._();
  static final instance = AppUpdater._();

  static const _chunk = 512 * 1024;

  Map<String, dynamic>? available;
  String? lastError;
  Timer? _timer;
  bool busy = false;
  double progress = 0;

  bool get supported => !kIsWeb && Platform.isWindows;

  /// 2026.12.10 is newer than 2026.12.9.
  static int compare(String a, String b) {
    final x = a.split(RegExp(r'[^0-9]+')).where((s) => s.isNotEmpty).map(int.parse).toList();
    final y = b.split(RegExp(r'[^0-9]+')).where((s) => s.isNotEmpty).map(int.parse).toList();
    for (var i = 0; i < x.length || i < y.length; i++) {
      final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
      if (p != q) return p.compareTo(q);
    }
    return 0;
  }

  void start() {
    if (!supported) return;
    _timer ??= Timer.periodic(const Duration(minutes: 30), (_) => check());
    Future.delayed(const Duration(minutes: 1), check);
  }

  /// Looks in the store database for a version newer than this till's.
  Future<void> check() async {
    if (!AuthService.instance.signedIn) return;
    try {
      final rows = await AppDb.timed(AppDb.from('app_updates').select().eq('complete', true).order('created_at', ascending: false).limit(5));
      Map<String, dynamic>? best;
      for (final r in (rows as List).map((e) => Map<String, dynamic>.from(e as Map))) {
        if (compare('${r['version']}', appVersion) > 0 && (best == null || compare('${r['version']}', '${best['version']}') > 0)) best = r;
      }
      available = best;
      lastError = null;
    } catch (e) {
      lastError = '$e';
    }
    notifyListeners();
  }

  static String _sha(Uint8List b) =>
      SHA256Digest().process(b).map((x) => x.toRadixString(16).padLeft(2, '0')).join();

  /// Reads the version from the update zip (RestoPOS/data/flutter_assets/version.json or the file
  /// name, e.g. RestoPOS-Update-2026.12.20.zip).
  static String? versionOf(Uint8List zip, String fileName) {
    try {
      final a = ZipDecoder().decodeBytes(zip);
      for (final f in a.files) {
        if (f.name.toLowerCase().endsWith('version.json') && f.isFile) {
          final m = jsonDecode(utf8.decode(f.content as List<int>));
          if (m is Map && m['version'] != null) return '${m['version']}';
        }
      }
    } catch (_) {}
    final m = RegExp(r'(\d{4}\.\d{1,2}\.\d{1,2}(?:\.\d+)?)').firstMatch(fileName);
    return m?.group(1);
  }

  /// Admin: loads an update zip into the store database for every till.
  Future<String?> load(BuildContext context) async {
    final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['zip'], withData: true);
    final f = res?.files.single;
    if (f == null || f.bytes == null) return null;
    final bytes = f.bytes!;
    String? version = versionOf(bytes, f.name);
    if (version == null) return 'The version could not be read from "${f.name}". Use the update zip made for RestoPOS.';
    try {
      final a = ZipDecoder().decodeBytes(bytes);
      if (!a.files.any((x) => x.name.toLowerCase().endsWith('restaurant_pos.exe'))) {
        return 'That zip does not contain restaurant_pos.exe. Use the RestoPOS update zip.';
      }
    } catch (_) {
      return 'That file is not a zip file.';
    }
    busy = true;
    progress = 0;
    notifyListeners();
    try {
      final sha = _sha(bytes);
      final id = LocalStore.newId();
      final chunks = (bytes.length / _chunk).ceil();
      await AppDb.timed(
          AppDb.from('app_updates').insert({
            'id': id,
            'version': version,
            'built': appBuildDate,
            'size_bytes': bytes.length,
            'sha256': sha,
            'chunks': chunks,
            'complete': false,
            'created_by': AuthService.instance.currentUserId,
          }),
          seconds: 20);
      for (var i = 0; i < chunks; i++) {
        final part = bytes.sublist(i * _chunk, ((i + 1) * _chunk).clamp(0, bytes.length));
        await AppDb.timed(AppDb.from('app_update_chunks').insert({'update_id': id, 'idx': i, 'data': base64.encode(part)}), seconds: 30);
        progress = (i + 1) / chunks;
        notifyListeners();
      }
      await AppDb.timed(AppDb.from('app_updates').update({'complete': true}).eq('id', id), seconds: 20);
      busy = false;
      await check();
      return null;
    } catch (e) {
      busy = false;
      notifyListeners();
      return 'Loading the update failed (it needs the store server): $e';
    }
  }

  /// Downloads the update from the store database and installs it on this till: the app closes,
  /// the files are replaced (the old ones kept in RestoPOS-previous) and the app opens again.
  Future<String?> install() async {
    final u = available;
    if (u == null) return 'There is no newer version.';
    if (!supported) return 'Updates install on Windows tills only.';
    busy = true;
    progress = 0;
    notifyListeners();
    try {
      final n = (u['chunks'] as num).toInt();
      final out = BytesBuilder();
      for (var i = 0; i < n; i++) {
        final rows = await AppDb.timed(AppDb.from('app_update_chunks').select('data').eq('update_id', u['id']).eq('idx', i), seconds: 30);
        final list = rows as List;
        if (list.isEmpty) throw Exception('part $i is missing');
        out.add(base64.decode('${(list.first as Map)['data']}'));
        progress = (i + 1) / n;
        notifyListeners();
      }
      final bytes = out.toBytes();
      if (_sha(bytes) != u['sha256']) throw Exception('the update file is damaged (checksum)');
      final exe = File(Platform.resolvedExecutable);
      final appDir = exe.parent;
      final tmp = await Directory.systemTemp.createTemp('restopos-update');
      final zipFile = File('${tmp.path}\\update.zip');
      await zipFile.writeAsBytes(bytes, flush: true);
      final bat = File('${tmp.path}\\install-update.bat');
      await bat.writeAsString(_script(appDir.path, zipFile.path, tmp.path, exe.uri.pathSegments.last));
      await Process.start('cmd.exe', ['/c', 'start', '""', '/min', bat.path], mode: ProcessStartMode.detached);
      await LocalStore.setMeta('app_running', false);
      exit(0);
    } catch (e) {
      busy = false;
      notifyListeners();
      return 'The update could not be installed: $e';
    }
  }

  /// Puts back the version that was replaced by the last update.
  Future<String?> rollBack() async {
    if (!supported) return 'Only on Windows tills.';
    final appDir = File(Platform.resolvedExecutable).parent;
    final prev = Directory('${appDir.path}-previous');
    if (!prev.existsSync()) return 'There is no earlier version kept on this till.';
    final tmp = await Directory.systemTemp.createTemp('restopos-rollback');
    final bat = File('${tmp.path}\\roll-back.bat');
    final exeName = File(Platform.resolvedExecutable).uri.pathSegments.last;
    await bat.writeAsString('@echo off\r\n'
        'title RestoPOS - going back to the previous version\r\n'
        ':wait\r\n'
        'tasklist /FI "IMAGENAME eq $exeName" | find /I "$exeName" >nul && (timeout /t 1 /nobreak >nul & goto wait)\r\n'
        'robocopy "${prev.path}" "${appDir.path}" /MIR /R:3 /W:2 /NFL /NDL /NJH /NJS >nul\r\n'
        'start "" "${appDir.path}\\$exeName"\r\n');
    await Process.start('cmd.exe', ['/c', 'start', '""', '/min', bat.path], mode: ProcessStartMode.detached);
    await LocalStore.setMeta('app_running', false);
    exit(0);
  }

  static String _script(String appDir, String zip, String tmp, String exeName) => '@echo off\r\n'
      'title RestoPOS - installing the update\r\n'
      'echo Installing the RestoPOS update. Please wait...\r\n'
      ':wait\r\n'
      'tasklist /FI "IMAGENAME eq $exeName" | find /I "$exeName" >nul && (timeout /t 1 /nobreak >nul & goto wait)\r\n'
      'powershell -NoProfile -ExecutionPolicy Bypass -Command "Expand-Archive -LiteralPath \'$zip\' -DestinationPath \'$tmp\\new\' -Force"\r\n'
      'set SRC=$tmp\\new\r\n'
      'if exist "$tmp\\new\\RestoPOS\\$exeName" set SRC=$tmp\\new\\RestoPOS\r\n'
      'if not exist "%SRC%\\$exeName" goto fail\r\n'
      'robocopy "$appDir" "$appDir-previous" /MIR /R:3 /W:2 /NFL /NDL /NJH /NJS >nul\r\n'
      'robocopy "%SRC%" "$appDir" /E /R:3 /W:2 /NFL /NDL /NJH /NJS >nul\r\n'
      'if errorlevel 8 goto back\r\n'
      'start "" "$appDir\\$exeName"\r\n'
      'exit /b 0\r\n'
      ':back\r\n'
      'robocopy "$appDir-previous" "$appDir" /MIR /R:3 /W:2 /NFL /NDL /NJH /NJS >nul\r\n'
      ':fail\r\n'
      'echo The update could not be installed. The previous version is opened again.\r\n'
      'start "" "$appDir\\$exeName"\r\n'
      'timeout /t 8 >nul\r\n';
}

/// Settings > Updates.
class UpdatesCard extends StatelessWidget {
  const UpdatesCard({super.key});

  @override
  Widget build(BuildContext context) {
    final u = AppUpdater.instance;
    final isAdmin = AuthService.instance.role == 'admin';
    void say(String? m) {
      if (m != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), duration: const Duration(seconds: 10)));
    }

    return ListenableBuilder(
      listenable: u,
      builder: (context, _) => Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('App updates', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Brand.navy)),
            const SizedBox(height: 6),
            Text('This till runs version $appVersion (built $appBuildDate).'),
            const SizedBox(height: 6),
            const Text('Load the update zip once (from a USB stick or a download) on any PC. It is kept in the store database, '
                'so every till shows "Update ready" and installs it with one tap - no internet needed. Update the server PC '
                'first, then the tills the same day. Each till keeps the version it replaced, to go back if needed.',
                style: TextStyle(color: Brand.muted)),
            const SizedBox(height: 12),
            if (u.busy) LinearProgressIndicator(value: u.progress == 0 ? null : u.progress),
            if (u.available != null)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: const Color(0xFFE6F4EA), borderRadius: BorderRadius.circular(10)),
                child: Row(children: [
                  const Icon(Icons.system_update, color: Brand.green),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Version ${u.available!['version']} is ready to install on this till.', style: const TextStyle(fontWeight: FontWeight.w800))),
                  FilledButton(onPressed: u.busy || !u.supported ? null : () async => say(await u.install()), child: const Text('Install now')),
                ]),
              ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(onPressed: u.busy ? null : () => u.check(), icon: const Icon(Icons.refresh), label: const Text('Check for an update')),
              if (isAdmin)
                FilledButton.tonalIcon(
                  onPressed: u.busy ? null : () async => say(await u.load(context) ?? 'Update loaded. Every till can install it now.'),
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Load an update file (.zip)'),
                ),
              if (u.supported)
                TextButton.icon(
                  onPressed: u.busy
                      ? null
                      : () async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Go back to the previous version?'),
                              content: const Text('RestoPOS closes, the version before the last update is put back, and it opens again.'),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Go back')),
                              ],
                            ),
                          );
                          if (ok == true) say(await u.rollBack());
                        },
                  icon: const Icon(Icons.history),
                  label: const Text('Go back to the previous version'),
                ),
            ]),
            if (u.lastError != null && u.available == null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Could not check: ${u.lastError}'.split('\n').first, style: const TextStyle(color: Brand.muted, fontSize: 12)),
              ),
          ]),
        ),
      ),
    );
  }
}
