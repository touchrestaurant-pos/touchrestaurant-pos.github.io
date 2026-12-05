-- 041: optional modules (switched on and off under Settings > Modules).
-- Everything is additive; with every module off the app works exactly as before.

-- Which modules are on, and their settings, e.g. {"blind_cashup": true, "loyalty_stamps": 10}.
alter table public.company_settings add column if not exists modules jsonb not null default '{}'::jsonb;

-- Kitchen module: items such as drinks can be kept off the kitchen screen and kitchen slip.
alter table public.products add column if not exists send_to_kitchen boolean not null default true;

-- Staff hours module: pay per hour, used to work out wages from clock-in times.
alter table public.staff_profiles add column if not exists hourly_rate numeric(10,2);

create table if not exists public.staff_shifts (
  id uuid primary key default gen_random_uuid(),
  staff_id uuid not null references public.staff_profiles(id) on delete cascade,
  clock_in timestamptz not null default now(),
  clock_out timestamptz,
  note text,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (clock_out is null or clock_out >= clock_in)
);
create index if not exists staff_shifts_staff_idx on public.staff_shifts (staff_id, clock_in);
create index if not exists staff_shifts_open_idx on public.staff_shifts (clock_in) where clock_out is null;
drop trigger if exists trg_touch on public.staff_shifts;
create trigger trg_touch before update on public.staff_shifts for each row execute function public.touch_updated_at();

-- Loyalty module: one row per stamp earned (+1) or reward used (-N). Rows are only ever added,
-- so tills working offline can never overwrite each other; the balance is the sum.
create table if not exists public.loyalty_stamps (
  id uuid primary key default gen_random_uuid(),
  phone text not null,
  customer_name text,
  order_id uuid references public.orders(id) on delete set null,
  stamps integer not null check (stamps <> 0),
  kind text not null check (kind in ('earn', 'redeem', 'adjust')),
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists loyalty_stamps_phone_idx on public.loyalty_stamps (phone);
create unique index if not exists loyalty_one_earn_per_order on public.loyalty_stamps (order_id) where kind = 'earn';

alter table public.staff_shifts enable row level security;
alter table public.loyalty_stamps enable row level security;

-- Staff clock themselves in and out; managers can see and correct everyone's shifts.
drop policy if exists shifts_select on public.staff_shifts;
create policy shifts_select on public.staff_shifts for select to authenticated
  using (staff_id = auth.uid() or (select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists shifts_insert on public.staff_shifts;
create policy shifts_insert on public.staff_shifts for insert to authenticated
  with check (staff_id = auth.uid() or (select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists shifts_update on public.staff_shifts;
create policy shifts_update on public.staff_shifts for update to authenticated
  using (staff_id = auth.uid() or (select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists shifts_delete on public.staff_shifts;
create policy shifts_delete on public.staff_shifts for delete to authenticated
  using ((select public.my_role())::text = 'admin');

drop policy if exists loyalty_select on public.loyalty_stamps;
create policy loyalty_select on public.loyalty_stamps for select to authenticated using (true);
drop policy if exists loyalty_insert on public.loyalty_stamps;
create policy loyalty_insert on public.loyalty_stamps for insert to authenticated
  with check (kind <> 'adjust' or (select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists loyalty_delete on public.loyalty_stamps;
create policy loyalty_delete on public.loyalty_stamps for delete to authenticated
  using ((select public.my_role())::text = 'admin');

grant select, insert, update, delete on public.staff_shifts to authenticated;
grant select, insert, delete on public.loyalty_stamps to authenticated;
