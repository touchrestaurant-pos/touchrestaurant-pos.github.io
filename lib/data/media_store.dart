import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'app_db.dart';
import 'db_profiles.dart';
import 'local_store.dart';

/// Pictures, attachments and sign-in wallpapers (the `media` table).
///
/// File contents are large, so they are not part of the normal table sync.
/// Instead this keeps a list of what exists (without contents), and downloads
/// the contents of anything new or changed once, into its own box on the device.
/// That copy is what the till and the sign-in screen show, so pictures still
/// appear with no connection.
class MediaStore extends ChangeNotifier {
  MediaStore._();
  static final instance = MediaStore._();

  /// Keep files small enough for the database and for slow store networks.
  static const maxAttachmentBytes = 5 * 1024 * 1024;

  static const _cols = 'id,kind,owner_table,owner_id,file_name,mime,size_bytes,sort_order,updated_at';

  Box? _box;
  bool _refreshing = false;
  DateTime? _lastRefresh;

  /// True when the database does not have the media table yet (cloud database
  /// that still needs migration 037).
  bool missingTable = false;

  String get _prefix => '${DbProfiles.activeName}|';

  Future<void> init() async {
    _box ??= await Hive.openBox('media');
  }

  List<Map<String, dynamic>> get _index {
    final raw = _box?.get('${_prefix}_index');
    if (raw is! List) return [];
    return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Uint8List? bytes(String id) {
    final v = _box?.get('$_prefix$id');
    if (v is Uint8List) return v;
    if (v is List) return Uint8List.fromList(v.cast<int>());
    return null;
  }

  /// The picture of a menu or stock item, or null.
  Map<String, dynamic>? imageMeta(String table, dynamic ownerId) {
    final list = _index
        .where((m) => m['kind'] == 'item_image' && m['owner_table'] == table && '${m['owner_id']}' == '$ownerId')
        .toList()
      ..sort((a, b) => '${b['updated_at']}'.compareTo('${a['updated_at']}'));
    return list.isEmpty ? null : list.first;
  }

  Uint8List? imageFor(String table, dynamic ownerId) {
    final m = imageMeta(table, ownerId);
    return m == null ? null : bytes('${m['id']}');
  }

  List<Map<String, dynamic>> attachments(String table, dynamic ownerId) => _index
      .where((m) => m['kind'] == 'attachment' && m['owner_table'] == table && '${m['owner_id']}' == '$ownerId')
      .toList()
    ..sort((a, b) => '${a['file_name']}'.toLowerCase().compareTo('${b['file_name']}'.toLowerCase()));

  List<Map<String, dynamic>> get wallpaperList => _index.where((m) => m['kind'] == 'wallpaper').toList()
    ..sort((a, b) {
      final s = (a['sort_order'] as num? ?? 0).compareTo(b['sort_order'] as num? ?? 0);
      return s != 0 ? s : '${a['updated_at']}'.compareTo('${b['updated_at']}');
    });

  /// Wallpaper pictures that are on this device, in order.
  List<Uint8List> get wallpapers =>
      [for (final m in wallpaperList) if (bytes('${m['id']}') != null) bytes('${m['id']}')!];

  /// Checks the server for new, changed or removed files and downloads what is
  /// missing. Cheap when nothing changed (one small query).
  Future<void> refresh({bool force = false}) async {
    await init();
    if (_refreshing || !DbProfiles.hasActive) return;
    if (!force && _lastRefresh != null && DateTime.now().difference(_lastRefresh!) < const Duration(seconds: 45)) {
      return;
    }
    _refreshing = true;
    try {
      final rows = await AppDb.from('media').select(_cols);
      final list = (rows as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      missingTable = false;
      final old = {for (final m in _index) '${m['id']}': m};
      final need = <String>[];
      for (final m in list) {
        final id = '${m['id']}';
        final was = old[id];
        if (was == null || '${was['updated_at']}' != '${m['updated_at']}' || bytes(id) == null) need.add(id);
      }
      for (var i = 0; i < need.length; i += 5) {
        final chunk = need.sublist(i, i + 5 > need.length ? need.length : i + 5);
        final got = await AppDb.from('media').select('id,data').inFilter('id', chunk);
        for (final r in (got as List)) {
          final m = Map<String, dynamic>.from(r as Map);
          await _box!.put('$_prefix${m['id']}', base64Decode('${m['data']}'));
        }
      }
      final keep = {for (final m in list) '${m['id']}'};
      for (final id in old.keys) {
        if (!keep.contains(id)) await _box!.delete('$_prefix$id');
      }
      final changed = need.isNotEmpty || keep.length != old.length;
      await _box!.put('${_prefix}_index', list);
      _lastRefresh = DateTime.now();
      if (changed) notifyListeners();
    } catch (e) {
      final t = '$e';
      if (t.contains('media') && (t.contains('does not exist') || t.contains('42P01') || t.contains('PGRST205'))) {
        missingTable = true;
      }
      // Offline or not allowed yet: keep what is on the device.
    } finally {
      _refreshing = false;
    }
  }

  /// Saves a file to the database and keeps a copy on this device straight away.
  Future<String> add({
    required String kind,
    String? ownerTable,
    String? ownerId,
    required String fileName,
    required String mime,
    required Uint8List data,
    int sortOrder = 0,
  }) async {
    await init();
    final id = LocalStore.newId();
    final now = DateTime.now().toUtc().toIso8601String();
    await AppDb.from('media').insert({
      'id': id,
      'kind': kind,
      'owner_table': ownerTable,
      'owner_id': ownerId,
      'file_name': fileName,
      'mime': mime,
      'size_bytes': data.length,
      'data': base64Encode(data),
      'sort_order': sortOrder,
    });
    await _box!.put('$_prefix$id', data);
    await _box!.put('${_prefix}_index', [
      ..._index,
      {
        'id': id,
        'kind': kind,
        'owner_table': ownerTable,
        'owner_id': ownerId,
        'file_name': fileName,
        'mime': mime,
        'size_bytes': data.length,
        'sort_order': sortOrder,
        'updated_at': now,
      }
    ]);
    notifyListeners();
    return id;
  }

  Future<void> remove(String id) async {
    await init();
    await AppDb.from('media').delete().eq('id', id);
    await _box!.delete('$_prefix$id');
    await _box!.put('${_prefix}_index', _index.where((m) => '${m['id']}' != id).toList());
    notifyListeners();
  }

  /// Replaces the picture of an item (or removes it when [data] is null).
  Future<void> setItemImage(String table, String ownerId, Uint8List? data, {String mime = 'image/jpeg'}) async {
    final old = _index
        .where((m) => m['kind'] == 'item_image' && m['owner_table'] == table && '${m['owner_id']}' == ownerId)
        .map((m) => '${m['id']}')
        .toList();
    if (data != null) {
      await add(
          kind: 'item_image',
          ownerTable: table,
          ownerId: ownerId,
          fileName: 'picture.${mime == 'image/png' ? 'png' : 'jpg'}',
          mime: mime,
          data: data);
    }
    for (final id in old) {
      await remove(id);
    }
  }
}
