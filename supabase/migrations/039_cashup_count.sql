-- 039: cash-up keeps one row per day per drawer. Counting again replaces the figures on that row
-- (the audit log keeps the earlier count), instead of adding a new row every time.
-- Also stores the notes-and-coins count (small jsonb: {"200": 3, "50": 4, ...}) and the card machine
-- settlement total typed in at cash-up, so the card check is saved with the cash check.
alter table public.cash_ups add column if not exists denominations jsonb;
alter table public.cash_ups add column if not exists card_machine_total numeric(12,2);
alter table public.cash_ups add column if not exists recounts integer not null default 0;
alter table public.cash_ups add column if not exists updated_at timestamptz;
create index if not exists cash_ups_day_idx on public.cash_ups (business_date, staff_id);

drop function if exists public.save_cash_up(date, numeric, numeric, text, uuid);

create or replace function public.save_cash_up(p_date date, p_float numeric, p_counted numeric, p_notes text,
    p_staff uuid default null, p_denominations jsonb default null, p_card_machine numeric default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare s jsonb; v_exp numeric; v_in numeric; v_id uuid; v_den jsonb;
begin
  if coalesce((select public.my_role())::text, '') not in ('admin','supervisor') then
    raise exception 'Cash-up is for supervisor and admin only';
  end if;
  if p_counted is null or p_counted < 0 then raise exception 'Enter the cash counted'; end if;
  if coalesce(p_float, 0) < 0 then raise exception 'The opening float cannot be less than R0'; end if;
  if p_card_machine is not null and p_card_machine < 0 then raise exception 'The card machine total cannot be less than R0'; end if;
  -- only whole, positive counts of South African notes and coins are kept
  if p_denominations is not null and jsonb_typeof(p_denominations) = 'object' then
    select jsonb_object_agg(key, floor((value #>> '{}')::numeric)::int) into v_den
    from jsonb_each(p_denominations)
    where key in ('200','100','50','20','10','5','2','1','0.5','0.2','0.1')
      and jsonb_typeof(value) = 'number' and (value #>> '{}')::numeric >= 1 and (value #>> '{}')::numeric < 1000000;
  end if;
  s := public.cash_up_summary(p_date, p_staff);
  -- cash received from account customers goes into the drawer like any other cash in
  v_in := (s->>'cash_in')::numeric + (s->>'acct_cash')::numeric;
  v_exp := round(coalesce(p_float, 0) + (s->>'cash_sales')::numeric + (s->>'cash_tips')::numeric - (s->>'cash_refunds')::numeric
           - (s->>'cash_out')::numeric - (s->>'acct_cash_back')::numeric + v_in, 2);
  select id into v_id from public.cash_ups
   where business_date = p_date and staff_id is not distinct from p_staff
   order by created_at desc limit 1 for update;
  if v_id is null then
    insert into public.cash_ups(business_date, staff_id, opening_float, cash_sales, cash_refunds, expected_cash, counted_cash, variance,
        card_sales, card_refunds, card_slips, cash_tips, card_tips, cash_out, cash_in, notes, denominations, card_machine_total)
    values (p_date, p_staff, round(coalesce(p_float, 0), 2), (s->>'cash_sales')::numeric, (s->>'cash_refunds')::numeric, v_exp,
        round(p_counted, 2), round(p_counted - v_exp, 2), (s->>'card_sales')::numeric, (s->>'card_refunds')::numeric,
        (s->>'card_slips')::int, (s->>'cash_tips')::numeric, (s->>'card_tips')::numeric,
        (s->>'cash_out')::numeric + (s->>'acct_cash_back')::numeric, v_in, nullif(trim(coalesce(p_notes, '')), ''),
        v_den, round(p_card_machine, 2));
  else
    update public.cash_ups set
      opening_float = round(coalesce(p_float, 0), 2), cash_sales = (s->>'cash_sales')::numeric,
      cash_refunds = (s->>'cash_refunds')::numeric, expected_cash = v_exp, counted_cash = round(p_counted, 2),
      variance = round(p_counted - v_exp, 2), card_sales = (s->>'card_sales')::numeric,
      card_refunds = (s->>'card_refunds')::numeric, card_slips = (s->>'card_slips')::int,
      cash_tips = (s->>'cash_tips')::numeric, card_tips = (s->>'card_tips')::numeric,
      cash_out = (s->>'cash_out')::numeric + (s->>'acct_cash_back')::numeric, cash_in = v_in,
      notes = nullif(trim(coalesce(p_notes, '')), ''), denominations = v_den, card_machine_total = round(p_card_machine, 2),
      recounts = recounts + 1, updated_at = now()
    where id = v_id;
  end if;
end $$;

revoke all on function public.save_cash_up(date, numeric, numeric, text, uuid, jsonb, numeric) from public, anon;
grant execute on function public.save_cash_up(date, numeric, numeric, text, uuid, jsonb, numeric) to authenticated;
