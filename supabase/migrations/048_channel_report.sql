-- 048: sales per order channel (in the store, Uber Eats, Mr D, Bolt Food, own delivery) for the
-- Delivery apps module. Supervisors and admins only. Additive and safe to run again.
create or replace function public.channel_report(p_from timestamptz, p_to timestamptz) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r jsonb;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin', 'supervisor') then
    raise exception 'This report is for supervisor and admin only';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('channel', channel, 'orders', n, 'total', t) order by t desc), '[]'::jsonb) into r
    from (select channel, count(*) n, round(sum(total), 2) t
            from public.orders
           where created_at >= p_from and created_at < p_to and paid and status <> 'void' and merged_into is null
           group by channel) x;
  return r;
end $$;
revoke all on function public.channel_report(timestamptz, timestamptz) from public, anon;
grant execute on function public.channel_report(timestamptz, timestamptz) to authenticated;
