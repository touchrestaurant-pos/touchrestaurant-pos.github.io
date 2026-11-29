import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../data/media_store.dart';
import '../receipt/download_file.dart';
import '../theme.dart';

/// A picture made small enough to store and send around quickly.
class ShrunkImage {
  ShrunkImage(this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;
}

Map<String, Object>? _shrink(Map<String, Object> a) {
  final decoded = img.decodeImage(a['bytes'] as Uint8List);
  if (decoded == null) return null;
  var out = img.bakeOrientation(decoded); // phone photos come in sideways otherwise
  final maxSide = a['max'] as int;
  if (out.width > maxSide || out.height > maxSide) {
    out = out.width >= out.height
        ? img.copyResize(out, width: maxSide, interpolation: img.Interpolation.average)
        : img.copyResize(out, height: maxSide, interpolation: img.Interpolation.average);
  }
  if (out.hasAlpha) {
    // JPEG has no transparency: put the picture on white, like the till buttons.
    final bg = img.Image(width: out.width, height: out.height);
    img.fill(bg, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(bg, out);
    out = bg;
  }
  return {'bytes': Uint8List.fromList(img.encodeJpg(out, quality: a['q'] as int)), 'mime': 'image/jpeg'};
}

/// Lets the user choose picture files and shrinks each one (longest side
/// [maxSide] pixels). Returns an empty list when nothing was chosen.
Future<List<ShrunkImage>> pickImages(BuildContext context,
    {int maxSide = 600, int quality = 80, bool multiple = false}) async {
  final res = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'],
    allowMultiple: multiple,
    withData: true,
  );
  if (res == null) return [];
  final out = <ShrunkImage>[];
  var failed = 0;
  for (final f in res.files) {
    final b = f.bytes;
    if (b == null) {
      failed++;
      continue;
    }
    final r = await compute(_shrink, {'bytes': b, 'max': maxSide, 'q': quality});
    if (r == null) {
      failed++;
    } else {
      out.add(ShrunkImage(r['bytes'] as Uint8List, r['mime'] as String));
    }
  }
  if (failed > 0 && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(failed == 1 ? 'One file could not be read as a picture.' : '$failed files could not be read as pictures.')));
  }
  return out;
}

String _mimeFor(String? ext) {
  switch ((ext ?? '').toLowerCase()) {
    case 'pdf':
      return 'application/pdf';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'webp':
      return 'image/webp';
    case 'txt':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'doc':
      return 'application/msword';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'xls':
      return 'application/vnd.ms-excel';
    case 'xlsx':
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    default:
      return 'application/octet-stream';
  }
}

String fileSize(num bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

class _NewFile {
  _NewFile(this.name, this.mime, this.data);
  final String name;
  final String mime;
  final Uint8List data;
}

/// Changes to an item's picture and attachments, kept until the item is saved.
class MediaDraft {
  MediaDraft(this.table, this.ownerId);
  final String table;
  final String? ownerId;

  ShrunkImage? newImage;
  bool removeImage = false;
  final List<_NewFile> newFiles = [];
  final Set<String> removedFiles = {};

  bool get dirty => newImage != null || removeImage || newFiles.isNotEmpty || removedFiles.isNotEmpty;

  /// Writes the changes once the item exists (needs the database).
  Future<void> apply(String ownerId) async {
    final store = MediaStore.instance;
    if (newImage != null) {
      await store.setItemImage(table, ownerId, newImage!.bytes, mime: newImage!.mime);
    } else if (removeImage) {
      await store.setItemImage(table, ownerId, null);
    }
    for (final f in newFiles) {
      await store.add(
          kind: 'attachment', ownerTable: table, ownerId: ownerId, fileName: f.name, mime: f.mime, data: f.data);
    }
    for (final id in removedFiles) {
      await store.remove(id);
    }
  }
}

/// Picture and attachments section for the add / edit item dialogs.
class MediaEditor extends StatefulWidget {
  const MediaEditor({super.key, required this.draft, this.pictureHint});
  final MediaDraft draft;
  final String? pictureHint;

  @override
  State<MediaEditor> createState() => _MediaEditorState();
}

class _MediaEditorState extends State<MediaEditor> {
  MediaDraft get d => widget.draft;
  final _store = MediaStore.instance;

  Uint8List? get _shown {
    if (d.newImage != null) return d.newImage!.bytes;
    if (d.removeImage || d.ownerId == null) return null;
    return _store.imageFor(d.table, d.ownerId);
  }

  Future<void> _choosePicture() async {
    final got = await pickImages(context);
    if (got.isEmpty) return;
    setState(() {
      d.newImage = got.first;
      d.removeImage = false;
    });
  }

  Future<void> _addFiles() async {
    final res = await FilePicker.platform.pickFiles(allowMultiple: true, withData: true);
    if (res == null) return;
    final tooBig = <String>[];
    setState(() {
      for (final f in res.files) {
        if (f.bytes == null) continue;
        if (f.bytes!.length > MediaStore.maxAttachmentBytes) {
          tooBig.add(f.name);
          continue;
        }
        d.newFiles.add(_NewFile(f.name, _mimeFor(f.extension), f.bytes!));
      }
    });
    if (tooBig.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Files must be under ${fileSize(MediaStore.maxAttachmentBytes)}. Not added: ${tooBig.join(', ')}')));
    }
  }

  Future<void> _open(Map<String, dynamic> m) async {
    final b = _store.bytes('${m['id']}');
    if (b == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This file is not on this device yet. Try again in a moment.')));
      return;
    }
    await openBytes('${m['file_name']}', b, '${m['mime']}');
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final existing = d.ownerId == null
        ? <Map<String, dynamic>>[]
        : _store.attachments(d.table, d.ownerId).where((m) => !d.removedFiles.contains('${m['id']}')).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 12),
      const Text('Picture', style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 88,
          height: 88,
          decoration: BoxDecoration(
              color: const Color(0xFFF2F4F9),
              border: Border.all(color: Brand.border),
              borderRadius: BorderRadius.circular(10)),
          clipBehavior: Clip.antiAlias,
          child: shown == null
              ? const Icon(Icons.image_outlined, color: Brand.muted, size: 32)
              : Image.memory(shown, fit: BoxFit.cover, gaplessPlayback: true),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 6, children: [
              OutlinedButton.icon(
                  onPressed: _choosePicture,
                  icon: const Icon(Icons.photo_library_outlined, size: 18),
                  label: Text(shown == null ? 'Choose picture' : 'Change')),
              if (shown != null)
                TextButton(
                    onPressed: () => setState(() {
                          d.newImage = null;
                          d.removeImage = true;
                        }),
                    child: const Text('Remove')),
            ]),
            const SizedBox(height: 4),
            Text(widget.pictureHint ?? 'JPG or PNG. It is made smaller automatically.',
                style: const TextStyle(color: Brand.muted, fontSize: 12)),
          ]),
        ),
      ]),
      const SizedBox(height: 14),
      Row(children: [
        const Expanded(child: Text('Attachments', style: TextStyle(fontWeight: FontWeight.w700))),
        TextButton.icon(onPressed: _addFiles, icon: const Icon(Icons.attach_file, size: 18), label: const Text('Add file')),
      ]),
      if (existing.isEmpty && d.newFiles.isEmpty)
        const Text('Spec sheets, supplier documents, allergen info ... (under 5 MB each).',
            style: TextStyle(color: Brand.muted, fontSize: 12)),
      for (final m in existing)
        _fileRow(
          '${m['file_name']}',
          fileSize(m['size_bytes'] as num? ?? 0),
          onOpen: () => _open(m),
          onRemove: () => setState(() => d.removedFiles.add('${m['id']}')),
        ),
      for (final f in d.newFiles)
        _fileRow(f.name, '${fileSize(f.data.length)} · new',
            onOpen: () => openBytes(f.name, f.data, f.mime), onRemove: () => setState(() => d.newFiles.remove(f))),
    ]);
  }

  Widget _fileRow(String name, String sub, {required VoidCallback onOpen, required VoidCallback onRemove}) => ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.insert_drive_file_outlined, color: Brand.navy),
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(sub),
        onTap: onOpen,
        trailing: IconButton(tooltip: 'Remove', icon: const Icon(Icons.close, size: 18), onPressed: onRemove),
      );
}
