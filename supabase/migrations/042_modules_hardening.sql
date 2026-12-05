-- 042: fixes from the review of the optional modules. Additive and safe to run again.

-- 1. Loyalty module: a reward is a discount the business has already agreed to, so the cashier
--    discount limit does not cut it back (up to the reward value set under Settings > Modules).
create or replace function public.loyalty_reward_ok(p_reason text, p_discount numeric) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(p_reason, '') = 'Loyalty reward'
     and coalesce((c.modules->>'receipts_loyalty')::boolean, false)
     and coalesce((c.modules->>'loyalty_on')::boolean, true)
     and coalesce(p_discount, 0) <= coalesce((c.modules->>'loyalty_reward')::numeric, 50) + 0.01
    from public.company_settings c where c.id = 1
$$;
grant execute on function public.loyalty_reward_ok(text, numeric) to authenticated;

do $$ declare d text; begin
  d := pg_get_functiondef('public.guard_order()'::regprocedure);
  if d not like '%loyalty_reward_ok%' and d like '%if new.discount > 0 and not v_mgr then%' then
    d := replace(d, 'if new.discount > 0 and not v_mgr then',
      'if new.discount > 0 and not v_mgr and not coalesce(public.loyalty_reward_ok(new.discount_reason, new.discount), false) then');
    execute d;
  end if;
end $$;

-- 2. Module switches: a change only touches the switches it names, so two tills (or an old
--    copy on one till) never undo each other's changes.
create or replace function public.merge_modules() returns trigger language plpgsql as $$
declare v jsonb;
begin
  -- A change lists the switches it changed in "_changed": only those are taken, the rest stay
  -- as they are in the database (another till may have changed them meanwhile).
  if new.modules ? '_changed' then
    select coalesce(old.modules, '{}'::jsonb) || coalesce(jsonb_object_agg(k, new.modules -> k), '{}'::jsonb)
      into v
      from jsonb_array_elements_text(new.modules -> '_changed') as k
     where new.modules ? k and k <> '_changed';
    new.modules := v;
  end if;
  return new;
end $$;
drop trigger if exists trg_merge_modules on public.company_settings;
create trigger trg_merge_modules before update of modules on public.company_settings
  for each row execute function public.merge_modules();

-- 3. Staff hours: tills' clocks can differ a little, so a clock-out is never refused for being
--    before the clock-in; and one person never has two open shifts.
create or replace function public.shift_normalise() returns trigger
language plpgsql security definer set search_path = '' as $$
declare o record;
begin
  if new.clock_out is not null and new.clock_out < new.clock_in then
    new.clock_out := new.clock_in;
  end if;
  -- Clocking out a shift that was already ended because the person clocked in again elsewhere:
  -- end the open shift instead, so the hours are not counted twice.
  if tg_op = 'UPDATE' and new.clock_out is not null then
    select * into o from public.staff_shifts s
     where s.staff_id = new.staff_id and s.clock_out is null and s.id <> new.id
       and s.clock_in >= new.clock_in and s.clock_in < new.clock_out
     order by s.clock_in limit 1;
    if found then
      update public.staff_shifts set clock_out = greatest(new.clock_out, o.clock_in) where id = o.id;
      new.clock_out := greatest(o.clock_in, new.clock_in);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_shift_normalise on public.staff_shifts;
create trigger trg_shift_normalise before insert or update on public.staff_shifts
  for each row execute function public.shift_normalise();

create or replace function public.shift_one_open() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_next timestamptz;
begin
  if new.clock_out is null then
    -- The earlier open shift ends when this one starts.
    update public.staff_shifts s set clock_out = greatest(s.clock_in, new.clock_in)
     where s.staff_id = new.staff_id and s.clock_out is null and s.id <> new.id and s.clock_in <= new.clock_in;
    -- This shift was made offline and started before another open one: it ends where that one starts.
    select min(s.clock_in) into v_next from public.staff_shifts s
     where s.staff_id = new.staff_id and s.clock_out is null and s.id <> new.id and s.clock_in > new.clock_in;
    if v_next is not null then
      update public.staff_shifts set clock_out = v_next where id = new.id;
    end if;
  end if;
  return null;
end $$;
drop trigger if exists trg_shift_one_open on public.staff_shifts;
create trigger trg_shift_one_open after insert on public.staff_shifts
  for each row execute function public.shift_one_open();

-- Anyone signed in can see who is on shift and clock out an open shift (e.g. a clock-out made on
-- a till just before signing out, sent later under the next person's login).
drop policy if exists shifts_select on public.staff_shifts;
create policy shifts_select on public.staff_shifts for select to authenticated
  using (staff_id = auth.uid() or clock_out is null or (select public.my_role())::text in ('admin', 'supervisor'));
drop policy if exists shifts_update on public.staff_shifts;
create policy shifts_update on public.staff_shifts for update to authenticated
  using (staff_id = auth.uid() or clock_out is null or (select public.my_role())::text in ('admin', 'supervisor'))
  with check (staff_id = auth.uid() or clock_out is not null or (select public.my_role())::text in ('admin', 'supervisor'));

-- 4. Pay per hour is private: its own table that only admins can read.
create table if not exists public.staff_pay (
  id uuid primary key references public.staff_profiles(id) on delete cascade,
  hourly_rate numeric(10,2) check (hourly_rate is null or hourly_rate >= 0),
  updated_at timestamptz not null default now()
);
drop trigger if exists trg_touch on public.staff_pay;
create trigger trg_touch before update on public.staff_pay for each row execute function public.touch_updated_at();
do $$ begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'staff_profiles' and column_name = 'hourly_rate') then
    insert into public.staff_pay(id, hourly_rate)
      select id, hourly_rate from public.staff_profiles where hourly_rate is not null
      on conflict (id) do nothing;
    alter table public.staff_profiles drop column hourly_rate;
  end if;
end $$;
alter table public.staff_pay enable row level security;
drop policy if exists staff_pay_admin on public.staff_pay;
create policy staff_pay_admin on public.staff_pay for all to authenticated
  using ((select public.my_role())::text = 'admin') with check ((select public.my_role())::text = 'admin');
grant select, insert, update, delete on public.staff_pay to authenticated;

-- 5. Loyalty: customers' phone numbers are only listed for managers; the till asks for one
--    number's balance instead.
create or replace function public.loyalty_balance(p_phone text) returns integer
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(stamps), 0)::int from public.loyalty_stamps where phone = p_phone
$$;
grant execute on function public.loyalty_balance(text) to authenticated;
drop policy if exists loyalty_select on public.loyalty_stamps;
create policy loyalty_select on public.loyalty_stamps for select to authenticated
  using ((select public.my_role())::text in ('admin', 'supervisor'));

-- A voided order gives back the reward it used and takes back the stamp it earned.
create or replace function public.loyalty_reverse_on_void() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.loyalty_stamps(phone, customer_name, order_id, stamps, kind)
    select phone, max(customer_name), new.id, -sum(stamps)::int, 'adjust'
      from public.loyalty_stamps where order_id = new.id
     group by phone having sum(stamps) <> 0;
  return null;
end $$;
drop trigger if exists trg_loyalty_void on public.orders;
create trigger trg_loyalty_void after update of status on public.orders
  for each row when (new.status = 'void' and old.status is distinct from 'void')
  execute function public.loyalty_reverse_on_void();
