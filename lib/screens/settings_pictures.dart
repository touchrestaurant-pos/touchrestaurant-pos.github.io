import 'package:flutter/material.dart';

import '../data/db_error.dart';
import '../data/local_store.dart';
import '../data/media_store.dart';
import '../data/repo.dart';
import '../data/sync_service.dart';
import '../theme.dart';
import '../widgets/media_editor.dart';

/// Settings: pictures on the till buttons, and the pictures shown behind the
/// sign-in (lock) screen.
class PicturesSettingsCard extends StatefulWidget {
  const PicturesSettingsCard({super.key});

  @override
  State<PicturesSettingsCard> createState() => _PicturesSettingsCardState();
}

class _PicturesSettingsCardState extends State<PicturesSettingsCard> {
  bool _busy = false;
  String? _msg;
  bool _msgErr = false;

  @override
  void initState() {
    super.initState();
    MediaStore.instance.refresh(force: true);
  }

  void _say(String m, {bool error = false}) => setState(() {
        _msg = m;
        _msgErr = error;
      });

  Future<void> _setting(String key, dynamic value) async {
    await LocalStore.upsert('company_settings', {
      ...(companyRow() ?? {'id': 1}),
      'id': 1,
      key: value,
    });
    setState(() {});
    await SyncService.instance.syncNow();
  }

  Future<void> _addWallpapers() async {
    final got = await pickImages(context, maxSide: 1920, quality: 82, multiple: true);
    if (got.isEmpty) return;
    setState(() => _busy = true);
    try {
      var order = MediaStore.instance.wallpaperList.fold<int>(0, (m, e) {
        final v = (e['sort_order'] as num? ?? 0).toInt();
        return v > m ? v : m;
      });
      for (final g in got) {
        order++;
        await MediaStore.instance.add(
            kind: 'wallpaper', fileName: 'wallpaper.jpg', mime: g.mime, data: g.bytes, sortOrder: order);
      }
      _say(got.length == 1 ? 'Picture added.' : '${got.length} pictures added.');
    } catch (e) {
      _say(dbErrorText(e, 'Adding pictures needs an internet connection.'), error: true);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _remove(String id) async {
    setState(() => _busy = true);
    try {
      await MediaStore.instance.remove(id);
      _say('Picture removed.');
    } catch (e) {
      _say(dbErrorText(e, 'Removing pictures needs an internet connection.'), error: true);
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = companyRow() ?? const {};
    final secs = (c['wallpaper_seconds'] as num? ?? 8).toInt();
    return ListenableBuilder(
      listenable: MediaStore.instance,
      builder: (context, _) {
        final store = MediaStore.instance;
        final walls = store.wallpaperList;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Pictures', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              if (store.missingTable) ...[
                const SizedBox(height: 8),
                const Text(
                    'This database does not have the pictures table yet. Ask your installer to run the latest database update.',
                    style: TextStyle(color: Brand.red, fontWeight: FontWeight.w600)),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Show pictures on the till buttons'),
                subtitle: const Text('Add a picture to a menu item under Menu > Edit. Items without one show a plain icon.'),
                value: c['show_item_images'] == true,
                onChanged: (v) => _setting('show_item_images', v),
              ),
              const Divider(height: 24),
              const Text('Sign-in screen pictures', style: TextStyle(fontWeight: FontWeight.w700)),
              const Text(
                  'Shown behind the sign-in panel when nobody is signed in or the till is locked. '
                  'With more than one, they take turns.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
              const SizedBox(height: 10),
              Wrap(spacing: 10, runSpacing: 10, children: [
                for (final m in walls)
                  Stack(children: [
                    Container(
                      width: 160,
                      height: 90,
                      decoration: BoxDecoration(
                          color: const Color(0xFFF2F4F9),
                          border: Border.all(color: Brand.border),
                          borderRadius: BorderRadius.circular(8)),
                      clipBehavior: Clip.antiAlias,
                      child: store.bytes('${m['id']}') == null
                          ? const Center(child: Text('Loading...', style: TextStyle(color: Brand.muted)))
                          : Image.memory(store.bytes('${m['id']}')!, fit: BoxFit.cover, cacheWidth: 320),
                    ),
                    Positioned(
                      right: 2,
                      top: 2,
                      child: Material(
                        color: Colors.black54,
                        shape: const CircleBorder(),
                        child: IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Remove',
                          icon: const Icon(Icons.close, color: Colors.white, size: 16),
                          onPressed: _busy ? null : () => _remove('${m['id']}'),
                        ),
                      ),
                    ),
                  ]),
                SizedBox(
                  width: 160,
                  height: 90,
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _addWallpapers,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                    label: Text(_busy ? 'Saving...' : 'Add pictures'),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                const Text('Change picture every'),
                const SizedBox(width: 10),
                DropdownButton<int>(
                  value: const [5, 8, 15, 30, 60].contains(secs) ? secs : 8,
                  items: [
                    for (final s in const [5, 8, 15, 30, 60]) DropdownMenuItem(value: s, child: Text('$s seconds')),
                  ],
                  onChanged: (v) => _setting('wallpaper_seconds', v ?? 8),
                ),
              ]),
              const Text('Wide pictures (landscape) fill the screen best.',
                  style: TextStyle(color: Brand.muted, fontSize: 12)),
              if (_msg != null) ...[
                const SizedBox(height: 8),
                Text(_msg!, style: TextStyle(color: _msgErr ? Brand.red : Brand.green, fontWeight: FontWeight.w600)),
              ],
            ]),
          ),
        );
      },
    );
  }
}
