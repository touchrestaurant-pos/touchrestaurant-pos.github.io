import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/license/license_service.dart';

const _key = 'RPOS1-AUDPLkEEHwWMFURyaXp6bGluZyBEb251dHMgxb3EjHMio43KM8mqX0R7FvZEsoQXij8l07HkD_vYn-Z_XQR78HkuPrQhb_nizQIx--6RNUZN10lu3Naxl0ZJq4hb6FA';

void main() {
  test('license key from keygen verifies', () {
    final s = LicenseService.instance;
    expect(s.inspect(_key), 'Drizzling Donuts ŽČ|2026-11-21|2027-11-21');
  });
  test('tampered key is rejected', () {
    final s = LicenseService.instance;
    final bad = '${_key.substring(0, _key.length - 3)}AAA';
    expect(s.inspect(bad), isNull);
    expect(s.inspect('RPOS1-abc'), isNull);
    expect(s.inspect('garbage'), isNull);
  });
}
