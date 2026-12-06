import 'dart:convert';
import 'dart:io' show Platform, Process, ProcessStartMode;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_version.dart';
import '../auth/auth_service.dart';
import '../data/db_profiles.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../license/license_service.dart';
import '../license/till_registry.dart';
import '../modules/modules.dart';
import '../platform/power_check.dart';
import '../platform/auto_backup.dart';
import '../receipt/download_file.dart';
import '../theme.dart';
import '../widgets/brand_mark.dart';

/// One line on the Health screen.
class HealthCheck {
  HealthCheck(this.title, this.detail, this.level);
  final String title;
  final String detail;

  /// 0 = fine, 1 = look at it, 2 = needs fixing.
  final int level;
}

/// Settings > Health & support: is this till and the store database in good shape, a support file
/// to send to the supplier, remote help, and training mode for new staff.
class HealthCard extends StatefulWidget {
  const HealthCard({super.key});

  @override
  State<HealthCard> createState() => _HealthCardState();
}

class _HealthCardState extends State<HealthCard> {
  List<HealthCheck>? _checks;
  List<Map<String, dynamic>> _tills = const [];
  bool _busy = false;
  final _supportName = TextEditingController(text: Modules.value<String>('support_name', ''));
  final _supportPhone = TextEditingController(text: Modules.value<String>('support_phone', ''));

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _supportName.dispose();
    _supportPhone.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() => _busy = true);
    final checks = await runHealthChecks();
    try {
      _tills = await TillRegistry.list();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _checks = checks;
      _busy = false;
    });
  }

  Future<void> _supportFile() async {
    setState(() => _busy = true);
    try {
      final bytes = await buildSupportFile(_checks ?? await runHealthChecks(), _tills);
      final stamp = DateTime.now().toIso8601String().substring(0, 16).replaceAll(':', '').replaceAll('T', '-');
      final store = companyDisplayName().replaceAll(RegExp(r'[^A-Za-z0-9 ]'), '').trim().replaceAll(' ', '-');
      await downloadBytes('RestoPOS-support-$store-$stamp.zip', bytes, 'application/zip');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Support file saved. Attach it to an email or WhatsApp message to your supplier.')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not make the support file: $e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _copySummary() async {
    final text = healthSummary(_checks ?? const []);
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Summary copied - paste it into WhatsApp or email.')));
  }

  Future<void> _whatsAppSupplier() async {
    final phone = _supportPhone.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (phone.isEmpty) return;
    final intl = phone.startsWith('0') ? '27${phone.substring(1)}' : phone;
    final text = Uri.encodeComponent('Hello, this is ${companyDisplayName()}. We need help with RestoPOS.\n\n${healthSummary(_checks ?? const [])}');
    if (!await launchUrl(Uri.parse('whatsapp://send?phone=$intl&text=$text'))) {
      await launchUrl(Uri.parse('https://wa.me/$intl?text=$text'), mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _remoteHelp() async {
    if (!kIsWeb && Platform.isWindows) {
      for (final p in const [r'C:\Program Files (x86)\AnyDesk\AnyDesk.exe', r'C:\Program Files\AnyDesk\AnyDesk.exe']) {
        try {
          await Process.start(p, const [], mode: ProcessStartMode.detached);
          return;
        } catch (_) {}
      }
    }
    await launchUrl(Uri.parse('https://anydesk.com/en/downloads'), mode: LaunchMode.externalApplication);
  }

  Future<void> _saveSupport() async {
    await Modules.set({'support_name': _supportName.text.trim(), 'support_phone': _supportPhone.text.trim()});
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved for every till.')));
  }

  @override
  Widget build(BuildContext context) {
    final checks = _checks;
    final isAdmin = AuthService.instance.role == 'admin';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Expanded(
                child: Text('Health check', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Brand.navy)),
              ),
              IconButton(tooltip: 'Check again', onPressed: _busy ? null : _run, icon: const Icon(Icons.refresh)),
            ]),
            if (checks == null) const LinearProgressIndicator(),
            for (final c in checks ?? const <HealthCheck>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(
                  c.level == 0 ? Icons.check_circle : (c.level == 1 ? Icons.info : Icons.error),
                  color: c.level == 0 ? Brand.green : (c.level == 1 ? Brand.amber : Brand.red),
                ),
                title: Text(c.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(c.detail),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Get help', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Brand.navy)),
            const SizedBox(height: 6),
            const Text('The support file holds the checks above, recent errors, unsent changes and the list of tills - '
                'no sales, card details or passwords. Save it and attach it to an email or WhatsApp to your supplier.',
                style: TextStyle(color: Brand.muted)),
            const SizedBox(height: 12),
            Wrap(spacing: 12, runSpacing: 12, children: [
              FilledButton.icon(onPressed: _busy ? null : _supportFile, icon: const Icon(Icons.medical_services_outlined), label: const Text('Save a support file')),
              OutlinedButton.icon(onPressed: checks == null ? null : _copySummary, icon: const Icon(Icons.copy), label: const Text('Copy the summary')),
              OutlinedButton.icon(onPressed: _remoteHelp, icon: const Icon(Icons.support_agent), label: const Text('Remote help (AnyDesk)')),
              if (_supportPhone.text.trim().isNotEmpty)
                OutlinedButton.icon(onPressed: _whatsAppSupplier, icon: const Icon(Icons.chat_outlined), label: const Text('WhatsApp the supplier')),
            ]),
            if (isAdmin) ...[
              const SizedBox(height: 16),
              Row(children: [
                Expanded(child: TextField(controller: _supportName, decoration: const InputDecoration(labelText: 'Supplier / support company', isDense: true))),
                const SizedBox(width: 12),
                Expanded(child: TextField(controller: _supportPhone, decoration: const InputDecoration(labelText: 'Support phone or WhatsApp', isDense: true))),
                const SizedBox(width: 12),
                OutlinedButton(onPressed: _saveSupport, child: const Text('Save')),
              ]),
            ],
          ]),
        ),
      ),
      const SizedBox(height: 16),
      const TrainingCard(),
    ]);
  }
}

/// Training mode: practice sales for new staff (or a demo) that never touch the real records.
class TrainingCard extends StatefulWidget {
  const TrainingCard({super.key});

  @override
  State<TrainingCard> createState() => _TrainingCardState();
}

class _TrainingCardState extends State<TrainingCard> {
  @override
  Widget build(BuildContext context) {
    final on = LocalStore.training;
    return Card(
      color: on ? const Color(0xFFFFF0D9) : null,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Training mode', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Brand.navy)),
          const SizedBox(height: 6),
          const Text('Practise taking orders, payments, the kitchen screen and slips with the real menu. Practice sales stay on '
              'this till only: they never reach stock, reports, cash-ups or invoice numbers, and are thrown away when '
              'training ends. Slips print "TRAINING - NOT A SALE". Only an admin or supervisor can start it.',
              style: TextStyle(color: Brand.muted)),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: on ? Brand.red : const Color(0xFFE07B00)),
            onPressed: () async {
              if (on) {
                await confirmStopTraining(context);
              } else {
                await startTrainingMode(context);
              }
              if (mounted) setState(() {});
            },
            icon: Icon(on ? Icons.stop_circle_outlined : Icons.school_outlined),
            label: Text(on ? 'End training mode' : 'Start training mode on this till'),
          ),
        ]),
      ),
    );
  }
}

Future<void> startTrainingMode(BuildContext context) async {
  if (!const ['admin', 'supervisor'].contains(AuthService.instance.role)) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Only an admin or supervisor can start training mode.')));
    return;
  }
  if (LocalStore.pendingCount > 0) {
    await SyncService.instance.syncNow();
  }
  await LocalStore.startTraining();
  SyncService.instance.touch();
}

Future<void> confirmStopTraining(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('End training mode?'),
      content: const Text('The practice orders and payments on this till are thrown away. Real sales are not touched.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep training')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('End training')),
      ],
    ),
  );
  if (ok != true) return;
  await LocalStore.stopTraining();
  SyncService.instance.touch();
}

String _ago(DateTime? t) {
  if (t == null) return 'never';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 2) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} minutes ago';
  if (d.inHours < 48) return '${d.inHours} hours ago';
  return '${d.inDays} days ago';
}

/// Works out the health checks for this till and the store database. Never throws.
Future<List<HealthCheck>> runHealthChecks() async {
  final out = <HealthCheck>[];
  final sync = SyncService.instance;
  // Database connection.
  if (!DbProfiles.hasActive) {
    out.add(HealthCheck('Database', 'This till is not connected to a database yet.', 2));
  } else {
    final where = DbProfiles.isPostgres ? 'store server ${DbProfiles.pgHost}' : 'cloud database';
    final ok = sync.lastError == null && sync.lastSync != null && DateTime.now().difference(sync.lastSync!).inMinutes < 5;
    out.add(HealthCheck('Connection to the $where',
        ok ? 'Working. Last sync ${_ago(sync.lastSync)}.' : 'Last sync ${_ago(sync.lastSync)}${sync.lastError != null ? ' (${sync.lastError})' : ''}. '
            'Sales keep working and are sent when the connection is back.', ok ? 0 : 1));
  }
  // Unsent and refused changes.
  final pending = LocalStore.pendingCount, failed = LocalStore.failedCount;
  final age = LocalStore.oldestPendingAge;
  out.add(HealthCheck('Changes waiting on this till',
      pending == 0
          ? 'None - everything has reached the server.'
          : '$pending waiting${age != null ? ' (oldest ${age.inMinutes} minutes)' : ''}${failed > 0 ? ', $failed refused by the server (tap the sync button at the top to see them)' : ''}.',
      failed > 0 ? 2 : (pending > 0 && (age?.inMinutes ?? 0) > 10 ? 1 : 0)));
  // Database details (store database only).
  final pg = AuthService.instance.pgClient;
  if (DbProfiles.isPostgres && pg != null) {
    try {
      final sw = Stopwatch()..start();
      final rows = await pg
          .query("select pg_database_size(current_database()) as size, now() as now, version() as version")
          .timeout(const Duration(seconds: 4));
      sw.stop();
      final r = rows.first;
      final mb = (n(r['size']) / 1024 / 1024).toStringAsFixed(0);
      out.add(HealthCheck('Store database', 'Answers in ${sw.elapsedMilliseconds} ms · $mb MB · '
          '${'${r['version']}'.split(',').first}', sw.elapsedMilliseconds > 1500 ? 1 : 0));
      final serverNow = r['now'] is DateTime ? r['now'] as DateTime : DateTime.tryParse('${r['now']}');
      if (serverNow != null) {
        final diff = DateTime.now().toUtc().difference(serverNow.toUtc()).inSeconds.abs();
        out.add(HealthCheck('Clock', diff < 120
            ? 'This till\'s clock matches the server.'
            : 'This till\'s clock is ${diff ~/ 60} minutes off the server. Set the date and time in Windows so sale times are right.',
            diff < 120 ? 0 : 1));
      }
    } catch (e) {
      out.add(HealthCheck('Store database', 'Could not reach it just now: $e', 1));
    }
  }
  // Backups.
  if (Modules.on(Modules.backup)) {
    final last = parseTime(Modules.value<String>('backup_last_at', ''));
    final days = last == null ? null : DateTime.now().difference(last).inHours / 24;
    out.add(HealthCheck('Nightly backup', last == null ? 'No backup has been made yet. Set it up on the server PC.' : 'Last backup ${_ago(last)}.',
        last == null || days! > 2 ? 2 : 0));
  } else {
    out.add(HealthCheck('Nightly backup', 'Off. Switch on "Nightly backup" under Settings > Modules so the data is safe if the PC dies.', 1));
  }
  // Licence.
  final lic = LicenseService.instance;
  out.add(HealthCheck('Licence', lic.info == null
      ? 'No licence key.'
      : '${lic.customer} · until ${LicenseService.fmt(lic.expires)} (${lic.inGrace ? 'ended, ${lic.graceLeft} days grace' : '${lic.daysLeft} days left'}) · ${lic.planText}',
      lic.locked ? 2 : (lic.expiringSoon ? 1 : 0)));
  // Disk space (Windows).
  if (!kIsWeb && Platform.isWindows) {
    try {
      final res = await Process.run('powershell', ['-NoProfile', '-Command', '(Get-PSDrive C).Free'])
          .timeout(const Duration(seconds: 8));
      final free = int.tryParse('${res.stdout}'.trim());
      if (free != null) {
        final gb = free / 1024 / 1024 / 1024;
        out.add(HealthCheck('Free disk space (C:)', '${gb.toStringAsFixed(1)} GB free', gb < 2 ? 2 : (gb < 8 ? 1 : 0)));
      }
    } catch (_) {}
  }
  // App version on this till.
  out.add(HealthCheck('App version', 'RestoPOS $appVersion (built $appBuildDate) on ${TillRegistry.deviceName}', 0));
  // Recent errors.
  final errors = ((LocalStore.getMeta('errors') as List?) ?? const []);
  final recent = errors.where((e) {
    final t = e is Map ? DateTime.tryParse('${e['at']}') : null;
    return t != null && DateTime.now().difference(t).inHours < 24;
  }).length;
  out.add(HealthCheck('Errors on this till', recent == 0 ? 'None in the last 24 hours.' : '$recent in the last 24 hours (in the support file).',
      recent > 5 ? 1 : 0));
  if (LocalStore.training) out.add(HealthCheck('Training mode', 'ON - sales on this till are practice only.', 1));
  if (DbProfiles.isPostgres) {
    out.add(HealthCheck('Standby server', AuthService.instance.usingStandby
        ? 'IN USE: the main server failed and this till is on the standby (${DbProfiles.pgStandbyHost}).'
        : (DbProfiles.pgStandbyHost.isEmpty
            ? 'None set up. A second PC with a live copy keeps the store going if the server PC dies (see the kit, Standby server).'
            : 'Set up: ${DbProfiles.pgStandbyHost} takes over if it is switched on as the main server.'),
        AuthService.instance.usingStandby ? 2 : 0));
  }
  if (PowerCheck.uncleanLastTime) {
    out.add(HealthCheck('Last shutdown', 'RestoPOS did not close properly last time (power cut?). Nothing was lost.', 1));
  }
  if (Modules.on(Modules.backup) && TillRegistry.isServer) {
    final b = AutoBackup.instance;
    out.add(HealthCheck('Second backup copy', b.offsiteFolder.isEmpty
        ? 'Not set. Add a OneDrive/Google Drive folder or a second USB stick under Backups & tools.'
        : '${b.offsiteFolder}${b.encrypts ? ' (encrypted)' : ''}${b.offsiteError != null ? ' - ${b.offsiteError}' : ''}',
        b.offsiteFolder.isEmpty || b.offsiteError != null ? 1 : 0));
  }
  return out;
}

String healthSummary(List<HealthCheck> checks) {
  final mark = ['OK', '!!', 'XX'];
  return [
    'RestoPOS health - ${companyDisplayName()} - ${DateTime.now().toIso8601String().substring(0, 16).replaceAll('T', ' ')}',
    'Store code: ${LicenseService.storeCode ?? '-'} · Till: ${TillRegistry.deviceName}',
    for (final c in checks) '[${mark[c.level]}] ${c.title}: ${c.detail}',
  ].join('\n');
}

/// A zip with the checks, recent errors, refused changes (without row data), the tills and the
/// module switches. No sales, card details or passwords.
Future<Uint8List> buildSupportFile(List<HealthCheck> checks, List<Map<String, dynamic>> tills) async {
  final a = Archive();
  void add(String name, String text) {
    final b = utf8.encode(text);
    a.addFile(ArchiveFile(name, b.length, b));
  }

  add('summary.txt', healthSummary(checks));
  add('errors.json', const JsonEncoder.withIndent(' ').convert(LocalStore.getMeta('errors') ?? const []));
  add('unsent_changes.json', const JsonEncoder.withIndent(' ').convert([
    for (final e in LocalStore.pending())
      {
        'table': e.value['table'],
        'op': e.value['op'],
        'attempts': e.value['attempts'],
        'error': e.value['error'],
        'waiting_since': e.key.split('-').first,
      }
  ]));
  add('tills.json', JsonEncoder.withIndent(' ', (o) => '$o').convert(tills));
  add('modules.json', const JsonEncoder.withIndent(' ').convert(Modules.all..remove('support_phone')));
  add('device.json', const JsonEncoder.withIndent(' ').convert({
    'app_version': appVersion,
    'built': appBuildDate,
    'device': TillRegistry.deviceName,
    'device_id': TillRegistry.deviceId,
    'platform': TillRegistry.platform,
    'database': DbProfiles.isPostgres ? 'store ${DbProfiles.pgHost}:${DbProfiles.pgPort}/${DbProfiles.pgDatabase}' : 'cloud',
    'server_pc': TillRegistry.isServer,
    'signed_in': AuthService.instance.fullName,
    'role': AuthService.instance.role,
    'training': LocalStore.training,
    'last_sync': SyncService.instance.lastSync?.toIso8601String(),
    'last_error': SyncService.instance.lastError,
  }));
  final dynamic zipped = ZipEncoder().encode(a);
  return Uint8List.fromList(List<int>.from(zipped as List));
}
