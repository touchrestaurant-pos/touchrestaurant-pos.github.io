-- 046: floor plan and table management. Additive and safe to run again.
--  * floor_tables: the tables drawn on the floor plan (Settings > Floor plan).
--  * orders: number of guests, the waiter serving the table, when the bill was printed, and the
--    order a bill was merged into (combining tables).
--  * order_items: moving an item to another bill, and splitting a line (2 of 3 burgers) between bills.

create table if not exists public.floor_tables (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) > 0),
  area text not null default 'Main',
  seats integer not null default 4 check (seats between 0 and 99),
  shape text not null default 'square' check (shape in ('square', 'round', 'rect', 'bar')),
  x numeric not null default 0,
  y numeric not null default 0,
  w numeric not null default 90,
  h numeric not null default 90,
  waiter_id uuid references public.staff_profiles(id) on delete set null,
  active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists floor_tables_name_idx on public.floor_tables (lower(trim(name))) where active;
drop trigger if exists trg_touch on public.floor_tables;
create trigger trg_touch before update on public.floor_tables for each row execute function public.touch_updated_at();

alter table public.orders add column if not exists guests integer check (guests is null or guests between 0 and 999);
alter table public.orders add column if not exists waiter_id uuid references public.staff_profiles(id) on delete set null;
alter table public.orders add column if not exists bill_printed_at timestamptz;
alter table public.orders add column if not exists merged_into uuid references public.orders(id) on delete set null;
alter table public.order_items add column if not exists moved_from uuid;
alter table public.order_items add column if not exists split_out integer not null default 0;

-- Moving an item to another bill: never onto or off a paid or cancelled bill, and never off a bill
-- that already has part of its payment (the payment would no longer match).
create or replace function public.guard_item_move() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_old record; v_new record; v_paid numeric;
begin
  if new.order_id is not distinct from old.order_id then return new; end if;
  select paid, status::text as status into v_old from public.orders where id = old.order_id;
  select paid, status::text as status into v_new from public.orders where id = new.order_id;
  select coalesce(sum(amount), 0) into v_paid from public.payments where order_id = old.order_id;
  if coalesce(v_old.paid, false) or coalesce(v_new.paid, false) or coalesce(v_new.status, 'void') = 'void'
     or coalesce(v_old.status, '') = 'void' or v_paid > 0 then
    insert into public.audit_log(table_name, row_id, action, changes)
      values ('order_items', new.id::text, 'blocked_change', jsonb_build_object('what', 'item moved', 'item', old.name,
        'from', old.order_id, 'to', new.order_id));
    new.order_id := old.order_id;
  end if;
  return new;
end $$;
drop trigger if exists trg_guard_item_move on public.order_items;
create trigger trg_guard_item_move before update of order_id on public.order_items
  for each row execute function public.guard_item_move();

-- After a move, both bills work out their totals again; a bill left with nothing on it shows 0.
create or replace function public.after_item_move() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.order_id is distinct from old.order_id then
    update public.orders set updated_at = now() where id = new.order_id;
    update public.orders set updated_at = now(),
        subtotal = case when exists (select 1 from public.order_items i where i.order_id = old.order_id and not i.voided) then subtotal else 0 end,
        vat = case when exists (select 1 from public.order_items i where i.order_id = old.order_id and not i.voided) then vat else 0 end,
        total = case when exists (select 1 from public.order_items i where i.order_id = old.order_id and not i.voided) then total else 0 end
      where id = old.order_id;
  end if;
  return new;
end $$;
drop trigger if exists trg_after_item_move on public.order_items;
create trigger trg_after_item_move after update of order_id on public.order_items
  for each row execute function public.after_item_move();

-- Splitting a line: part of it goes to another bill as a new line (moved_from = this line, which
-- takes its own stock), and this line's quantity goes down by the same amount (split_out goes up),
-- so its stock is put back. A cashier may lower a quantity only this way.
do $$ declare d text; begin
  d := pg_get_functiondef('public.guard_order_item()'::regprocedure);
  if d not like '%split_out%' and d like '%if new.unit_price is distinct from old.unit_price or new.qty is distinct from old.qty%' then
    d := replace(d, 'if new.unit_price is distinct from old.unit_price or new.qty is distinct from old.qty',
      'if (new.qty < old.qty and new.qty >= 1 and new.split_out - old.split_out = old.qty - new.qty'
      || ' and new.unit_price = old.unit_price and new.vat_type is not distinct from old.vat_type'
      || ' and new.product_id is not distinct from old.product_id'
      || ' and (select coalesce(sum(m.qty), 0) from public.order_items m where m.moved_from = old.id) >= new.split_out) then'
      || ' null; elsif new.unit_price is distinct from old.unit_price or new.qty is distinct from old.qty');
    execute d;
  end if;
end $$;

create or replace function public.return_split_stock() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.qty < old.qty and new.split_out > old.split_out and new.product_id is not null and not new.voided then
    insert into public.stock_movements (stock_item_id, qty_change, reason, ref_id)
    select u.stock_item_id, u.qty, 'sale_void'::public.move_reason, new.id
      from public.item_usage(new.product_id, new.modifier_ids, old.qty - new.qty) u;
  end if;
  return new;
end $$;
drop trigger if exists trg_return_split_stock on public.order_items;
create trigger trg_return_split_stock after update of qty on public.order_items
  for each row execute function public.return_split_stock();

-- Combining bills: the emptied bill is closed as "merged into" the other one. Allowed for a cashier
-- who may not cancel orders, but only once nothing is left on it.
do $$ declare d text; begin
  d := pg_get_functiondef('public.guard_order()'::regprocedure);
  if d not like '%merged_into%' and d like '%if v_role = ''cashier'' and not old.paid and public.my_perm(''can_cancel_unpaid'') = ''false''::jsonb then%' then
    d := replace(d, 'if v_role = ''cashier'' and not old.paid and public.my_perm(''can_cancel_unpaid'') = ''false''::jsonb then',
      'if v_role = ''cashier'' and not old.paid and public.my_perm(''can_cancel_unpaid'') = ''false''::jsonb'
      || ' and (new.merged_into is null or exists (select 1 from public.order_items mi where mi.order_id = new.id and not mi.voided)) then');
    execute d;
  end if;
end $$;

-- Merged bills are not sales and not cancellations: reports leave them out.
do $$ declare d text; begin
  d := pg_get_functiondef('public.admin_report(timestamptz, timestamptz)'::regprocedure);
  if d not like '%merged_into is null%' and d like '%o as (select * from public.orders where created_at >= p_from and created_at < p_to)%' then
    d := replace(d, 'o as (select * from public.orders where created_at >= p_from and created_at < p_to)',
      'o as (select * from public.orders where created_at >= p_from and created_at < p_to and merged_into is null)');
    execute d;
  end if;
end $$;

alter table public.floor_tables enable row level security;
drop policy if exists floor_tables_select on public.floor_tables;
create policy floor_tables_select on public.floor_tables for select to authenticated using (true);
drop policy if exists floor_tables_insert on public.floor_tables;
create policy floor_tables_insert on public.floor_tables for insert to authenticated
  with check ((select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists floor_tables_update on public.floor_tables;
create policy floor_tables_update on public.floor_tables for update to authenticated
  using ((select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists floor_tables_delete on public.floor_tables;
create policy floor_tables_delete on public.floor_tables for delete to authenticated
  using ((select public.my_role())::text = 'admin');
grant select, insert, update, delete on public.floor_tables to authenticated;
