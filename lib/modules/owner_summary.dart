import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/app_db.dart';
import '../data/local_store.dart';
import '../data/repo.dart';
import '../license/till_registry.dart';
import '../widgets/brand_mark.dart';
import 'modules.dart';

/// Owner's daily summary module: the day's sales, payments, cash short or over, cancellations,
/// refunds and top sellers, sent to the owner. WhatsApp opens with the message ready (a person
/// presses send); email goes by itself from one PC at the set time, and waits for the internet
/// if it is down (it keeps trying until it has gone).
class OwnerSummary {
  OwnerSummary._();
  static final instance = OwnerSummary._();

  static const key = 'owner_summary';
  static bool get enabled => Modules.on(key);
  static String get ownerPhone => Modules.value<String>('owner_phone', '');
  static String get ownerEmail => Modules.value<String>('owner_email', '');
  static String get sendTime => Modules.value<String>('owner_summary_time', '21:30');

  /// This PC sends the email (normally the server PC). Kept on this PC only.
  static bool get isSender => LocalStore.getMeta('owner_summary_sender') ?? TillRegistry.isServer;
  static Map<String, dynamic> get smtp {
    final m = LocalStore.getMeta('smtp');
    return m is Map ? Map<String, dynamic>.from(m) : <String, dynamic>{};
  }

  Timer? _timer;
  String? lastError;

  static String _d(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  static Future<Map<String, dynamic>> fetch(DateTime day) async {
    final r = await AppDb.timed(AppDb.rpc('owner_summary', params: {'p_date': _d(day)}), seconds: 10);
    if (r is Map) return Map<String, dynamic>.from(r);
    if (r is String) return Map<String, dynamic>.from(jsonDecode(r) as Map);
    throw Exception('No summary');
  }

  static String text(Map<String, dynamic> d) {
    final pay = d['payments'] is Map ? Map<String, dynamic>.from(d['payments'] as Map) : <String, dynamic>{};
    final voids = d['voids'] is Map ? d['voids'] as Map : const {};
    final unpaid = d['unpaid'] is Map ? d['unpaid'] as Map : const {};
    final channels = d['channels'] is Map ? Map<String, dynamic>.from(d['channels'] as Map) : <String, dynamic>{};
    final top = d['top'] is List ? d['top'] as List : const [];
    final cashUps = d['cash_ups'] is List ? d['cash_ups'] as List : const [];
    const names = {'store': 'In store', 'uber_eats': 'Uber Eats', 'mr_d': 'Mr D', 'bolt_food': 'Bolt Food', 'own': 'Own delivery'};
    final b = StringBuffer()
      ..writeln('*${companyDisplayName()} - ${d['date']}*')
      ..writeln('Sales: ${money(n(d['sales']))} from ${d['orders']} orders (average ${money(n(d['avg']))})');
    if (n(d['guests']) > 0) b.writeln('Guests: ${d['guests']}');
    if (pay.isNotEmpty) b.writeln('Paid by: ${pay.entries.map((e) => '${methodLabel(e.key)} ${money(n(e.value))}').join(', ')}');
    if (n(d['tips']) > 0) b.writeln('Tips: ${money(n(d['tips']))}');
    if (channels.length > 1 || (channels.isNotEmpty && !channels.containsKey('store'))) {
      b.writeln('Channels: ${channels.entries.map((e) => '${names[e.key] ?? e.key} ${money(n(e.value))}').join(', ')}');
    }
    for (final c in cashUps) {
      if (c is! Map) continue;
      final v = n(c['variance']);
      b.writeln('Cash-up ${c['staff']}: counted ${money(n(c['counted']))}, '
          '${v.abs() < 0.01 ? 'exact' : (v < 0 ? 'SHORT ${money(-v)}' : 'over ${money(v)}')}');
    }
    if (cashUps.isEmpty) b.writeln('Cash-up: not done yet');
    b.writeln('Discounts: ${money(n(d['discounts']))} · Refunds: ${money(n(d['refunds']))}');
    b.writeln('Cancelled: ${voids['count'] ?? 0} (${money(n(voids['total']))})'
        '${n(unpaid['count']) > 0 ? ' · Unpaid: ${unpaid['count']} (${money(n(unpaid['total']))})' : ''}');
    if (top.isNotEmpty) {
      b.writeln('Top sellers: ${top.take(5).map((t) => '${(t as Map)['name']} x${n(t['qty']).toStringAsFixed(0)}').join(', ')}');
    }
    if (n(d['low_stock']) > 0) b.writeln('Low stock: ${d['low_stock']} items at or below the minimum');
    b.write(d['closed'] == true ? 'Day closed.' : 'Day not closed yet.');
    return b.toString();
  }

  /// Opens WhatsApp with the summary for the owner (a person presses send).
  static Future<String?> sendWhatsApp(DateTime day) async {
    final phone = ownerPhone.replaceAll(RegExp(r'[^0-9]'), '');
    if (phone.isEmpty) return 'Add the owner\'s cell number under Settings > Modules > Owner\'s daily summary.';
    final Map<String, dynamic> d;
    try {
      d = await fetch(day);
    } catch (e) {
      return 'The summary needs the store server: $e';
    }
    final cc = Modules.value<String>('phone_country_code', '27');
    final intl = phone.startsWith('0') ? '$cc${phone.substring(1)}' : phone;
    final msg = Uri.encodeComponent(text(d));
    if (!await launchUrl(Uri.parse('whatsapp://send?phone=$intl&text=$msg'))) {
      if (!await launchUrl(Uri.parse('https://wa.me/$intl?text=$msg'), mode: LaunchMode.externalApplication)) {
        return 'WhatsApp could not be opened on this device.';
      }
    }
    return null;
  }

  /// Sends the summary by email now. Returns an error, or null when sent.
  static Future<String?> sendEmail(DateTime day) async {
    final to = ownerEmail.trim();
    final s = smtp;
    if (to.isEmpty) return 'Add the owner\'s email address first.';
    if ('${s['host'] ?? ''}'.isEmpty || '${s['user'] ?? ''}'.isEmpty || '${s['pass'] ?? ''}'.isEmpty) {
      return 'Fill in the email sending details on this PC first.';
    }
    try {
      final d = await fetch(day);
      await Smtp.send(
        host: '${s['host']}',
        port: int.tryParse('${s['port'] ?? 465}') ?? 465,
        user: '${s['user']}',
        password: '${s['pass']}',
        from: '${s['from'] ?? s['user']}',
        to: to.split(RegExp(r'[,;\s]+')).where((e) => e.contains('@')).toList(),
        subject: 'RestoPOS daily summary - ${companyDisplayName()} - ${d['date']}',
        body: text(d).replaceAll('*', ''),
      );
      return null;
    } catch (e) {
      return '$e';
    }
  }

  /// On the sending PC: every few minutes, once the set time has passed, send the day's email
  /// (or a missed one from yesterday). Keeps trying while there is no internet.
  void start() {
    if (kIsWeb) return;
    _timer ??= Timer.periodic(const Duration(minutes: 5), (_) => _tick());
    Future.delayed(const Duration(minutes: 1), _tick);
  }

  bool _busy = false;

  Future<void> _tick() async {
    if (_busy || !enabled || !isSender || ownerEmail.trim().isEmpty || smtp['host'] == null) return;
    if (Modules.value<bool>('owner_summary_email', true) != true) return;
    _busy = true;
    try {
      final now = DateTime.now();
      final parts = sendTime.split(':');
      final at = DateTime(now.year, now.month, now.day, int.tryParse(parts.first) ?? 21,
          parts.length > 1 ? int.tryParse(parts[1]) ?? 30 : 30);
      final last = LocalStore.getMeta('owner_summary_last') as String?;
      final today = _d(now);
      final yesterday = _d(now.subtract(const Duration(days: 1)));
      DateTime? day;
      if (now.isAfter(at) && last != today) {
        day = now;
      } else if (now.isBefore(at) && last != null && last.compareTo(yesterday) < 0) {
        day = now.subtract(const Duration(days: 1)); // the PC was off last night
      }
      if (day == null) return;
      final err = await sendEmail(day);
      lastError = err;
      if (err == null) await LocalStore.setMeta('owner_summary_last', _d(day));
    } finally {
      _busy = false;
    }
  }
}

/// A very small mail sender (SSL on port 465, e.g. Gmail with an app password). Internet needed.
class Smtp {
  static Future<void> send({
    required String host,
    required int port,
    required String user,
    required String password,
    required String from,
    required List<String> to,
    required String subject,
    required String body,
  }) async {
    if (to.isEmpty) throw Exception('No email address to send to.');
    if (port != 465) throw Exception('Use port 465 (SSL). For Gmail: smtp.gmail.com, port 465, and an app password.');
    final socket = await SecureSocket.connect(host, port, timeout: const Duration(seconds: 20));
    final lines = socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter());
    final it = StreamIterator<String>(lines);
    Future<String> reply() async {
      final buf = StringBuffer();
      while (true) {
        if (!await it.moveNext().timeout(const Duration(seconds: 30))) throw Exception('The mail server closed the connection.');
        final l = it.current;
        buf.writeln(l);
        if (l.length < 4 || l[3] != '-') break;
      }
      return buf.toString();
    }

    Future<void> expect(String code, [String? send]) async {
      if (send != null) socket.write('$send\r\n');
      final r = await reply();
      if (!r.startsWith(code)) {
        throw Exception('Mail server said: ${r.trim().split('\n').last}');
      }
    }

    try {
      await expect('220');
      await expect('250', 'EHLO restopos');
      await expect('334', 'AUTH LOGIN');
      await expect('334', base64.encode(utf8.encode(user)));
      await expect('235', base64.encode(utf8.encode(password)));
      await expect('250', 'MAIL FROM:<$from>');
      for (final t in to) {
        await expect('25', 'RCPT TO:<$t>');
      }
      await expect('354', 'DATA');
      final date = HttpDate.format(DateTime.now());
      final safeBody = body.replaceAll('\r\n', '\n').split('\n').map((l) => l.startsWith('.') ? '.$l' : l).join('\r\n');
      socket.write('From: RestoPOS <$from>\r\nTo: ${to.join(', ')}\r\nSubject: =?UTF-8?B?${base64.encode(utf8.encode(subject))}?=\r\n'
          'Date: $date\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n'
          '$safeBody\r\n.\r\n');
      await expect('250');
      socket.write('QUIT\r\n');
    } finally {
      await it.cancel();
      socket.destroy();
    }
  }
}

/// Settings > Modules: the owner's summary settings, with buttons to send now and test the email.
class OwnerSummarySettings extends StatefulWidget {
  const OwnerSummarySettings({super.key});

  @override
  State<OwnerSummarySettings> createState() => _OwnerSummarySettingsState();
}

class _OwnerSummarySettingsState extends State<OwnerSummarySettings> {
  late final _phone = TextEditingController(text: OwnerSummary.ownerPhone);
  late final _email = TextEditingController(text: OwnerSummary.ownerEmail);
  late final _time = TextEditingController(text: OwnerSummary.sendTime);
  late final _host = TextEditingController(text: '${OwnerSummary.smtp['host'] ?? 'smtp.gmail.com'}');
  late final _user = TextEditingController(text: '${OwnerSummary.smtp['user'] ?? ''}');
  late final _pass = TextEditingController(text: '${OwnerSummary.smtp['pass'] ?? ''}');
  String? _msg;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_phone, _email, _time, _host, _user, _pass]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!RegExp(r'^\d{1,2}:\d{2}$').hasMatch(_time.text.trim())) {
      setState(() => _msg = 'Time must look like 21:30.');
      return;
    }
    await Modules.set({
      'owner_phone': _phone.text.trim(),
      'owner_email': _email.text.trim(),
      'owner_summary_time': _time.text.trim(),
    });
    await LocalStore.setMeta('smtp', {
      'host': _host.text.trim(),
      'port': 465,
      'user': _user.text.trim(),
      'pass': _pass.text,
      'from': _user.text.trim(),
    });
    setState(() => _msg = 'Saved.');
  }

  Future<void> _run(Future<String?> Function() f, String ok) async {
    setState(() => _busy = true);
    final err = await f();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _msg = err ?? ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final sender = OwnerSummary.isSender;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 12, runSpacing: 8, children: [
        SizedBox(width: 200, child: TextField(controller: _phone, decoration: const InputDecoration(labelText: 'Owner\'s cell (WhatsApp)', isDense: true))),
        SizedBox(width: 260, child: TextField(controller: _email, decoration: const InputDecoration(labelText: 'Owner\'s email (one or more)', isDense: true))),
        SizedBox(width: 120, child: TextField(controller: _time, decoration: const InputDecoration(labelText: 'Send at', isDense: true, hintText: '21:30'))),
      ]),
      const SizedBox(height: 8),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: sender,
        onChanged: (v) async {
          await LocalStore.setMeta('owner_summary_sender', v);
          setState(() {});
        },
        title: const Text('This PC sends the email'),
        subtitle: const Text('Normally the server PC (on at closing time). The email needs internet; it waits and tries again if it is down.'),
      ),
      if (sender) ...[
        const Text('Email sending details (kept on this PC only)', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Wrap(spacing: 12, runSpacing: 8, children: [
          SizedBox(width: 200, child: TextField(controller: _host, decoration: const InputDecoration(labelText: 'Mail server (port 465)', isDense: true))),
          SizedBox(width: 240, child: TextField(controller: _user, decoration: const InputDecoration(labelText: 'Sending email address', isDense: true))),
          SizedBox(
              width: 200,
              child: TextField(controller: _pass, obscureText: true, decoration: const InputDecoration(labelText: 'App password', isDense: true))),
        ]),
        const Text('Gmail: turn on 2-step verification, then make an "app password" at myaccount.google.com/apppasswords.',
            style: TextStyle(fontSize: 12, color: Colors.black54)),
      ],
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.tonal(onPressed: _busy ? null : _save, child: const Text('Save')),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() => OwnerSummary.sendWhatsApp(DateTime.now()), 'WhatsApp opened with today\'s summary.'),
          icon: const Icon(Icons.chat_outlined),
          label: const Text('Send today\'s summary by WhatsApp'),
        ),
        if (sender)
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _run(() async {
              await _save();
              return OwnerSummary.sendEmail(DateTime.now());
            }, 'Email sent to ${_email.text.trim()}.'),
            icon: const Icon(Icons.email_outlined),
            label: const Text('Send a test email now'),
          ),
      ]),
      if (_msg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_msg!, style: const TextStyle(fontWeight: FontWeight.w700))),
    ]);
  }
}
