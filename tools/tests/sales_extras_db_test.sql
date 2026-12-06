-- RestoPOS: database tests for sales extras (update 047). Run on a FRESH test database made from
-- tools/local_setup.sql, never on the shop's database. Last line: "SALES EXTRAS TESTS PASSED".
\set ON_ERROR_STOP 1
set client_min_messages = warning;

insert into auth.users (id, email, encrypted_password, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000c3', 'se-cashier@store.local', 'x', '{"full_name":"SE Cashier","username":"secashier"}')
  on conflict do nothing;
update public.staff_profiles set role = 'cashier' where id = '00000000-0000-0000-0000-0000000000c3';
insert into public.categories (id, name) values ('00000000-0000-0000-0000-0000000ec001', 'SE Drinks') on conflict do nothing;
insert into public.products (id, category_id, name, price) values ('00000000-0000-0000-0000-0000000eb001', '00000000-0000-0000-0000-0000000ec001', 'SE Beer', 40) on conflict do nothing;
insert into public.vouchers (id, code, amount, balance) values ('00000000-0000-0000-0000-0000000e7001', 'GV-TEST1', 200, 200);

select set_config('app.current_user_id', '00000000-0000-0000-0000-0000000000c3', false);
insert into public.orders (id, order_ref, order_type, subtotal, vat, total) values ('00000000-0000-0000-0000-0000000e0001', 'SE-1', 'take_away', 0, 0, 0);
-- happy hour price, a lower price without a rule, and a service charge line
insert into public.order_items (id, order_id, product_id, name, qty, unit_price, price_rule) values
  ('00000000-0000-0000-0000-0000000e1001', '00000000-0000-0000-0000-0000000e0001', '00000000-0000-0000-0000-0000000eb001', 'SE Beer', 1, 30, 'Happy hour');
insert into public.order_items (id, order_id, product_id, name, qty, unit_price) values
  ('00000000-0000-0000-0000-0000000e1002', '00000000-0000-0000-0000-0000000e0001', '00000000-0000-0000-0000-0000000eb001', 'SE Beer', 1, 20);
insert into public.order_items (id, order_id, product_id, name, qty, unit_price, kind) values
  ('00000000-0000-0000-0000-0000000e1003', '00000000-0000-0000-0000-0000000e0001', null, 'Service charge 10%', 1, 7, 'service_charge');
do $$ declare a numeric; b numeric; c int; begin
  select unit_price into a from public.order_items where id = '00000000-0000-0000-0000-0000000e1001';
  select unit_price into b from public.order_items where id = '00000000-0000-0000-0000-0000000e1002';
  select count(*) into c from public.order_items where id = '00000000-0000-0000-0000-0000000e1003';
  if a <> 30 then raise exception 'TEST 1 FAILED: happy hour price changed to %', a; end if;
  if b <> 40 then raise exception 'TEST 1 FAILED: a lower price without a rule was kept (%)', b; end if;
  if c <> 1 then raise exception 'TEST 1 FAILED: service charge line refused'; end if;
  raise warning 'ok 1 - happy hour kept, other lower price corrected, service charge allowed';
end $$;

-- a cashier still cannot sell something that is not on the menu
do $$ begin
  begin
    insert into public.order_items (order_id, product_id, name, qty, unit_price) values
      ('00000000-0000-0000-0000-0000000e0001', null, 'Free stuff', 1, 1);
    raise exception 'TEST 2 FAILED: a line without a menu item was allowed';
  exception when raise_exception then
    if sqlerrm like 'TEST 2%' then raise; end if;
  end;
  raise warning 'ok 2 - lines must be menu items (or a service charge / voucher)';
end $$;

-- gift voucher payment takes the balance down
insert into public.payments (id, order_id, method, amount, reference) values
  ('00000000-0000-0000-0000-0000000e9001', '00000000-0000-0000-0000-0000000e0001', 'voucher', 77, 'gv-test1');
do $$ declare b numeric; begin
  select balance into b from public.vouchers where code = 'GV-TEST1';
  if b <> 123 then raise exception 'TEST 3 FAILED: voucher balance % instead of 123', b; end if;
  raise warning 'ok 3 - voucher payment takes the balance down';
end $$;
select set_config('app.current_user_id', '', false);

select 'SALES EXTRAS TESTS PASSED';
