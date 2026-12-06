import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/data/logo_colors.dart';
import 'package:restaurant_pos/theme.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('every ready-made theme keeps text readable', () {
    for (final c in AppTheme.choices) {
      final p = c.id == 'standard' ? Palette.standard : Palette.derive(Color(c.primary), Color(c.accent));
      expect(contrast(p.navy, Colors.white), greaterThanOrEqualTo(4.5), reason: c.name);
      expect(contrast(p.gold, p.onGold), greaterThanOrEqualTo(3.0), reason: c.name);
    }
  });

  test('colours that would be unreadable are corrected', () {
    for (final pair in [
      [0xFFFFFFFF, 0xFFFFFFFF],
      [0xFFFFFF00, 0xFFFFFF00],
      [0xFF000000, 0xFF000000],
      [0xFF808080, 0xFF202020],
    ]) {
      final p = Palette.derive(Color(pair[0]), Color(pair[1]));
      expect(contrast(p.navy, Colors.white), greaterThanOrEqualTo(4.5));
      expect(contrast(p.gold, p.navy), greaterThanOrEqualTo(3.0));
      expect(contrast(p.gold, p.onGold), greaterThanOrEqualTo(3.0));
    }
  });

  test('the standard theme is the original navy and gold', () {
    expect(Palette.standard.navy, const Color(0xFF1A2F6C));
    expect(Palette.standard.gold, const Color(0xFFE8A900));
    expect(AppTheme.instance.palette.navy, const Color(0xFF1A2F6C));
  });

  test('colours are taken from a logo, ignoring the white background', () async {
    final im = img.Image(width: 60, height: 60);
    img.fill(im, color: img.ColorRgb8(255, 255, 255));
    img.fillRect(im, x1: 5, y1: 5, x2: 45, y2: 55, color: img.ColorRgb8(20, 40, 160)); // big blue block
    img.fillRect(im, x1: 46, y1: 5, x2: 56, y2: 55, color: img.ColorRgb8(240, 190, 0)); // small yellow stripe
    final c = await LogoColors.fromBytes(Uint8List.fromList(img.encodePng(im)));
    expect(c, isNotNull);
    final main = Color(c!.primary);
    expect(main.b, greaterThan(main.r)); // blue
    expect(c.accent, isNotNull);
    final acc = Color(c.accent!);
    expect(acc.r, greaterThan(acc.b)); // yellow
  });

  test('a logo with only white has no colours to take', () async {
    final im = img.Image(width: 20, height: 20);
    img.fill(im, color: img.ColorRgb8(255, 255, 255));
    expect(await LogoColors.fromBytes(Uint8List.fromList(img.encodePng(im))), isNull);
  });
}
