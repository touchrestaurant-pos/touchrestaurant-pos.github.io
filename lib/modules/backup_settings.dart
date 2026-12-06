import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../platform/auto_backup.dart';
import '../theme.dart';
import 'modules.dart';

/// Settings > Backups & tools: the nightly backup (Backups module) for this PC.
class BackupSettingsCard extends StatefulWidget {
  const BackupSettingsCard({super.key});

  @override
  State<BackupSettingsCard> createState() => _BackupSettingsCardState();
}

class _BackupSettingsCardState extends State<BackupSettingsCard> {
  final b = AutoBackup.instance;
  late final _folder = TextEditingController(text: b.folder);
  late final _offsite = TextEditingController(text: b.offsiteFolder);
  final _pass = TextEditingController();
  String? _msg;
  bool _err = false;

  @override
  void dispose() {
    _folder.dispose();
    _offsite.dispose();
    _pass.dispose();
    super.dispose();
  }

  String _when(DateTime? t) {
    if (t == null) return 'never';
    final l = t.toLocal();
    String two(int x) => x.toString().padLeft(2, '0');
    return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final on = Modules.on(Modules.backup);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: ListenableBuilder(
          listenable: b,
          builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Automatic nightly backup', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            if (!on)
              const Text('Switch on "Nightly backup" under Settings > Modules to use this.',
                  style: TextStyle(color: Brand.muted))
            else if (!b.supported)
              const Text(
                  'Set this up on the server PC: the Windows PC that has PostgreSQL and the store database. '
                  'Cloud databases are backed up by the cloud provider.',
                  style: TextStyle(color: Brand.muted))
            else ...[
              const Text(
                  'This PC makes a full copy of the store database every night into the folder below, for example a '
                  'USB stick or a second drive. If the PC is off at that time, the copy is made when RestoPOS opens again. '
                  'No internet is needed.',
                  style: TextStyle(color: Brand.muted)),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _folder,
                    decoration: const InputDecoration(
                        labelText: 'Backup folder on this PC', hintText: r'e.g. E:\RestoPOS Backups', isDense: true),
                    onSubmitted: (v) => b.configure(folder: v),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Choose'),
                  onPressed: () async {
                    final dir = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Folder for the nightly backups');
                    if (dir == null) return;
                    _folder.text = dir;
                    await b.configure(folder: dir);
                  },
                ),
              ]),
              const SizedBox(height: 12),
              Wrap(spacing: 16, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('Every night at '),
                  DropdownButton<String>(
                    value: b.time,
                    items: [
                      for (var h = 18; h <= 23; h++) '${h.toString().padLeft(2, '0')}:00',
                      for (var h = 0; h <= 6; h++) '${h.toString().padLeft(2, '0')}:00',
                      if (!RegExp(r'^\d\d:00$').hasMatch(b.time)) b.time,
                    ].toSet().map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                    onChanged: (v) => b.configure(time: v),
                  ),
                ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('Keep the last '),
                  DropdownButton<int>(
                    value: [7, 14, 30, 60, 90].contains(b.keep) ? b.keep : 14,
                    items: [7, 14, 30, 60, 90].map((k) => DropdownMenuItem(value: k, child: Text('$k'))).toList(),
                    onChanged: (v) => b.configure(keep: v),
                  ),
                  const Text(' copies'),
                ]),
              ]),
              const SizedBox(height: 10),
              Text('Last backup on this PC: ${_when(b.lastOnThisPc)}'
                  '${b.lastAnywhere != null && _when(b.lastAnywhere) != _when(b.lastOnThisPc) ? ' · on any PC: ${_when(b.lastAnywhere)}' : ''}'),
              if (b.lastError != null)
                Text(b.lastError!, style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              FilledButton.icon(
                icon: b.running
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.backup),
                label: Text(b.running ? 'Backing up...' : 'Back up now'),
                onPressed: b.running
                    ? null
                    : () async {
                        await b.configure(folder: _folder.text);
                        final e = await b.backupNow();
                        if (!mounted) return;
                        setState(() {
                          _err = e != null;
                          _msg = e ?? 'Backup saved in ${b.folder}.';
                        });
                      },
              ),
              if (_msg != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_msg!, style: TextStyle(color: _err ? Brand.red : Brand.green, fontWeight: FontWeight.w700)),
                ),
              const Divider(height: 28),
              const Text('Second copy somewhere else', style: TextStyle(fontWeight: FontWeight.w700)),
              const Text(
                  'A backup on the same PC is lost if the PC is stolen, burns or dies. Choose a OneDrive, Google Drive or '
                  'Dropbox folder (it uploads by itself when the internet is there) or a second USB stick. With a password '
                  'the copy is encrypted, so nobody else can read it - keep the password safe, it is needed to restore.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _offsite,
                    decoration: const InputDecoration(labelText: 'Second copy folder', hintText: r'e.g. C:\Users\Owner\OneDrive\RestoPOS', isDense: true),
                    onSubmitted: (v) => b.configureOffsite(folder: v),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Choose'),
                  onPressed: () async {
                    final dir = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Folder for the second copy');
                    if (dir == null) return;
                    _offsite.text = dir;
                    await b.configureOffsite(folder: dir);
                  },
                ),
              ]),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _pass,
                    obscureText: true,
                    decoration: InputDecoration(
                        labelText: b.encrypts ? 'Encryption password (set - type a new one to change)' : 'Encryption password (optional)',
                        isDense: true),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () async {
                    await b.configureOffsite(folder: _offsite.text, password: _pass.text.isEmpty ? null : _pass.text);
                    _pass.clear();
                    setState(() {
                      _err = false;
                      _msg = 'Second copy settings saved.';
                    });
                  },
                  child: const Text('Save'),
                ),
              ]),
              if (b.offsiteError != null)
                Text(b.offsiteError!, style: const TextStyle(color: Brand.red, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.lock_open),
                label: const Text('Open an encrypted backup (.rpbk)'),
                onPressed: () async {
                  final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: const ['rpbk']);
                  final path = res?.files.single.path;
                  if (path == null || !context.mounted) return;
                  final pc = TextEditingController();
                  final pass = await showDialog<String>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Backup password'),
                      content: TextField(controller: pc, obscureText: true, autofocus: true),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                        FilledButton(onPressed: () => Navigator.pop(ctx, pc.text), child: const Text('Open')),
                      ],
                    ),
                  );
                  if (pass == null || pass.isEmpty) return;
                  try {
                    final out = await AutoBackup.decryptFile(path, pass);
                    setState(() {
                      _err = false;
                      _msg = 'Saved as $out. Restore that file with pgAdmin.';
                    });
                  } catch (e) {
                    setState(() {
                      _err = true;
                      _msg = e is FormatException ? e.message : '$e';
                    });
                  }
                },
              ),
              const SizedBox(height: 8),
              const Text(
                  'To restore a copy: pgAdmin 4 (installed with PostgreSQL) > right-click the restopos database > Restore.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),

            ],
          ]),
        ),
      ),
    );
  }
}
