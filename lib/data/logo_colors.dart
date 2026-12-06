import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// The two main colours of a logo: [primary] is the most common real colour, [accent] the most common
/// colour that looks clearly different from it (null when the logo has only one colour).
class LogoColors {
  final int primary;
  final int? accent;
  const LogoColors(this.primary, this.accent);

  static Future<LogoColors?> fromBytes(Uint8List bytes) async {
    final r = await compute(_work, bytes);
    return r == null ? null : LogoColors(r[0], r.length > 1 && r[1] != 0 ? r[1] : null);
  }

  static List<int>? _work(Uint8List bytes) {
    var im = img.decodeImage(bytes);
    if (im == null) return null;
    if (im.width > 64 || im.height > 64) {
      im = im.width >= im.height ? img.copyResize(im, width: 64) : img.copyResize(im, height: 64);
    }
    final buckets = <int, double>{};
    for (var y = 0; y < im.height; y++) {
      for (var x = 0; x < im.width; x++) {
        final p = im.getPixel(x, y);
        final a = p.a / (p.maxChannelValue == 0 ? 255 : p.maxChannelValue) * 255;
        if (a < 200) continue; // see-through
        final sc = p.maxChannelValue == 0 ? 1.0 : 255 / p.maxChannelValue;
        final r = (p.r * sc).round(), g = (p.g * sc).round(), b = (p.b * sc).round();
        final hsv = _hsv(r, g, b);
        if (hsv[2] > 0.93 && hsv[1] < 0.12) continue; // white background
        // Group similar colours (16 steps per channel); colourful pixels count a little more.
        final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
        buckets[key] = (buckets[key] ?? 0) + 1 + hsv[1] * 2;
      }
    }
    if (buckets.isEmpty) return null;
    final ranked = buckets.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    int rgb(int key) => 0xFF000000 | ((((key >> 8) & 15) * 17) << 16) | ((((key >> 4) & 15) * 17) << 8) | ((key & 15) * 17);
    final main = ranked.first.key;
    final mh = _hsv((main >> 8 & 15) * 17, (main >> 4 & 15) * 17, (main & 15) * 17);
    int? accent;
    for (final e in ranked.skip(1)) {
      final k = e.key;
      final h = _hsv((k >> 8 & 15) * 17, (k >> 4 & 15) * 17, (k & 15) * 17);
      final hueGap = min((h[0] - mh[0]).abs(), 360 - (h[0] - mh[0]).abs());
      final differs = (h[1] > 0.35 && h[2] > 0.4 && (hueGap > 35 || mh[1] < 0.25)) || (h[2] - mh[2]).abs() > 0.55;
      if (differs && e.value > ranked.first.value * 0.04) {
        accent = rgb(k);
        break;
      }
    }
    return [rgb(main), accent ?? 0];
  }

  /// [hue 0-360, saturation 0-1, value 0-1]
  static List<double> _hsv(int r, int g, int b) {
    final rf = r / 255, gf = g / 255, bf = b / 255;
    final mx = max(rf, max(gf, bf)), mn = min(rf, min(gf, bf));
    final d = mx - mn;
    double h = 0;
    if (d != 0) {
      if (mx == rf) {
        h = 60 * (((gf - bf) / d) % 6);
      } else if (mx == gf) {
        h = 60 * ((bf - rf) / d + 2);
      } else {
        h = 60 * ((rf - gf) / d + 4);
      }
    }
    return [h < 0 ? h + 360 : h, mx == 0 ? 0 : d / mx, mx];
  }
}
