import '../platform/error_log.dart';
import 'pg_client.dart';

/// Brings an existing local store database up to date with what this version of
/// the app needs. Each step runs once per database and is recorded in
/// `public.app_schema_steps`, so stores installed with an older setup script get
/// new tables and columns automatically the first time the new app connects.
///
/// Only additive changes belong here (new tables, new columns with defaults), so a
/// step can never damage existing data. The cloud database gets the same changes
/// from the files in supabase/migrations.
class LocalSchema {
  LocalSchema._();

  static final Set<String> _done = {};

  static const _steps = <String, String>{
    '037_media_and_wallpapers': '''
      create table if not exists public.media (
        id uuid primary key default gen_random_uuid(),
        kind text not null check (kind in ('item_image', 'attachment', 'wallpaper')),
        owner_table text check (owner_table in ('products', 'stock_items')),
        owner_id uuid,
        file_name text not null default '',
        mime text not null default 'application/octet-stream',
        size_bytes integer not null default 0,
        data text not null,
        sort_order integer not null default 0,
        created_at timestamptz not null default now(),
        updated_at timestamptz not null default now()
      );
      create index if not exists media_owner_idx on public.media (owner_table, owner_id);
      create index if not exists media_kind_idx on public.media (kind);
      alter table public.media disable row level security;
      alter table public.company_settings add column if not exists show_item_images boolean not null default false;
      alter table public.company_settings add column if not exists wallpaper_seconds integer not null default 8;
    ''',
    // Data loaded into a store database carries its own credit-note, invoice, PO,
    // account and receipt numbers, but the counters that hand out the NEXT number
    // stayed at 1, so the first refund or new account clashed with an existing one
    // ("duplicate key ... refunds_credit_note_no_key"). Move every counter past the
    // highest number already used. Never moves a counter backwards.
    '038_sync_number_counters': '''
      select setval('public.credit_note_seq', m, true) from (select max(credit_note_no) m from public.refunds) t
        where m is not null and m > (select case when is_called then last_value else last_value - 1 end from public.credit_note_seq);
      select setval('public.invoice_seq', m, true) from (select max(invoice_no) m from public.orders) t
        where m is not null and m > (select case when is_called then last_value else last_value - 1 end from public.invoice_seq);
      select setval('public.po_seq', m, true) from (select max(nullif(regexp_replace(po_no, '[^0-9]', '', 'g'), '')::bigint) m from public.purchase_orders) t
        where m is not null and m > (select case when is_called then last_value else last_value - 1 end from public.po_seq);
      select setval('public.account_no_seq', m, true) from (select max(nullif(regexp_replace(account_no, '[^0-9]', '', 'g'), '')::bigint) m from public.customer_accounts) t
        where m is not null and m > (select case when is_called then last_value else last_value - 1 end from public.account_no_seq);
      select setval('public.account_receipt_seq', m, true) from (select max(receipt_no) m from public.account_transactions) t
        where m is not null and m > (select case when is_called then last_value else last_value - 1 end from public.account_receipt_seq)
    ''',
    // One cash-up row per day per drawer (a recount replaces it; the audit log keeps the old one),
    // plus the notes-and-coins count and the card machine total. Statements are split on ';;'
    // because the function body has semicolons of its own.
    '039_cashup_count': r'''
      alter table public.cash_ups add column if not exists denominations jsonb;
      ;;
      alter table public.cash_ups add column if not exists card_machine_total numeric(12,2);
      ;;
      alter table public.cash_ups add column if not exists recounts integer not null default 0;
      ;;
      alter table public.cash_ups add column if not exists updated_at timestamptz;
      ;;
      create index if not exists cash_ups_day_idx on public.cash_ups (business_date, staff_id);
      ;;
      drop function if exists public.save_cash_up(date, numeric, numeric, text, uuid);
      ;;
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
      ;;
      revoke all on function public.save_cash_up(date, numeric, numeric, text, uuid, jsonb, numeric) from public, anon;
      ;;
      grant execute on function public.save_cash_up(date, numeric, numeric, text, uuid, jsonb, numeric) to authenticated;
    ''',
    // A recount keeps the card machine total typed in earlier unless a new one is typed.
    // One statement (its body has semicolons), so it ends with ';;' to stop the ';' split.
    '040_cashup_keep_card_total': r'''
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
            notes = nullif(trim(coalesce(p_notes, '')), ''), denominations = v_den,
            card_machine_total = coalesce(round(p_card_machine, 2), card_machine_total),
            recounts = recounts + 1, updated_at = now()
          where id = v_id;
        end if;
      end $$;
      ;;
    ''',
    // Optional modules (Settings > Modules): module settings, kitchen-or-not per item, hourly rates,
    // clock-in shifts and loyalty stamps. Additive only.
    '041_optional_modules': '''
      alter table public.company_settings add column if not exists modules jsonb not null default '{}'::jsonb;
      alter table public.products add column if not exists send_to_kitchen boolean not null default true;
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
      alter table public.staff_shifts disable row level security;
      alter table public.loyalty_stamps disable row level security
    ''',
    '042_modules_hardening': r'''
      create or replace function public.loyalty_reward_ok(p_reason text, p_discount numeric) returns boolean
      language sql stable security definer set search_path = '' as $$
        select coalesce(p_reason, '') = 'Loyalty reward'
           and coalesce((c.modules->>'receipts_loyalty')::boolean, false)
           and coalesce((c.modules->>'loyalty_on')::boolean, true)
           and coalesce(p_discount, 0) <= coalesce((c.modules->>'loyalty_reward')::numeric, 50) + 0.01
          from public.company_settings c where c.id = 1
      $$;;
      grant execute on function public.loyalty_reward_ok(text, numeric) to authenticated;;
      do $$ declare d text; begin
        d := pg_get_functiondef('public.guard_order()'::regprocedure);
        if d not like '%loyalty_reward_ok%' and d like '%if new.discount > 0 and not v_mgr then%' then
          d := replace(d, 'if new.discount > 0 and not v_mgr then',
            'if new.discount > 0 and not v_mgr and not coalesce(public.loyalty_reward_ok(new.discount_reason, new.discount), false) then');
          execute d;
        end if;
      end $$;;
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
      end $$;;
      drop trigger if exists trg_merge_modules on public.company_settings;;
      create trigger trg_merge_modules before update of modules on public.company_settings
        for each row execute function public.merge_modules();;
      create or replace function public.shift_normalise() returns trigger
      language plpgsql security definer set search_path = '' as $$
      declare o record;
      begin
        if new.clock_out is not null and new.clock_out < new.clock_in then
          new.clock_out := new.clock_in;
        end if;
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
      end $$;;
      drop trigger if exists trg_shift_normalise on public.staff_shifts;;
      create trigger trg_shift_normalise before insert or update on public.staff_shifts
        for each row execute function public.shift_normalise();;
      create or replace function public.shift_one_open() returns trigger
      language plpgsql security definer set search_path = '' as $$
      declare v_next timestamptz;
      begin
        if new.clock_out is null then
          update public.staff_shifts s set clock_out = greatest(s.clock_in, new.clock_in)
           where s.staff_id = new.staff_id and s.clock_out is null and s.id <> new.id and s.clock_in <= new.clock_in;
          select min(s.clock_in) into v_next from public.staff_shifts s
           where s.staff_id = new.staff_id and s.clock_out is null and s.id <> new.id and s.clock_in > new.clock_in;
          if v_next is not null then
            update public.staff_shifts set clock_out = v_next where id = new.id;
          end if;
        end if;
        return null;
      end $$;;
      drop trigger if exists trg_shift_one_open on public.staff_shifts;;
      create trigger trg_shift_one_open after insert on public.staff_shifts
        for each row execute function public.shift_one_open();;
      drop policy if exists shifts_select on public.staff_shifts;;
      create policy shifts_select on public.staff_shifts for select to authenticated
        using (staff_id = auth.uid() or clock_out is null or (select public.my_role())::text in ('admin', 'supervisor'));;
      drop policy if exists shifts_update on public.staff_shifts;;
      create policy shifts_update on public.staff_shifts for update to authenticated
        using (staff_id = auth.uid() or clock_out is null or (select public.my_role())::text in ('admin', 'supervisor'))
        with check (staff_id = auth.uid() or clock_out is not null or (select public.my_role())::text in ('admin', 'supervisor'));;
      create table if not exists public.staff_pay (
        id uuid primary key references public.staff_profiles(id) on delete cascade,
        hourly_rate numeric(10,2) check (hourly_rate is null or hourly_rate >= 0),
        updated_at timestamptz not null default now()
      );;
      drop trigger if exists trg_touch on public.staff_pay;;
      create trigger trg_touch before update on public.staff_pay for each row execute function public.touch_updated_at();;
      do $$ begin
        if exists (select 1 from information_schema.columns
                   where table_schema = 'public' and table_name = 'staff_profiles' and column_name = 'hourly_rate') then
          insert into public.staff_pay(id, hourly_rate)
            select id, hourly_rate from public.staff_profiles where hourly_rate is not null
            on conflict (id) do nothing;
          alter table public.staff_profiles drop column hourly_rate;
        end if;
      end $$;;
      drop policy if exists staff_pay_admin on public.staff_pay;;
      create policy staff_pay_admin on public.staff_pay for all to authenticated
        using ((select public.my_role())::text = 'admin') with check ((select public.my_role())::text = 'admin');;
      grant select, insert, update, delete on public.staff_pay to authenticated;;
      create or replace function public.loyalty_balance(p_phone text) returns integer
      language sql stable security definer set search_path = '' as $$
        select coalesce(sum(stamps), 0)::int from public.loyalty_stamps where phone = p_phone
      $$;;
      grant execute on function public.loyalty_balance(text) to authenticated;;
      drop policy if exists loyalty_select on public.loyalty_stamps;;
      create policy loyalty_select on public.loyalty_stamps for select to authenticated
        using ((select public.my_role())::text in ('admin', 'supervisor'));;
      create or replace function public.loyalty_reverse_on_void() returns trigger
      language plpgsql security definer set search_path = '' as $$
      begin
        insert into public.loyalty_stamps(phone, customer_name, order_id, stamps, kind)
          select phone, max(customer_name), new.id, -sum(stamps)::int, 'adjust'
            from public.loyalty_stamps where order_id = new.id
           group by phone having sum(stamps) <> 0;
        return null;
      end $$;;
      drop trigger if exists trg_loyalty_void on public.orders;;
      create trigger trg_loyalty_void after update of status on public.orders
        for each row when (new.status = 'void' and old.status is distinct from 'void')
        execute function public.loyalty_reverse_on_void();;
      alter table public.staff_pay disable row level security;;
    ''',
    '043_loyalty_refunds': r'''
      alter table public.loyalty_stamps add column if not exists note text;;
      create or replace function public.loyalty_reverse_on_void() returns trigger
      language plpgsql security definer set search_path = '' as $$
      begin
        insert into public.loyalty_stamps(phone, customer_name, order_id, stamps, kind, note)
          select phone, max(customer_name), new.id, -sum(stamps)::int, 'adjust', 'void'
            from public.loyalty_stamps where order_id = new.id
           group by phone having sum(stamps) <> 0;
        return null;
      end $$;;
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
      end $$;;
      drop trigger if exists trg_loyalty_refund on public.refunds;;
      create trigger trg_loyalty_refund after insert on public.refunds
        for each row execute function public.loyalty_on_refund();;
      drop function if exists public.loyalty_below_zero();;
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
      end $$;;
      revoke all on function public.loyalty_below_zero() from public, anon;;
      grant execute on function public.loyalty_below_zero() to authenticated;;
    ''',
    '044_loyalty_list_json': r'''
      drop function if exists public.loyalty_below_zero();;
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
      end $$;;
      revoke all on function public.loyalty_below_zero() from public, anon;;
      grant execute on function public.loyalty_below_zero() to authenticated;;
    ''',
    '045_sell_ready': r'''
      alter table public.company_settings add column if not exists install_id uuid not null default gen_random_uuid();;
      alter table public.company_settings add column if not exists license_key text;;
      create table if not exists public.devices (
        id uuid primary key,
        code text not null default '',
        name text not null default '',
        app_version text not null default '',
        platform text not null default '',
        is_server boolean not null default false,
        first_seen timestamptz not null default now(),
        last_seen timestamptz not null default now(),
        last_user text,
        pending integer not null default 0,
        info jsonb not null default '{}'::jsonb,
        updated_at timestamptz not null default now()
      );;
      create index if not exists devices_last_seen_idx on public.devices (last_seen);;
      create or replace function public.device_seen(p_id uuid, p_code text, p_name text, p_version text, p_platform text,
          p_server boolean, p_user text, p_pending integer, p_info jsonb)
      returns jsonb language plpgsql security definer set search_path = '' as $$
      declare v_rank int; v_count int;
      begin
        insert into public.devices as d (id, code, name, app_version, platform, is_server, last_user, pending, info, last_seen)
        values (p_id, coalesce(p_code, ''), coalesce(p_name, ''), coalesce(p_version, ''), coalesce(p_platform, ''),
                coalesce(p_server, false), p_user, coalesce(p_pending, 0), coalesce(p_info, '{}'::jsonb), now())
        on conflict (id) do update set code = excluded.code, name = excluded.name, app_version = excluded.app_version,
           platform = excluded.platform, is_server = excluded.is_server, last_user = excluded.last_user,
           pending = excluded.pending, info = excluded.info, last_seen = now(), updated_at = now();
        select count(*) into v_count from public.devices where last_seen > now() - interval '30 days';
        select count(*) + 1 into v_rank from public.devices x, public.devices me
         where me.id = p_id and x.last_seen > now() - interval '30 days'
           and (x.first_seen < me.first_seen or (x.first_seen = me.first_seen and x.id < me.id));
        return jsonb_build_object('rank', v_rank, 'count', v_count);
      end $$;;
      revoke all on function public.device_seen(uuid, text, text, text, text, boolean, text, integer, jsonb) from public, anon;;
      grant execute on function public.device_seen(uuid, text, text, text, text, boolean, text, integer, jsonb) to authenticated;;
      alter table public.devices enable row level security;;
      drop policy if exists devices_select on public.devices;;
      create policy devices_select on public.devices for select to authenticated using (true);;
      drop policy if exists devices_delete on public.devices;;
      create policy devices_delete on public.devices for delete to authenticated
        using ((select public.my_role())::text = 'admin');;
      grant select, delete on public.devices to authenticated;;
    ''',
    '046_floor_plan': r'''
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
      );;
      create unique index if not exists floor_tables_name_idx on public.floor_tables (lower(trim(name))) where active;;
      drop trigger if exists trg_touch on public.floor_tables;;
      create trigger trg_touch before update on public.floor_tables for each row execute function public.touch_updated_at();;
      alter table public.orders add column if not exists guests integer check (guests is null or guests between 0 and 999);;
      alter table public.orders add column if not exists waiter_id uuid references public.staff_profiles(id) on delete set null;;
      alter table public.orders add column if not exists bill_printed_at timestamptz;;
      alter table public.orders add column if not exists merged_into uuid references public.orders(id) on delete set null;;
      alter table public.order_items add column if not exists moved_from uuid;;
      alter table public.order_items add column if not exists split_out integer not null default 0;;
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
      end $$;;
      drop trigger if exists trg_guard_item_move on public.order_items;;
      create trigger trg_guard_item_move before update of order_id on public.order_items
        for each row execute function public.guard_item_move();;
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
      end $$;;
      drop trigger if exists trg_after_item_move on public.order_items;;
      create trigger trg_after_item_move after update of order_id on public.order_items
        for each row execute function public.after_item_move();;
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
      end $$;;
      create or replace function public.return_split_stock() returns trigger
      language plpgsql security definer set search_path = '' as $$
      begin
        if new.qty < old.qty and new.split_out > old.split_out and new.product_id is not null and not new.voided then
          insert into public.stock_movements (stock_item_id, qty_change, reason, ref_id)
          select u.stock_item_id, u.qty, 'sale_void'::public.move_reason, new.id
            from public.item_usage(new.product_id, new.modifier_ids, old.qty - new.qty) u;
        end if;
        return new;
      end $$;;
      drop trigger if exists trg_return_split_stock on public.order_items;;
      create trigger trg_return_split_stock after update of qty on public.order_items
        for each row execute function public.return_split_stock();;
      do $$ declare d text; begin
        d := pg_get_functiondef('public.guard_order()'::regprocedure);
        if d not like '%merged_into%' and d like '%if v_role = ''cashier'' and not old.paid and public.my_perm(''can_cancel_unpaid'') = ''false''::jsonb then%' then
          d := replace(d, 'if v_role = ''cashier'' and not old.paid and public.my_perm(''can_cancel_unpaid'') = ''false''::jsonb then',
            'if v_role = ''cashier'' and not old.paid and public.my_perm(''can_cancel_unpaid'') = ''false''::jsonb'
            || ' and (new.merged_into is null or exists (select 1 from public.order_items mi where mi.order_id = new.id and not mi.voided)) then');
          execute d;
        end if;
      end $$;;
      do $$ declare d text; begin
        d := pg_get_functiondef('public.admin_report(timestamptz, timestamptz)'::regprocedure);
        if d not like '%merged_into is null%' and d like '%o as (select * from public.orders where created_at >= p_from and created_at < p_to)%' then
          d := replace(d, 'o as (select * from public.orders where created_at >= p_from and created_at < p_to)',
            'o as (select * from public.orders where created_at >= p_from and created_at < p_to and merged_into is null)');
          execute d;
        end if;
      end $$;;
      alter table public.floor_tables enable row level security;;
      drop policy if exists floor_tables_select on public.floor_tables;;
      create policy floor_tables_select on public.floor_tables for select to authenticated using (true);;
      drop policy if exists floor_tables_insert on public.floor_tables;;
      create policy floor_tables_insert on public.floor_tables for insert to authenticated
        with check ((select public.my_role())::text in ('admin', 'supervisor'));;
      drop policy if exists floor_tables_update on public.floor_tables;;
      create policy floor_tables_update on public.floor_tables for update to authenticated
        using ((select public.my_role())::text in ('admin', 'supervisor'));;
      drop policy if exists floor_tables_delete on public.floor_tables;;
      create policy floor_tables_delete on public.floor_tables for delete to authenticated
        using ((select public.my_role())::text = 'admin');;
      grant select, insert, update, delete on public.floor_tables to authenticated;;
    ''',
    '047_sales_extras': r"""
      alter type public.pay_method add value if not exists 'voucher';;
      alter type public.pay_method add value if not exists 'delivery_app';;
      alter table public.products add column if not exists allergens text[] not null default '{}';;
      alter table public.products add column if not exists barcode text;;
      alter table public.products add column if not exists sold_by_weight boolean not null default false;;
      alter table public.products add column if not exists channel_prices jsonb not null default '{}'::jsonb;;
      create index if not exists products_barcode_idx on public.products (barcode) where barcode is not null;;
      alter table public.order_items add column if not exists parent_item uuid;;
      alter table public.order_items add column if not exists price_rule text;;
      alter table public.order_items add column if not exists weight numeric(10,3);;
      alter table public.order_items add column if not exists kind text;;
      alter table public.orders add column if not exists channel text;;
      alter table public.orders add column if not exists buyer_name text;;
      alter table public.orders add column if not exists buyer_vat_no text;;
      alter table public.orders add column if not exists buyer_address text;;
      create table if not exists public.combo_groups (
        id uuid primary key default gen_random_uuid(),
        product_id uuid not null references public.products(id) on delete cascade,
        name text not null,
        min_choices integer not null default 1 check (min_choices >= 0),
        max_choices integer not null default 1 check (max_choices >= 1),
        sort_order integer not null default 0,
        updated_at timestamptz not null default now()
      );;
      create table if not exists public.combo_options (
        id uuid primary key default gen_random_uuid(),
        group_id uuid not null references public.combo_groups(id) on delete cascade,
        product_id uuid not null references public.products(id) on delete cascade,
        extra_price numeric(10,2) not null default 0 check (extra_price >= 0),
        sort_order integer not null default 0,
        updated_at timestamptz not null default now()
      );;
      create table if not exists public.price_rules (
        id uuid primary key default gen_random_uuid(),
        name text not null,
        active boolean not null default true,
        days integer[] not null default '{1,2,3,4,5,6,7}',   
        start_time time not null default '00:00',
        end_time time not null default '23:59',
        kind text not null default 'percent' check (kind in ('percent', 'price')),
        value numeric(10,2) not null check (value >= 0),
        category_id uuid references public.categories(id) on delete cascade,
        product_id uuid references public.products(id) on delete cascade,
        sort_order integer not null default 0,
        updated_at timestamptz not null default now()
      );;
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
      );;
      create table if not exists public.voucher_uses (
        id uuid primary key default gen_random_uuid(),
        voucher_id uuid not null references public.vouchers(id) on delete cascade,
        order_id uuid references public.orders(id) on delete set null,
        payment_id uuid,
        amount numeric(10,2) not null,
        created_at timestamptz not null default now()
      );;
      create unique index if not exists voucher_uses_payment_idx on public.voucher_uses (payment_id) where payment_id is not null;;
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
      end $$;;
      drop trigger if exists trg_voucher_payment on public.payments;;
      create trigger trg_voucher_payment after insert on public.payments
        for each row execute function public.voucher_on_payment();;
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
      end $$;;
      do $$ begin
        if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'refunds' and column_name = 'method') then
          execute 'drop trigger if exists trg_voucher_refund on public.refunds';
          execute 'create trigger trg_voucher_refund after insert on public.refunds for each row execute function public.voucher_on_refund()';
        end if;
      end $$;;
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
      );;
      create index if not exists reservations_at_idx on public.reservations (at);;
      do $$ declare t text; begin
        foreach t in array array['combo_groups','combo_options','price_rules','vouchers','reservations'] loop
          execute format('drop trigger if exists trg_touch on public.%I', t);
          execute format('create trigger trg_touch before update on public.%I for each row execute function public.touch_updated_at()', t);
        end loop;
      end $$;;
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
      end $$;;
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
      end $$;;
      revoke all on function public.owner_summary(date) from public, anon;;
      grant execute on function public.owner_summary(date) to authenticated;;
      alter table public.combo_groups enable row level security;;
      alter table public.combo_options enable row level security;;
      alter table public.price_rules enable row level security;;
      alter table public.vouchers enable row level security;;
      alter table public.voucher_uses enable row level security;;
      alter table public.reservations enable row level security;;
      do $$ declare t text; begin
        foreach t in array array['combo_groups','combo_options','price_rules'] loop
          execute format('drop policy if exists %I on public.%I', t || '_select', t);
          execute format('create policy %I on public.%I for select to authenticated using (true)', t || '_select', t);
          execute format('drop policy if exists %I on public.%I', t || '_write', t);
          execute format('create policy %I on public.%I for all to authenticated using ((select public.my_role())::text = ''admin'') with check ((select public.my_role())::text = ''admin'')', t || '_write', t);
          execute format('grant select, insert, update, delete on public.%I to authenticated', t);
        end loop;
      end $$;;
      drop policy if exists vouchers_select on public.vouchers;;
      create policy vouchers_select on public.vouchers for select to authenticated using (true);;
      drop policy if exists vouchers_insert on public.vouchers;;
      create policy vouchers_insert on public.vouchers for insert to authenticated with check (true);;
      drop policy if exists vouchers_update on public.vouchers;;
      create policy vouchers_update on public.vouchers for update to authenticated
        using ((select public.my_role())::text in ('admin', 'supervisor'));;
      drop policy if exists voucher_uses_select on public.voucher_uses;;
      create policy voucher_uses_select on public.voucher_uses for select to authenticated
        using ((select public.my_role())::text in ('admin', 'supervisor'));;
      grant select, insert, update on public.vouchers to authenticated;;
      grant select on public.voucher_uses to authenticated;;
      drop policy if exists reservations_select on public.reservations;;
      create policy reservations_select on public.reservations for select to authenticated using (true);;
      drop policy if exists reservations_insert on public.reservations;;
      create policy reservations_insert on public.reservations for insert to authenticated with check (true);;
      drop policy if exists reservations_update on public.reservations;;
      create policy reservations_update on public.reservations for update to authenticated using (true);;
      drop policy if exists reservations_delete on public.reservations;;
      create policy reservations_delete on public.reservations for delete to authenticated
        using ((select public.my_role())::text in ('admin', 'supervisor'));;
      grant select, insert, update, delete on public.reservations to authenticated;;
    """,
    '048_channel_report': r'''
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
      end $$;;
      revoke all on function public.channel_report(timestamptz, timestamptz) from public, anon;;
      grant execute on function public.channel_report(timestamptz, timestamptz) to authenticated;;
    ''',
    '049_app_updates': r'''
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
      );;
      create table if not exists public.app_update_chunks (
        update_id uuid not null references public.app_updates(id) on delete cascade,
        idx integer not null,
        data text not null,
        primary key (update_id, idx)
      );;
      alter table public.app_updates enable row level security;;
      alter table public.app_update_chunks enable row level security;;
      drop policy if exists app_updates_select on public.app_updates;;
      create policy app_updates_select on public.app_updates for select to authenticated using (true);;
      drop policy if exists app_updates_write on public.app_updates;;
      create policy app_updates_write on public.app_updates for all to authenticated
        using ((select public.my_role())::text = 'admin') with check ((select public.my_role())::text = 'admin');;
      drop policy if exists app_update_chunks_select on public.app_update_chunks;;
      create policy app_update_chunks_select on public.app_update_chunks for select to authenticated using (true);;
      drop policy if exists app_update_chunks_write on public.app_update_chunks;;
      create policy app_update_chunks_write on public.app_update_chunks for all to authenticated
        using ((select public.my_role())::text = 'admin') with check ((select public.my_role())::text = 'admin');;
      grant select, insert, update, delete on public.app_updates, public.app_update_chunks to authenticated;;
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
      end $$;;
      revoke all on function public.day_figures(date) from public, anon, authenticated;;
      create or replace function public.owner_summary(p_date date) returns jsonb
      language plpgsql stable security definer set search_path = '' as $$
      begin
        if not coalesce((select (modules->>'owner_summary')::boolean from public.company_settings where id = 1), false) then
          raise exception 'The owner summary is switched off';
        end if;
        return public.day_figures(p_date);
      end $$;;
      revoke all on function public.owner_summary(date) from public, anon;;
      grant execute on function public.owner_summary(date) to authenticated;;
      create or replace function public.store_day_summary(p_date date) returns jsonb
      language plpgsql stable security definer set search_path = '' as $$
      begin
        if not coalesce((select (modules->>'head_office')::boolean from public.company_settings where id = 1), false) then
          raise exception 'The head office module is switched off';
        end if;
        return public.day_figures(p_date);
      end $$;;
      revoke all on function public.store_day_summary(date) from public, anon;;
      grant execute on function public.store_day_summary(date) to authenticated;;
    ''',
  };

  /// Runs any steps this database has not had yet. Never throws: a database the
  /// app may not change (not the owner) simply keeps working without the new
  /// features, and the problem is written to the error log.
  static Future<void> ensure(PgClient pg) async {
    try {
      await pg.execute('create table if not exists public.app_schema_steps ('
          'step text primary key, applied_at timestamptz not null default now())');
      final rows = await pg.query('select step from public.app_schema_steps');
      final have = {for (final r in rows) '${r['step']}'};
      for (final e in _steps.entries) {
        if (have.contains(e.key) || _done.contains(e.key)) continue;
        final parts = e.value.contains(';;') ? e.value.split(';;') : e.value.split(';');
        for (final stmt in parts
            .map((s) => s.trim())
            .map((s) => s.endsWith(';') ? s.substring(0, s.length - 1).trimRight() : s)
            .where((s) => s.isNotEmpty)) {
          await pg.execute(stmt);
        }
        await pg.execute('insert into public.app_schema_steps (step) values (@s) on conflict do nothing', {'s': e.key});
        _done.add(e.key);
      }
    } catch (e, st) {
      ErrorLog.record('Database update failed: $e', st);
    }
  }
}
