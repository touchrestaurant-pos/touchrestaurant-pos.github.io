import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:image/image.dart' as img;

import 'db_profiles.dart';
import 'local_store.dart';
import 'repo.dart';

/// The company logo for a store database (no internet, no cloud storage): a small PNG kept in the
/// database as a data link, so every till, the slips and the customer display show the same logo.
/// The cloud database keeps using a hosted picture link.
class LogoStore {
  LogoStore._();

  /// Shrinks a picture to at most [maxSide] pixels and returns it as a PNG data link, or null if
  /// the file is not a picture.
  static Future<String?> dataUri(Uint8List bytes, {int maxSide = 400}) async {
    final png = await compute(_shrinkPng, {'bytes': bytes, 'max': maxSide});
    return png == null ? null : 'data:image/png;base64,${base64Encode(png)}';
  }

  static Uint8List? _shrinkPng(Map<String, Object> a) {
    final decoded = img.decodeImage(a['bytes'] as Uint8List);
    if (decoded == null) return null;
    var out = img.bakeOrientation(decoded);
    final maxSide = a['max'] as int;
    if (out.width > maxSide || out.height > maxSide) {
      out = out.width >= out.height
          ? img.copyResize(out, width: maxSide, interpolation: img.Interpolation.average)
          : img.copyResize(out, height: maxSide, interpolation: img.Interpolation.average);
    }
    return Uint8List.fromList(img.encodePng(out, level: 9));
  }

  static final Map<String, Uint8List> _decoded = {};

  /// The picture bytes of a stored logo value: a data link, or a file on this PC. Null for a web
  /// link (shown with Image.network) or anything that cannot be read.
  static Uint8List? bytesOf(String url) {
    if (url.isEmpty || url.startsWith('http')) return null;
    final hit = _decoded[url];
    if (hit != null) return hit;
    Uint8List? b;
    try {
      b = url.startsWith('data:')
          ? base64Decode(url.substring(url.indexOf(',') + 1))
          : (kIsWeb ? null : File(url).readAsBytesSync());
    } catch (_) {
      b = null;
    }
    if (b != null) {
      if (_decoded.length > 4) _decoded.clear();
      _decoded[url] = b;
    }
    return b;
  }

  /// Older versions saved the logo as a file on the PC that uploaded it, so other tills could not
  /// show it. If this PC has that file, it is moved into the database.
  static Future<void> moveFileLogoIntoDatabase() async {
    if (kIsWeb || !DbProfiles.isPostgres) return;
    final url = '${companyRow()?['logo_url'] ?? ''}';
    if (url.isEmpty || url.startsWith('data:') || url.startsWith('http')) return;
    try {
      final f = File(url);
      if (!f.existsSync()) return;
      final uri = await dataUri(await f.readAsBytes());
      if (uri == null) return;
      await LocalStore.patch('company_settings', 1, {'logo_url': uri});
    } catch (_) {
      // keep the old value; nothing is lost
    }
  }
}

/// A widget for a stored logo value (web link, data link or file), or [fallback] if it cannot be shown.
Widget logoImage(String url, {double? width, double? height, BoxFit? fit, required Widget fallback}) {
  if (url.isEmpty) return fallback;
  if (url.startsWith('http')) {
    return Image.network(url, width: width, height: height, fit: fit, errorBuilder: (_, __, ___) => fallback);
  }
  final b = LogoStore.bytesOf(url);
  if (b == null) return fallback;
  return Image.memory(b, width: width, height: height, fit: fit, gaplessPlayback: true, errorBuilder: (_, __, ___) => fallback);
}
