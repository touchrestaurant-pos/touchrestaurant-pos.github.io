-- RestoPOS: database tests for tables and bills (update 046). Run on a FRESH test database made
-- from tools/local_setup.sql, never on the shop's database. Last line: "FLOOR PLAN TESTS PASSED".
\set ON_ERROR_STOP 1
set client_min_messages = warning;

insert into auth.users (id, email, encrypted_password, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000000a2', 'fp-admin@store.local', 'x', '{"full_name":"FP Admin","username":"fpadmin"}'),
  ('00000000-0000-0000-0000-0000000000c2', 'fp-cashier@store.local', 'x', '{"full_name":"FP Cashier","username":"fpcashier"}')
  on conflict do nothing;
update public.staff_profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000000a2';
update public.staff_profiles set role = 'cashier', perms = coalesce(perms, '{}'::jsonb) || '{"can_cancel_unpaid": false}'::jsonb
  where id = '00000000-0000-0000-0000-0000000000c2';

insert into public.categories (id, name) values ('00000000-0000-0000-0000-0000000fc001', 'FP Burgers') on conflict do nothing;
insert into public.stock_items (id, name, category, unit, avg_cost) values ('00000000-0000-0000-0000-0000000f5001', 'FP Patty', 'Meat', 'pc', 10) on conflict do nothing;
insert into public.products (id, category_id, name, price) values ('00000000-0000-0000-0000-0000000fb001', '00000000-0000-0000-0000-0000000fc001', 'FP Burger', 50) on conflict do nothing;
insert into public.recipe_lines (product_id, stock_item_id, qty) values ('00000000-0000-0000-0000-0000000fb001', '00000000-0000-0000-0000-0000000f5001', 1);
insert into public.stock_movements (stock_item_id, qty_change, reason) values ('00000000-0000-0000-0000-0000000f5001', 100, 'adjustment');

select set_config('app.current_user_id', '00000000-0000-0000-0000-0000000000c2', false);
insert into public.orders (id, order_ref, order_type, table_no, subtotal, vat, total) values
  ('00000000-0000-0000-0000-0000000f0a01', 'FP-A', 'eat_in', '4', 130.43, 19.57, 150),
  ('00000000-0000-0000-0000-0000000f0b01', 'FP-B', 'eat_in', '5', 43.48, 6.52, 50),
  ('00000000-0000-0000-0000-0000000f0c01', 'FP-C', 'eat_in', '6', 43.48, 6.52, 50);
insert into public.order_items (id, order_id, product_id, name, qty, unit_price) values
  ('00000000-0000-0000-0000-0000000f1a01', '00000000-0000-0000-0000-0000000f0a01', '00000000-0000-0000-0000-0000000fb001', 'FP Burger', 3, 50),
  ('00000000-0000-0000-0000-0000000f1b01', '00000000-0000-0000-0000-0000000f0b01', '00000000-0000-0000-0000-0000000fb001', 'FP Burger', 1, 50),
  ('00000000-0000-0000-0000-0000000f1c01', '00000000-0000-0000-0000-0000000f0c01', '00000000-0000-0000-0000-0000000fb001', 'FP Burger', 1, 50);

-- 1. Split a line as a cashier: 1 of the 3 burgers to bill B. Stock stays at 100 - 5 = 95.
insert into public.order_items (id, order_id, product_id, name, qty, unit_price, moved_from) values
  ('00000000-0000-0000-0000-0000000f1a02', '00000000-0000-0000-0000-0000000f0b01', '00000000-0000-0000-0000-0000000fb001', 'FP Burger', 1, 50,
   '00000000-0000-0000-0000-0000000f1a01');
update public.order_items set qty = 2, split_out = 1 where id = '00000000-0000-0000-0000-0000000f1a01';
update public.orders set updated_at = now() where id in ('00000000-0000-0000-0000-0000000f0a01', '00000000-0000-0000-0000-0000000f0b01');
do $$ declare q int; s numeric; ta numeric; tb numeric; begin
  select qty into q from public.order_items where id = '00000000-0000-0000-0000-0000000f1a01';
  if q <> 2 then raise exception 'TEST 1 FAILED: split refused, qty %', q; end if;
  select qty_on_hand into s from public.stock_items where id = '00000000-0000-0000-0000-0000000f5001';
  if s <> 95 then raise exception 'TEST 1 FAILED: stock % instead of 95', s; end if;
  select total into ta from public.orders where id = '00000000-0000-0000-0000-0000000f0a01';
  select total into tb from public.orders where id = '00000000-0000-0000-0000-0000000f0b01';
  if ta <> 100 or tb <> 100 then raise exception 'TEST 1 FAILED: totals % and % instead of 100 and 100', ta, tb; end if;
  raise warning 'ok 1 - a line split between bills, stock and totals right';
end $$;

-- 2. A cashier cannot just lower a quantity.
update public.order_items set qty = 1 where id = '00000000-0000-0000-0000-0000000f1a01';
do $$ declare q int; begin
  select qty into q from public.order_items where id = '00000000-0000-0000-0000-0000000f1a01';
  if q <> 2 then raise exception 'TEST 2 FAILED: a cashier lowered a quantity to %', q; end if;
  raise warning 'ok 2 - quantity cannot be lowered without a split';
end $$;

-- 3. Move a whole line to another bill; totals follow.
update public.order_items set order_id = '00000000-0000-0000-0000-0000000f0a01' where id = '00000000-0000-0000-0000-0000000f1c01';
do $$ declare ta numeric; tc numeric; begin
  select total into ta from public.orders where id = '00000000-0000-0000-0000-0000000f0a01';
  select total into tc from public.orders where id = '00000000-0000-0000-0000-0000000f0c01';
  if ta <> 150 or tc <> 0 then raise exception 'TEST 3 FAILED: totals % and % instead of 150 and 0', ta, tc; end if;
  raise warning 'ok 3 - line moved, both totals right';
end $$;

-- 4. Combine: the emptied bill C is closed as merged even though this cashier may not cancel orders.
update public.orders set status = 'void', merged_into = '00000000-0000-0000-0000-0000000f0a01', void_reason = 'Combined'
  where id = '00000000-0000-0000-0000-0000000f0c01';
do $$ declare st text; begin
  select status::text into st from public.orders where id = '00000000-0000-0000-0000-0000000f0c01';
  if st <> 'void' then raise exception 'TEST 4 FAILED: merged bill not closed (%)', st; end if;
  raise warning 'ok 4 - empty bill closed as merged';
end $$;

-- 5. ... but a bill with items on it cannot be "merged" to get round the cancel rule.
do $$ begin
  begin
    update public.orders set status = 'void', merged_into = '00000000-0000-0000-0000-0000000f0a01'
      where id = '00000000-0000-0000-0000-0000000f0b01';
    raise exception 'TEST 5 FAILED: a bill with items was cancelled by merging';
  exception when raise_exception then
    if sqlerrm like 'TEST 5%' then raise; end if;
  end;
  raise warning 'ok 5 - a bill with items cannot be merged away';
end $$;

-- 6. Nothing moves off a bill that has part of its payment.
insert into public.payments (order_id, method, amount) values ('00000000-0000-0000-0000-0000000f0b01', 'cash', 20);
update public.order_items set order_id = '00000000-0000-0000-0000-0000000f0a01' where id = '00000000-0000-0000-0000-0000000f1b01';
do $$ declare o uuid; begin
  select order_id into o from public.order_items where id = '00000000-0000-0000-0000-0000000f1b01';
  if o <> '00000000-0000-0000-0000-0000000f0b01' then raise exception 'TEST 6 FAILED: an item left a part-paid bill'; end if;
  raise warning 'ok 6 - items stay on a part-paid bill';
end $$;

-- 7. Reports leave merged bills out.
select set_config('app.current_user_id', '00000000-0000-0000-0000-0000000000a2', false);
do $$ declare r jsonb; begin
  r := public.admin_report(now() - interval '1 day', now() + interval '1 day');
  if exists (select 1 from jsonb_array_elements(r->'voids') v where v->>'ref' = 'FP-C') then
    raise exception 'TEST 7 FAILED: merged bill listed as cancelled: %', r->'voids';
  end if;
  raise warning 'ok 7 - merged bills are not in the report';
end $$;
select set_config('app.current_user_id', '', false);

select 'FLOOR PLAN TESTS PASSED';
