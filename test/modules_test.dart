import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/data/local_store.dart';
import 'package:restaurant_pos/data/outbox_pusher.dart';
import 'package:restaurant_pos/data/repo.dart';
import 'package:restaurant_pos/data/sync_service.dart';
import 'package:restaurant_pos/modules/loyalty.dart';
import 'package:restaurant_pos/modules/modules.dart';
import 'package:restaurant_pos/modules/staff_hours.dart';

/// Tests for the optional modules (Settings > Modules). They run on this computer only: no
/// database, no internet. Run them with Run-Tests.bat (or `flutter test`).

/// A pretend server that keeps what it was sent.
class FakeServer implements SyncBackend {
  final inserts = <String, List<Map<String, dynamic>>>{};
  final updates = <String, List<Map<String, dynamic>>>{};

  @override
  Future<void> insert(String table, Map<String, dynamic> row) async =>
      inserts.putIfAbsent(table, () => []).add(Map.of(row));

  @override
  Future<bool> update(String table, dynamic id, Map<String, dynamic> fields) async {
    updates.putIfAbsent(table, () => []).add(Map.of(fields));
    return true;
  }

  @override
  Future<void> delete(String table, dynamic id) async {}
}

/// This device "uses" a store database (so nothing tries to reach the cloud in a test).
Future<void> _offlineStore({Map<String, dynamic> modules = const {}}) async {
  await LocalStore.setMeta('db_profiles', [
    {'name': 'Test', 'type': 'postgres', 'host': '127.0.0.1', 'port': '5432', 'database': 'x', 'username': 'x', 'password': 'x'}
  ]);
  await LocalStore.setMeta('db_active', 'Test');
  await LocalStore.setRows('company_settings', [
    {'id': 1, 'company_name': 'Test shop', 'modules': modules}
  ]);
}

Map<String, dynamic> _lastOutbox() => Map<String, dynamic>.from(LocalStore.pending().last.value);

void main() {
  setUpAll(() async {
    await LocalStore.initAt(Directory.systemTemp.createTempSync('pos_modules_test').path);
  });
  setUp(() async {
    await LocalStore.clearAll();
    await _offlineStore();
  });

  group('Switching modules on and off', () {
    test('every module is off until switched on', () {
      for (final m in [
        Modules.blindCashup,
        Modules.kitchenItems,
        Modules.busyTables,
        Modules.dashboard,
        Modules.poSuggestions,
        Modules.backup,
        Modules.staffHours,
        Modules.cardMachine,
        Modules.wholeUnits,
        Modules.receiptsLoyalty,
      ]) {
        expect(Modules.on(m), isFalse, reason: m);
      }
    });

    test('a change is saved on this till at once and sent naming only what changed', () async {
      await _offlineStore(modules: {'blind_cashup': true, 'po_days': 7});
      await Modules.set({'kitchen_items': true});
      expect(Modules.on(Modules.kitchenItems), isTrue);
      expect(Modules.on(Modules.blindCashup), isTrue, reason: 'other switches are kept');
      final sent = _lastOutbox();
      expect(sent['table'], 'company_settings');
      expect(sent['op'], 'update');
      final m = Map<String, dynamic>.from(sent['fields']['modules'] as Map);
      expect(m['_changed'], ['kitchen_items']);
      expect(m['kitchen_items'], isTrue);
    });

    test('two changes are two uploads (never folded into one)', () async {
      await Modules.set({'staff_hours': true});
      await Modules.set({'card_machine': true});
      final ups = LocalStore.pending().where((e) => e.value['table'] == 'company_settings').toList();
      expect(ups.length, 2);
      expect((ups[0].value['fields']['modules'] as Map)['_changed'], ['staff_hours']);
      expect((ups[1].value['fields']['modules'] as Map)['_changed'], ['card_machine']);
    });

    test('while a change waits, a fresh copy from the database keeps it and the other switches', () async {
      await _offlineStore(modules: {'a': true, 'b': true});
      await Modules.set({'b': false});
      // Meanwhile another till switched "c" on; this is what the database now says.
      final fromServer = <Map<String, dynamic>>[
        {'id': 1, 'modules': <String, dynamic>{'a': true, 'b': true, 'c': true}}
      ];
      final merged = SyncService.withPending('company_settings', fromServer).first['modules'] as Map;
      expect(merged['a'], isTrue);
      expect(merged['b'], isFalse, reason: 'our change waiting to be sent');
      expect(merged['c'], isTrue, reason: 'the other till\'s change');
      expect(merged.containsKey('_changed'), isFalse);
    });

    test('a switched-off module changes nothing: everything goes to the kitchen', () async {
      await LocalStore.setRows('products', [
        {'id': 'cola', 'name': 'Cola', 'send_to_kitchen': false}
      ]);
      expect(Modules.forKitchen({'product_id': 'cola'}), isTrue);
    });

    test('database without the modules update: switches are not offered', () async {
      await LocalStore.setRows('company_settings', [
        {'id': 1, 'company_name': 'Old'}
      ]);
      expect(Modules.available, isFalse);
      await _offlineStore();
      expect(Modules.available, isTrue);
    });
  });

  group('Blind cash-up', () {
    test('off: nobody counts blind', () {
      expect(Modules.blindCount(isAdmin: false, saved: false), isFalse);
    });
    test('on: staff count blind, before and after saving', () async {
      await _offlineStore(modules: {'blind_cashup': true});
      expect(Modules.blindCount(isAdmin: false, saved: false), isTrue);
      expect(Modules.blindCount(isAdmin: false, saved: true), isTrue);
    });
    test('on: admins see the figures, unless "admins count blind too" (then only after saving)', () async {
      await _offlineStore(modules: {'blind_cashup': true});
      expect(Modules.blindCount(isAdmin: true, saved: false), isFalse);
      await _offlineStore(modules: {'blind_cashup': true, 'blind_cashup_admins': true});
      expect(Modules.blindCount(isAdmin: true, saved: false), isTrue);
      expect(Modules.blindCount(isAdmin: true, saved: true), isFalse);
    });
  });

  group('Kitchen or not, per item', () {
    setUp(() async {
      await _offlineStore(modules: {'kitchen_items': true});
      await LocalStore.setRows('products', [
        {'id': 'cola', 'name': 'Cola', 'send_to_kitchen': false},
        {'id': 'burger', 'name': 'Burger', 'send_to_kitchen': true},
      ]);
      Modules.forgetKitchenList();
    });

    test('drinks stay off the kitchen, food goes', () {
      expect(Modules.forKitchen({'product_id': 'cola'}), isFalse);
      expect(Modules.forKitchen({'product_id': 'burger'}), isTrue);
      expect(Modules.forKitchen({'product_id': 'unknown'}), isTrue, reason: 'when unsure, send it');
    });

    test('adding a drink to a finished order does not send it back to the kitchen', () async {
      await LocalStore.insert('orders', {'id': 'o1', 'status': 'ready', 'total': 50, 'discount': 0});
      await OrderRepo.addItems('o1', [CartLine(productId: 'cola', name: 'Cola', price: 18)]);
      expect(LocalStore.row('orders', 'o1')!['status'], 'ready');
      await OrderRepo.addItems('o1', [CartLine(productId: 'burger', name: 'Burger', price: 55)]);
      expect(LocalStore.row('orders', 'o1')!['status'], 'in_progress');
    });
  });

  group('Loyalty stamp card', () {
    setUp(() async {
      await _offlineStore(modules: {
        'receipts_loyalty': true,
        'loyalty_needed': 10,
        'loyalty_min_spend': 50,
        'loyalty_reward': 50,
      });
    });

    test('cell numbers are written one way', () {
      expect(Loyalty.normalise('082 123 4567'), '27821234567');
      expect(Loyalty.normalise('+27 82 123 4567'), '27821234567');
      expect(Loyalty.normalise('0027821234567'), '27821234567');
      expect(Loyalty.valid('082 123'), isFalse);
      expect(Loyalty.valid('0821234567'), isTrue);
    });

    Future<void> paidOrder(String id, double total, {String? phone = '0821234567'}) async {
      await LocalStore.insert('orders', {'id': id, 'status': 'collected', 'total': total, 'customer_phone': phone});
      await LocalStore.insert('payments', {'id': 'p$id', 'order_id': id, 'method': 'cash', 'amount': total});
    }

    test('a paid order above the minimum earns one stamp, once', () async {
      await paidOrder('o1', 60);
      expect(await Loyalty.earnFor('o1'), 1);
      expect(await Loyalty.earnFor('o1'), isNull, reason: 'never twice for one order');
      final stamp = LocalStore.pending().map((e) => e.value).where((v) => v['table'] == 'loyalty_stamps').toList();
      expect(stamp.length, 1);
      expect((stamp.first['row'] as Map)['phone'], '27821234567');
      expect((stamp.first['row'] as Map)['id'], LocalStore.idFor('loyalty-earn:o1'),
          reason: 'the same id on any till, so the database keeps one');
    });

    test('no stamp below the minimum, unpaid, without a number, or with the module off', () async {
      await paidOrder('small', 30);
      expect(await Loyalty.earnFor('small'), isNull);
      await LocalStore.insert('orders', {'id': 'unpaid', 'status': 'new', 'total': 80, 'customer_phone': '0821234567'});
      expect(await Loyalty.earnFor('unpaid'), isNull);
      await paidOrder('nophone', 80, phone: null);
      expect(await Loyalty.earnFor('nophone'), isNull);
      await _offlineStore(modules: {'receipts_loyalty': false});
      await paidOrder('off', 80);
      expect(await Loyalty.earnFor('off'), isNull);
    });

    test('works offline: the balance comes from this till when the database cannot be reached', () async {
      await paidOrder('o1', 60);
      await Loyalty.earnFor('o1');
      final (stamps, live) = await Loyalty.balance('082 123 4567');
      expect(live, isFalse);
      expect(stamps, 1);
      expect(Loyalty.cached('0821234567'), 1);
    });

    test('using a reward takes the stamps off and can go below zero (used twice offline)', () async {
      await Loyalty.redeemFor('o9', '0821234567', 'Sam');
      expect(Loyalty.cached('0821234567'), -10);
    });
  });

  group('Staff clock-in', () {
    test('one open shift per person on this till', () async {
      await _offlineStore(modules: {'staff_hours': true});
      await StaffClock.clockIn('s1');
      await StaffClock.clockIn('s1');
      expect(LocalStore.rows('staff_shifts').where((s) => s['staff_id'] == 's1').length, 1);
      final open = StaffClock.openShift('s1')!;
      await StaffClock.clockOut(open);
      expect(StaffClock.openShift('s1'), isNull);
    });

    test('a clock-out made just before signing out is sent by the next person on the till', () async {
      // Made while "s1" was signed in: a clock-out (here a shift) and a sale.
      LocalStore.currentUser = () => 's1';
      await LocalStore.insert('staff_shifts', {'id': 'sh1', 'staff_id': 's1', 'clock_in': '2026-12-05T06:00:00Z'});
      await LocalStore.insert('orders', {'id': 'o1', 'total': 10});
      LocalStore.currentUser = null;
      final server = FakeServer();
      final r = await pushOutbox(server, userId: 's2');
      expect(server.inserts['staff_shifts']?.length, 1, reason: 'the shift is sent under s2');
      expect(server.inserts['orders'], isNull, reason: 'the sale still waits for s1 (or a manager)');
      expect(r.otherUser, 1);
    });
  });
}
