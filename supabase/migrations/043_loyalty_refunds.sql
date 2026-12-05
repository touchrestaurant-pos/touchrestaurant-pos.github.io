-- 043: loyalty stamps follow refunds, and managers can see cards that went below zero.
-- Additive and safe to run again.

-- Why a correction was made ('void', 'refund', 'fix'), so it is never made twice.
alter table public.loyalty_stamps add column if not exists note text;

-- A voided order gives back the reward it used and takes back the stamp it earned (as in 042,
-- now marked 'void').
create or replace function public.loyalty_reverse_on_void() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.loyalty_stamps(phone, customer_name, order_id, stamps, kind, note)
    select phone, max(customer_name), new.id, -sum(stamps)::int, 'adjust', 'void'
      from public.loyalty_stamps where order_id = new.id
     group by phone having sum(stamps) <> 0;
  return null;
end $$;

-- Refunds: the whole order refunded is treated like a void (stamp taken back, a reward used is
-- given back). A part refund that leaves less than the "spend for a stamp" takes the stamp back.
create or replace function public.loyalty_on_refund() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_total numeric; v_refunded numeric; v_kept numeric; v_min numeric;
begin
  if not exists (select 1 from public.loyalty_stamps where order_id = new.order_id) then
    return null;
  end if;
  select total into v_total from public.orders where id = new.order_id;
  select coalesce(sum(amount), 0) into v_refunded from public.refunds where order_id = new.order_id;
  v_kept := coalesce(v_total, 0) - v_refunded;
  select coalesce((modules->>'loyalty_min_spend')::numeric, 50) into v_min
    from public.company_settings where id = 1;
  if v_kept <= 0.01 then
    insert into public.loyalty_stamps(phone, customer_name, order_id, stamps, kind, note)
      select phone, max(customer_name), new.order_id, -sum(stamps)::int, 'adjust', 'refund'
        from public.loyalty_stamps where order_id = new.order_id
       group by phone having sum(stamps) <> 0;
  elsif v_kept + 0.01 < coalesce(v_min, 50) then
    insert into public.loyalty_stamps(phone, customer_name, order_id, stamps, kind, note)
      select e.phone, e.customer_name, new.order_id, -e.stamps, 'adjust', 'refund'
        from public.loyalty_stamps e
       where e.order_id = new.order_id and e.kind = 'earn'
         and not exists (select 1 from public.loyalty_stamps a
                          where a.order_id = new.order_id and a.kind = 'adjust'
                            and a.note in ('refund', 'void') and a.stamps < 0);
  end if;
  return null;
end $$;
drop trigger if exists trg_loyalty_refund on public.refunds;
create trigger trg_loyalty_refund after insert on public.refunds
  for each row execute function public.loyalty_on_refund();

-- Cards below zero: two tills without a connection both let the same customer use a reward.
-- The card simply stays below zero until enough stamps are earned again; managers see the list.
drop function if exists public.loyalty_below_zero();
create or replace function public.loyalty_below_zero()
returns table (phone text, customer_name text, stamps integer, last_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'supervisor') then
    raise exception 'Only a supervisor or admin can see this';
  end if;
  return query
    select l.phone, max(l.customer_name), sum(l.stamps)::int, max(l.created_at)
      from public.loyalty_stamps l
     group by l.phone
    having sum(l.stamps) < 0
     order by max(l.created_at) desc
     limit 200;
end $$;
revoke all on function public.loyalty_below_zero() from public, anon;
grant execute on function public.loyalty_below_zero() to authenticated;
