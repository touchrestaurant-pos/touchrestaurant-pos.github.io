-- 049: app updates through the store database. An admin loads the update file once (from a USB
-- stick or downloaded) and every till sees it and can install it - no internet needed in the
-- store. Also a summary of a day for head office uploads. Additive and safe to run again.
create table if not exists public.app_updates (
  id uuid primary key default gen_random_uuid(),
  version text not null,
  built text,
  notes text,
  size_bytes bigint not null default 0,
  sha256 text not null default '',
  chunks integer not null default 0,
  complete boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now()
);
create table if not exists public.app_update_chunks (
  update_id uuid not null references public.app_updates(id) on delete cascade,
  idx integer not null,
  data text not null,
  primary key (update_id, idx)
);

alter table public.app_updates enable row level security;
alter table public.app_update_chunks enable row level security;
drop policy if exists app_updates_select on public.app_updates;
create policy app_updates_select on public.app_updates for select to authenticated using (true);
drop policy if exists app_updates_write on public.app_updates;
create policy app_updates_write on public.app_updates for all to authenticated
  using ((select public.my_role())::text = 'admin') with check ((select public.my_role())::text = 'admin');
drop policy if exists app_update_chunks_select on public.app_update_chunks;
create policy app_update_chunks_select on public.app_update_chunks for select to authenticated using (true);
drop policy if exists app_update_chunks_write on public.app_update_chunks;
create policy app_update_chunks_write on public.app_update_chunks for all to authenticated
  using ((select public.my_role())::text = 'admin') with check ((select public.my_role())::text = 'admin');
grant select, insert, update, delete on public.app_updates, public.app_update_chunks to authenticated;

-- One day's figures (sales, payments, cash-ups, cancellations, top sellers). Used by the owner's
-- summary and by head office uploads; each checks its own module first.
create or replace function public.day_figures(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare tz text := public.app_tz();
        v_from timestamptz := p_date::timestamp at time zone tz;
        v_to timestamptz := (p_date + 1)::timestamp at time zone tz;
        r jsonb;
begin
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
revoke all on function public.day_figures(date) from public, anon, authenticated;

create or replace function public.owner_summary(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce((select (modules->>'owner_summary')::boolean from public.company_settings where id = 1), false) then
    raise exception 'The owner summary is switched off';
  end if;
  return public.day_figures(p_date);
end $$;
revoke all on function public.owner_summary(date) from public, anon;
grant execute on function public.owner_summary(date) to authenticated;

create or replace function public.store_day_summary(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce((select (modules->>'head_office')::boolean from public.company_settings where id = 1), false) then
    raise exception 'The head office module is switched off';
  end if;
  return public.day_figures(p_date);
end $$;
revoke all on function public.store_day_summary(date) from public, anon;
grant execute on function public.store_day_summary(date) to authenticated;
