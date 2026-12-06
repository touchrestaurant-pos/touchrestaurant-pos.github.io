-- 047: sales extras. Additive and safe to run again. Each part is used only when its module is on.
--  * Owner's daily summary (one call, for the PC that sends it).
--  * Menu extras: allergens, barcodes, sold by weight, combos (meal deals), time-based prices
--    (happy hour), gift vouchers and a service charge line.
--  * Delivery apps: the channel an order came from, and its own prices.
--  * Full tax invoice: the buyer's name, address and VAT number on an order.
--  * Reservations.

alter type public.pay_method add value if not exists 'voucher';
alter type public.pay_method add value if not exists 'delivery_app';

-- ---------------------------------------------------------------- menu items and order lines
alter table public.products add column if not exists allergens text[] not null default '{}';
alter table public.products add column if not exists barcode text;
alter table public.products add column if not exists sold_by_weight boolean not null default false;
alter table public.products add column if not exists channel_prices jsonb not null default '{}'::jsonb;
create index if not exists products_barcode_idx on public.products (barcode) where barcode is not null;

alter table public.order_items add column if not exists parent_item uuid;     -- a combo's choices point to the combo line
alter table public.order_items add column if not exists price_rule text;      -- happy hour / delivery app price used
alter table public.order_items add column if not exists weight numeric(10,3); -- kg, for items sold by weight
alter table public.order_items add column if not exists kind text;            -- null, 'service_charge' or 'voucher'

alter table public.orders add column if not exists channel text;              -- null = in the store; uber_eats, mr_d, bolt_food, own
alter table public.orders add column if not exists buyer_name text;
alter table public.orders add column if not exists buyer_vat_no text;
alter table public.orders add column if not exists buyer_address text;

-- Combos: a combo item (e.g. "Burger meal") has groups of choices ("Choose a drink").
create table if not exists public.combo_groups (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  name text not null,
  min_choices integer not null default 1 check (min_choices >= 0),
  max_choices integer not null default 1 check (max_choices >= 1),
  sort_order integer not null default 0,
  updated_at timestamptz not null default now()
);
create table if not exists public.combo_options (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.combo_groups(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  extra_price numeric(10,2) not null default 0 check (extra_price >= 0),
  sort_order integer not null default 0,
  updated_at timestamptz not null default now()
);

-- Time-based prices: "Happy hour: drinks 20% off, Mon-Fri 16:00-18:00".
create table if not exists public.price_rules (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  active boolean not null default true,
  days integer[] not null default '{1,2,3,4,5,6,7}',   -- 1 = Monday ... 7 = Sunday
  start_time time not null default '00:00',
  end_time time not null default '23:59',
  kind text not null default 'percent' check (kind in ('percent', 'price')),
  value numeric(10,2) not null check (value >= 0),
  category_id uuid references public.categories(id) on delete cascade,
  product_id uuid references public.products(id) on delete cascade,
  sort_order integer not null default 0,
  updated_at timestamptz not null default now()
);

-- Gift vouchers: sold at the till, paid with like cash. The balance goes down with each use
-- (a use made offline on two tills at once can take it below zero; the Vouchers list shows those).
create table if not exists public.vouchers (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  amount numeric(10,2) not null check (amount > 0),
  balance numeric(10,2) not null,
  customer_name text,
  customer_phone text,
  expires_on date,
  sold_order uuid references public.orders(id) on delete set null,
  note text,
  active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.voucher_uses (
  id uuid primary key default gen_random_uuid(),
  voucher_id uuid not null references public.vouchers(id) on delete cascade,
  order_id uuid references public.orders(id) on delete set null,
  payment_id uuid,
  amount numeric(10,2) not null,
  created_at timestamptz not null default now()
);
create unique index if not exists voucher_uses_payment_idx on public.voucher_uses (payment_id) where payment_id is not null;

create or replace function public.voucher_on_payment() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if new.method::text = 'voucher' and coalesce(new.reference, '') <> '' then
    select id into v from public.vouchers where upper(code) = upper(trim(new.reference));
    if v is not null then
      insert into public.voucher_uses(voucher_id, order_id, payment_id, amount)
        values (v, new.order_id, new.id, new.amount) on conflict do nothing;
      update public.vouchers set balance = balance - new.amount, updated_at = now() where id = v;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_voucher_payment on public.payments;
create trigger trg_voucher_payment after insert on public.payments
  for each row execute function public.voucher_on_payment();

-- A refunded voucher payment goes back on the voucher.
create or replace function public.voucher_on_refund() returns trigger
language plpgsql security definer set search_path = '' as $$
declare u record;
begin
  if new.method::text = 'voucher' then
    select vu.voucher_id into u from public.voucher_uses vu where vu.order_id = new.order_id order by vu.created_at desc limit 1;
    if found then
      insert into public.voucher_uses(voucher_id, order_id, amount) values (u.voucher_id, new.order_id, -new.amount);
      update public.vouchers set balance = balance + new.amount, updated_at = now() where id = u.voucher_id;
    end if;
  end if;
  return new;
end $$;
do $$ begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'refunds' and column_name = 'method') then
    execute 'drop trigger if exists trg_voucher_refund on public.refunds';
    execute 'create trigger trg_voucher_refund after insert on public.refunds for each row execute function public.voucher_on_refund()';
  end if;
end $$;

-- Reservations.
create table if not exists public.reservations (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  guests integer not null default 2 check (guests between 1 and 999),
  at timestamptz not null,
  minutes integer not null default 90 check (minutes between 15 and 720),
  table_name text,
  notes text,
  status text not null default 'booked' check (status in ('booked', 'seated', 'cancelled', 'no_show')),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists reservations_at_idx on public.reservations (at);

do $$ declare t text; begin
  foreach t in array array['combo_groups','combo_options','price_rules','vouchers','reservations'] loop
    execute format('drop trigger if exists trg_touch on public.%I', t);
    execute format('create trigger trg_touch before update on public.%I for each row execute function public.touch_updated_at()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------- price checks on order lines
-- A combo's choices, a happy-hour or delivery-app price and an item sold by weight have their own
-- price, so the menu-price check records them instead of correcting them; a service charge or a
-- gift voucher line has no menu item.
do $$ declare d text; begin
  d := pg_get_functiondef('public.cost_item()'::regprocedure);
  if d not like '%price_rule%' then
    d := replace(d, 'if not v_mgr and new.unit_price < v_expected and v_changed <= coalesce(v_sold, now()) then',
      'if not v_mgr and new.unit_price < v_expected and v_changed <= coalesce(v_sold, now())'
      || ' and new.price_rule is null and new.parent_item is null and new.weight is null then');
    d := replace(d, 'if not v_mgr then raise exception ''Only menu items can be sold.',
      'if not v_mgr and coalesce(new.kind, '''') not in (''service_charge'', ''voucher'') then raise exception ''Only menu items can be sold.');
    execute d;
  end if;
end $$;

-- ---------------------------------------------------------------- owner's daily summary
create or replace function public.owner_summary(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare tz text := public.app_tz();
        v_from timestamptz := p_date::timestamp at time zone tz;
        v_to timestamptz := (p_date + 1)::timestamp at time zone tz;
        r jsonb;
begin
  if not coalesce((select (modules->>'owner_summary')::boolean from public.company_settings where id = 1), false) then
    raise exception 'The owner summary is switched off';
  end if;
  with o as (select * from public.orders where created_at >= v_from and created_at < v_to and merged_into is null),
       sold as (select * from o where status <> 'void' and paid),
       pay as (select p.* from public.payments p join sold s on s.id = p.order_id),
       items as (select i.* from public.order_items i join sold s on s.id = i.order_id where not i.voided)
  select jsonb_build_object(
    'date', p_date,
    'orders', (select count(*) from sold),
    'sales', coalesce((select round(sum(total), 2) from sold), 0),
    'vat', coalesce((select round(sum(vat), 2) from sold), 0),
    'avg', coalesce((select round(avg(total), 2) from sold), 0),
    'guests', coalesce((select sum(guests) from sold), 0),
    'discounts', coalesce((select round(sum(discount), 2) from sold), 0),
    'tips', coalesce((select round(sum(tip), 2) from pay), 0),
    'payments', (select coalesce(jsonb_object_agg(method, t), '{}'::jsonb) from (select method::text as method, round(sum(amount), 2) t from pay group by 1) x),
    'voids', (select jsonb_build_object('count', count(*), 'total', coalesce(round(sum(total), 2), 0)) from o where status = 'void'),
    'unpaid', (select jsonb_build_object('count', count(*), 'total', coalesce(round(sum(total), 2), 0)) from o where status <> 'void' and not paid),
    'refunds', coalesce((select round(sum(amount), 2) from public.refunds where created_at >= v_from and created_at < v_to), 0),
    'channels', (select coalesce(jsonb_object_agg(coalesce(channel, 'store'), t), '{}'::jsonb) from (select channel, round(sum(total), 2) t from sold group by 1) c),
    'top', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'qty', q, 'total', t) order by t desc), '[]'::jsonb)
              from (select name, sum(qty) q, round(sum(qty * unit_price), 2) t from items group by name order by 3 desc limit 5) tp),
    'cash_ups', (select coalesce(jsonb_agg(jsonb_build_object('staff', coalesce(s.full_name, 'Whole day'), 'expected', c.expected_cash,
                   'counted', c.counted_cash, 'variance', c.variance)), '[]'::jsonb)
                 from public.cash_ups c left join public.staff_profiles s on s.id = c.staff_id where c.business_date = p_date),
    'low_stock', (select count(*) from public.stock_items where active and min_level > 0 and qty_on_hand <= min_level),
    'closed', exists (select 1 from public.day_closes where business_date = p_date)
  ) into r;
  return r;
end $$;
revoke all on function public.owner_summary(date) from public, anon;
grant execute on function public.owner_summary(date) to authenticated;

-- ---------------------------------------------------------------- access (cloud database)
alter table public.combo_groups enable row level security;
alter table public.combo_options enable row level security;
alter table public.price_rules enable row level security;
alter table public.vouchers enable row level security;
alter table public.voucher_uses enable row level security;
alter table public.reservations enable row level security;

do $$ declare t text; begin
  foreach t in array array['combo_groups','combo_options','price_rules'] loop
    execute format('drop policy if exists %I on public.%I', t || '_select', t);
    execute format('create policy %I on public.%I for select to authenticated using (true)', t || '_select', t);
    execute format('drop policy if exists %I on public.%I', t || '_write', t);
    execute format('create policy %I on public.%I for all to authenticated using ((select public.my_role())::text = ''admin'') with check ((select public.my_role())::text = ''admin'')', t || '_write', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);
  end loop;
end $$;

drop policy if exists vouchers_select on public.vouchers;
create policy vouchers_select on public.vouchers for select to authenticated using (true);
drop policy if exists vouchers_insert on public.vouchers;
create policy vouchers_insert on public.vouchers for insert to authenticated with check (true);
drop policy if exists vouchers_update on public.vouchers;
create policy vouchers_update on public.vouchers for update to authenticated
  using ((select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists voucher_uses_select on public.voucher_uses;
create policy voucher_uses_select on public.voucher_uses for select to authenticated
  using ((select public.my_role())::text in ('admin', 'supervisor'));
grant select, insert, update on public.vouchers to authenticated;
grant select on public.voucher_uses to authenticated;

drop policy if exists reservations_select on public.reservations;
create policy reservations_select on public.reservations for select to authenticated using (true);
drop policy if exists reservations_insert on public.reservations;
create policy reservations_insert on public.reservations for insert to authenticated with check (true);
drop policy if exists reservations_update on public.reservations;
create policy reservations_update on public.reservations for update to authenticated using (true);
drop policy if exists reservations_delete on public.reservations;
create policy reservations_delete on public.reservations for delete to authenticated
  using ((select public.my_role())::text in ('admin', 'supervisor'));
grant select, insert, update, delete on public.reservations to authenticated;
