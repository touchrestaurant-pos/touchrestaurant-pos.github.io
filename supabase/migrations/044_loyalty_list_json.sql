-- 044: the "cards below zero" list as one JSON value, so it works the same on a store database
-- (direct connection) and in the cloud. Safe to run again.
drop function if exists public.loyalty_below_zero();
create or replace function public.loyalty_below_zero() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'supervisor') then
    raise exception 'Only a supervisor or admin can see this';
  end if;
  select coalesce(jsonb_agg(x order by x.last_at desc), '[]'::jsonb) into v
    from (select l.phone, max(l.customer_name) as customer_name, sum(l.stamps)::int as stamps,
                 max(l.created_at) as last_at
            from public.loyalty_stamps l
           group by l.phone
          having sum(l.stamps) < 0
           order by max(l.created_at) desc
           limit 200) x;
  return v;
end $$;
revoke all on function public.loyalty_below_zero() from public, anon;
grant execute on function public.loyalty_below_zero() to authenticated;
