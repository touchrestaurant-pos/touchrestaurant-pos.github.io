-- RestoPOS: database tests for the optional modules (updates 041-044).
-- Run on a FRESH, EMPTY test database made from tools/local_setup.sql (Run-Tests does this),
-- never on the shop's database. Each test raises an error when something is wrong; the last
-- line printed is "ALL DATABASE TESTS PASSED".
\set ON_ERROR_STOP 1
set client_min_messages = warning;

-- Test data: one admin, one cashier, the loyalty module on.
insert into auth.users (id, email, encrypted_password, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000a1', 'test-admin@store.local', 'x', '{"full_name":"Test Admin","username":"tadmin"}'),
  ('00000000-0000-0000-0000-0000000000c1', 'test-cashier@store.local', 'x', '{"full_name":"Test Cashier","username":"tcashier"}');
update public.staff_profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000000a1';
update public.staff_profiles set role = 'cashier' where id = '00000000-0000-0000-0000-0000000000c1';
update public.company_settings set modules = '{"receipts_loyalty": true, "loyalty_reward": 50, "loyalty_min_spend": 50}' where id = 1;

-- 1. Module switches: a change names what it changed; the rest stays as the database has it.
do $$ declare m jsonb; begin
  update public.company_settings set modules = modules || '{"a": true, "b": true}'::jsonb where id = 1;
  update public.company_settings set modules = '{"a": false, "b": true, "_changed": ["a"]}' where id = 1;
  update public.company_settings set modules = '{"a": true, "b": false, "_changed": ["b"]}' where id = 1;
  select modules into m from public.company_settings where id = 1;
  if m->>'a' <> 'false' or m->>'b' <> 'false' then raise exception 'TEST 1 FAILED: switches merged wrongly: %', m; end if;
  if m ? '_changed' then raise exception 'TEST 1 FAILED: "_changed" was stored'; end if;
  if m->>'receipts_loyalty' <> 'true' then raise exception 'TEST 1 FAILED: another switch was lost: %', m; end if;
  raise warning 'ok 1 - module switches merge';
end $$;

-- 2. Loyalty reward is not cut back by the cashier discount limit; other discounts still are.
select set_config('app.current_user_id', '00000000-0000-0000-0000-0000000000c1', false);
insert into public.orders(id, order_ref, order_type, subtotal, vat, total, discount, discount_reason)
  values ('00000000-0000-0000-0000-00000000f001', 'TEST-1', 'take_away', 87, 13, 100, 50, 'Loyalty reward');
insert into public.orders(id, order_ref, order_type, subtotal, vat, total, discount, discount_reason)
  values ('00000000-0000-0000-0000-00000000f002', 'TEST-2', 'take_away', 87, 13, 100, 50, 'Friend');
select set_config('app.current_user_id', '', false);
do $$ declare d1 numeric; d2 numeric; begin
  select discount into d1 from public.orders where order_ref = 'TEST-1';
  select discount into d2 from public.orders where order_ref = 'TEST-2';
  if d1 <> 50 then raise exception 'TEST 2 FAILED: reward cut back to %', d1; end if;
  if d2 >= 50 then raise exception 'TEST 2 FAILED: a normal cashier discount was not limited (%)', d2; end if;
  raise warning 'ok 2 - reward allowed, normal discount limited';
end $$;

-- 3. Stamps: balance, one earn per order, void gives everything back.
do $$ declare b int; begin
  insert into public.loyalty_stamps(phone, order_id, stamps, kind) values ('27820000001', '00000000-0000-0000-0000-00000000f001', 1, 'earn');
  insert into public.loyalty_stamps(phone, order_id, stamps, kind) values ('27820000001', '00000000-0000-0000-0000-00000000f001', -10, 'redeem');
  begin
    insert into public.loyalty_stamps(phone, order_id, stamps, kind) values ('27820000001', '00000000-0000-0000-0000-00000000f001', 1, 'earn');
    raise exception 'TEST 3 FAILED: a second stamp for one order was allowed';
  exception when unique_violation then null;
  end;
  b := public.loyalty_balance('27820000001');
  if b <> -9 then raise exception 'TEST 3 FAILED: balance % instead of -9', b; end if;
  update public.orders set status = 'void' where order_ref = 'TEST-1';
  b := public.loyalty_balance('27820000001');
  if b <> 0 then raise exception 'TEST 3 FAILED: after void the balance is % instead of 0', b; end if;
  raise warning 'ok 3 - stamps, one per order, void reverses';
end $$;

-- 4. Refunds: part refund keeps the stamp while the rest is above the minimum, then takes it back;
--    a full refund also gives back a reward used.
do $$ declare b int; begin
  insert into public.orders(id, order_ref, order_type, subtotal, vat, total, paid)
    values ('00000000-0000-0000-0000-00000000f003', 'TEST-3', 'take_away', 87, 13, 100, true),
           ('00000000-0000-0000-0000-00000000f004', 'TEST-4', 'take_away', 87, 13, 100, true);
  insert into public.loyalty_stamps(phone, order_id, stamps, kind) values ('27820000003', '00000000-0000-0000-0000-00000000f003', 1, 'earn');
  insert into public.loyalty_stamps(phone, order_id, stamps, kind) values ('27820000004', '00000000-0000-0000-0000-00000000f004', 1, 'earn');
  insert into public.loyalty_stamps(phone, order_id, stamps, kind) values ('27820000004', '00000000-0000-0000-0000-00000000f004', -10, 'redeem');
  insert into public.refunds(order_id, amount, method, reason) values ('00000000-0000-0000-0000-00000000f003', 30, 'cash', 'test');
  if public.loyalty_balance('27820000003') <> 1 then raise exception 'TEST 4 FAILED: stamp taken back too early'; end if;
  insert into public.refunds(order_id, amount, method, reason) values ('00000000-0000-0000-0000-00000000f003', 30, 'cash', 'test');
  if public.loyalty_balance('27820000003') <> 0 then raise exception 'TEST 4 FAILED: stamp not taken back below the minimum'; end if;
  insert into public.refunds(order_id, amount, method, reason) values ('00000000-0000-0000-0000-00000000f003', 40, 'cash', 'test');
  if public.loyalty_balance('27820000003') <> 0 then raise exception 'TEST 4 FAILED: stamp taken back twice'; end if;
  insert into public.refunds(order_id, amount, method, reason) values ('00000000-0000-0000-0000-00000000f004', 100, 'card_manual', 'test');
  b := public.loyalty_balance('27820000004');
  if b <> 0 then raise exception 'TEST 4 FAILED: full refund left the card at % instead of 0', b; end if;
  raise warning 'ok 4 - refunds take stamps back';
end $$;

-- 5. Cards below zero are listed for managers only.
insert into public.loyalty_stamps(phone, stamps, kind) values ('27820000009', -10, 'redeem');
select set_config('app.current_user_id', '00000000-0000-0000-0000-0000000000a1', false);
do $$ begin
  if not exists (select 1 from jsonb_array_elements(public.loyalty_below_zero()) e
                  where e->>'phone' = '27820000009' and (e->>'stamps')::int = -10) then
    raise exception 'TEST 5 FAILED: card below zero not listed';
  end if;
end $$;
select set_config('app.current_user_id', '00000000-0000-0000-0000-0000000000c1', false);
do $$ begin
  begin
    perform public.loyalty_below_zero();
    raise exception 'TEST 5 FAILED: a cashier could see the list';
  exception when raise_exception then
    if sqlerrm like 'TEST 5 FAILED%' then raise; end if;
  end;
  raise warning 'ok 5 - cards below zero, managers only';
end $$;
select set_config('app.current_user_id', '', false);

-- 6. Staff hours: a second clock-in ends the first shift; clocking out the ended shift ends the
--    open one instead; an offline shift that started earlier ends where the next one starts;
--    a clock-out before the clock-in (till clocks differ) is never refused.
do $$ declare s1 timestamptz; s2 timestamptz; begin
  insert into public.staff_shifts(id, staff_id, clock_in) values ('00000000-0000-0000-0000-0000000005a1', '00000000-0000-0000-0000-0000000000c1', '2026-01-10 08:00+02');
  insert into public.staff_shifts(id, staff_id, clock_in) values ('00000000-0000-0000-0000-0000000005a2', '00000000-0000-0000-0000-0000000000c1', '2026-01-10 08:05+02');
  select clock_out into s1 from public.staff_shifts where id = '00000000-0000-0000-0000-0000000005a1';
  if s1 <> '2026-01-10 08:05+02' then raise exception 'TEST 6 FAILED: first shift not ended at the second clock-in (%)', s1; end if;
  update public.staff_shifts set clock_out = '2026-01-10 17:00+02' where id = '00000000-0000-0000-0000-0000000005a1';
  select clock_out into s1 from public.staff_shifts where id = '00000000-0000-0000-0000-0000000005a1';
  select clock_out into s2 from public.staff_shifts where id = '00000000-0000-0000-0000-0000000005a2';
  if s1 <> '2026-01-10 08:05+02' or s2 <> '2026-01-10 17:00+02' then
    raise exception 'TEST 6 FAILED: hours counted twice (% / %)', s1, s2;
  end if;
  insert into public.staff_shifts(id, staff_id, clock_in) values ('00000000-0000-0000-0000-0000000005a3', '00000000-0000-0000-0000-0000000000c1', '2026-01-11 09:00+02');
  insert into public.staff_shifts(id, staff_id, clock_in) values ('00000000-0000-0000-0000-0000000005a4', '00000000-0000-0000-0000-0000000000c1', '2026-01-11 08:30+02');
  select clock_out into s1 from public.staff_shifts where id = '00000000-0000-0000-0000-0000000005a4';
  if s1 <> '2026-01-11 09:00+02' then raise exception 'TEST 6 FAILED: offline shift not ended (%)', s1; end if;
  update public.staff_shifts set clock_out = '2026-01-11 08:59+02' where id = '00000000-0000-0000-0000-0000000005a3';
  select clock_out into s1 from public.staff_shifts where id = '00000000-0000-0000-0000-0000000005a3';
  if s1 < '2026-01-11 09:00+02' then raise exception 'TEST 6 FAILED: clock-out before clock-in stored (%)', s1; end if;
  raise warning 'ok 6 - one open shift per person, clock drift';
end $$;

-- 7. Pay per hour lives in its own table (staff_profiles no longer has it).
do $$ begin
  if exists (select 1 from information_schema.columns where table_name = 'staff_profiles' and column_name = 'hourly_rate') then
    raise exception 'TEST 7 FAILED: staff_profiles still has hourly_rate';
  end if;
  insert into public.staff_pay(id, hourly_rate) values ('00000000-0000-0000-0000-0000000000c1', 30);
  if (select hourly_rate from public.staff_pay where id = '00000000-0000-0000-0000-0000000000c1') <> 30 then
    raise exception 'TEST 7 FAILED: pay rate not saved';
  end if;
  raise warning 'ok 7 - pay per hour in staff_pay';
end $$;

-- 8. Kitchen module column and card slip columns exist.
do $$ begin
  if not exists (select 1 from information_schema.columns where table_name = 'products' and column_name = 'send_to_kitchen') then
    raise exception 'TEST 8 FAILED: products.send_to_kitchen missing';
  end if;
  if not exists (select 1 from information_schema.columns where table_name = 'payments' and column_name = 'slip_no') then
    raise exception 'TEST 8 FAILED: payments.slip_no missing';
  end if;
  raise warning 'ok 8 - module columns present';
end $$;

select 'ALL DATABASE TESTS PASSED' as result;
