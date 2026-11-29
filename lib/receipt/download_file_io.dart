import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:url_launcher/url_launcher.dart';

/// Phones and desktop: ask where to save the file.
Future<void> downloadBytes(String name, Uint8List bytes, String mime) async {
  final path = await FilePicker.platform.saveFile(fileName: name, bytes: bytes);
  if (path != null && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    await File(path).writeAsBytes(bytes);
  }
}

/// Opens a file in the program Windows (or the phone) uses for it, by writing a
/// temporary copy. Falls back to "save as" when nothing can open it.
Future<void> openBytes(String name, Uint8List bytes, String mime) async {
  try {
    final dir = await Directory.systemTemp.createTemp('restopos');
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final file = File('${dir.path}${Platform.pathSeparator}${safe.isEmpty ? 'file' : safe}');
    await file.writeAsBytes(bytes);
    if (await launchUrl(Uri.file(file.path))) return;
  } catch (_) {}
  await downloadBytes(name, bytes, mime);
}
