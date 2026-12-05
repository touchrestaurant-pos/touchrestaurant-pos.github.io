import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app_version.dart';

void main() {
  test('the version shown in Settings matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final m = RegExp(r'^version:\s*([0-9.]+)\+\d+', multiLine: true).firstMatch(pubspec);
    expect(m, isNotNull, reason: 'pubspec.yaml needs a line like "version: 2026.12.5+1"');
    expect(m!.group(1), appVersion);
  });
}
