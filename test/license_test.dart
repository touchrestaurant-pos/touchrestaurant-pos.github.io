import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/license/license_service.dart';

const _key = 'RPOS1-AUDPLkEEHwWMFURyaXp6bGluZyBEb251dHMgxb3EjHMio43KM8mqX0R7FvZEsoQXij8l07HkD_vYn-Z_XQR78HkuPrQhb_nizQIx--6RNUZN10lu3Naxl0ZJq4hb6FA';

// Made with the keygen (version 2): 3 tills, every module except head office, locked to store
// code 3F9A-12BC, 7 days grace; and one for any store with everything.
const _key2 = 'RPOS2-Agwyf0gEKQWVAwAH3_8_mhK8BwlUZXN0IENhZmU2BcsDYmTx3z5A4-Sum5mkQ7WfyN99WtxCcF-5Cm1G8ymunduLrUgLDGTBkaCh4kxeWhmN0VoZbxs8LH2he6D9';
const _key2all = 'RPOS2-AnvjY54EKQWVAAAH__8AAAAAAAlBbnkgU3RvcmVDK-jVlPSSFILu-1_GIpHsUf87RTj4rlFx-dYcNf70ea83uY2AuPDDVQU5dzqnnyxkl_6679ZYdNHUJ3z9fPo4';

void main() {
  test('version 2 key carries tills, modules, store lock and grace', () {
    final i = LicenseService.instance.parseForTest(_key2)!;
    expect(i.version, 2);
    expect(i.name, 'Test Cafe');
    expect(LicenseService.instance.inspect(_key2), 'Test Cafe|2026-12-01|2027-11-30');
    expect(i.tills, 3);
    expect(i.grace, 7);
    expect(i.lock, 0x3F9A12BC);
    expect((i.modules >> LicenseService.moduleBits['head_office']!) & 1, 0);
    expect((i.modules >> LicenseService.moduleBits['floor_plan']!) & 1, 1);
    final all = LicenseService.instance.parseForTest(_key2all)!;
    expect(all.tills, 0);
    expect(all.lock, 0);
    for (final b in LicenseService.moduleBits.values) {
      expect((all.modules >> b) & 1, 1);
    }
  });
  test('tampered version 2 key is rejected', () {
    final bad = '${_key2.substring(0, 20)}${_key2[20] == 'A' ? 'B' : 'A'}${_key2.substring(21)}';
    expect(LicenseService.instance.parseForTest(bad), isNull);
  });
  test('store code comes from the store id', () {
    // sha256("abc") starts with ba 78 16 bf
    expect(LicenseService.lockOf('abc'), 0xBA7816BF);
  });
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
