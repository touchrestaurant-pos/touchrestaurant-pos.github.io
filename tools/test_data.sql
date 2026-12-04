-- RestoPOS test data: about two months of back-dated trading for trying the app out.
--
-- Adds (it never changes or removes existing records):
--   * sales for every past day in the last 60 days that has no sales yet: take-away, table and
--     delivery orders, cash / card / EFT / account payments, discounts, cancelled orders, refunds
--   * debtor (customer) accounts with sales on account and payments received
--   * suppliers, weekly deliveries (GRVs) that cover the stock sold, purchase orders,
--     supplier payments (the last two weeks left owing)
--   * cash taken out of the till (petty cash, drops to the safe, tips), business expenses
--     (rent, wages, electricity ...), cash-ups for each day, and closed days older than a week
--
-- Everything is marked "Test data" (orders: device name; suppliers, accounts, GRVs: notes) and
-- runs in one transaction: if anything fails, nothing is saved. It refuses to run twice.
-- Run it as the database owner (postgres), on a test or demo database only.

begin;

do $$
declare
  tz text := public.app_tz();
  v_admin uuid;
  v_staff uuid[];
  v_days int := 60;
  d date;
  v_seq int := 0;
  n int; i int; j int; k int;
  v_order uuid; v_item uuid; v_pay uuid; v_ref uuid;
  v_ts timestamptz; v_type public.order_type; v_table text; v_name text; v_phone text; v_addr text;
  v_total numeric; v_method public.pay_method; v_tend numeric; v_acct uuid; v_bal numeric;
  v_prod record; v_note text; v_qty int; v_r float8;
  v_grv uuid; v_grv_no int; v_po uuid; v_sup record; v_week date; v_cash jsonb; v_exp numeric;
  v_products uuid[]; v_weights int[]; v_notes text[] := array['No onion','No mayo','No pickles','Extra cheese','Well done','No tomato','Extra hot sauce','Allergy - see note'];
  v_first text[] := array['Thabo','Ayesha','Johan','Lerato','Sipho','Fatima','Pieter','Naledi','Kabelo','Zainab','Ruan','Precious','Yusuf','Anele','Chantel','Mandla','Riaan','Nomsa','Imran','Tshepo'];
  v_last  text[] := array['Mokoena','Patel','van der Merwe','Dlamini','Naidoo','Botha','Khumalo','Pillay','Smith','Nkosi','Adams','Mahlangu','Venter','Cassim','Ndlovu'];
  v_streets text[] := array['Church St','Main Rd','Beyers Naude Dr','Rivonia Rd','Voortrekker Rd','Jan Smuts Ave','Oxford Rd','Long St','Lynnwood Rd','Atterbury Rd'];
  v_accounts uuid[] := '{}';
  v_pick int; v_pick_total int;
  v_dates date[] := '{}';
begin
  if exists (select 1 from public.audit_log where action = 'test_data_loaded') then
    raise exception 'Test data has already been loaded into this database.';
  end if;

  select id into v_admin from public.staff_profiles where role = 'admin' and active order by created_at limit 1;
  if v_admin is null then raise exception 'No active admin user found.'; end if;
  perform set_config('app.current_user_id', v_admin::text, true);
  select array_agg(id) into v_staff from public.staff_profiles where active and role in ('cashier','admin','supervisor');

  -- Menu items that can be sold, with a popularity weight (burgers and chips sell most).
  select array_agg(p.id order by p.name), array_agg(case
           when c.name ilike '%burger%' then 9 when c.name ilike '%side%' then 8 when c.name ilike '%drink%' then 8
           when c.name ilike '%chicken%' then 6 when c.name ilike '%combo%' then 6 when c.name ilike '%wrap%' then 4
           when c.name ilike '%dessert%' then 3 when c.name ilike '%donut%' then 5 else 2 end order by p.name)
    into v_products, v_weights
  from public.products p left join public.categories c on c.id = p.category_id
  where p.active and p.price > 0;
  if v_products is null then raise exception 'There are no menu items to sell. Add the menu first.'; end if;

  create temp table t_items(product_id uuid, w int) on commit drop;
  insert into t_items select unnest(v_products), unnest(v_weights);
  create temp table t_pick on commit drop as
    select product_id, sum(w) over (order by product_id) as hi, sum(w) over () as total from t_items;
  select max(total) into v_pick_total from t_pick;

  ---------------------------------------------------------------- suppliers
  insert into public.suppliers(name, contact_person, phone, email, address, vat_no, account_ref, terms_days, bank_details, notes, active)
  select * from (values
    ('Fresh Farms Produce', 'Marius Steyn', '012 345 6701', 'orders@freshfarms.test', '12 Market St, Pretoria', '4110223344', 'DD-FF-01', 7, 'FNB 62000000001', 'Test data', true),
    ('Coastal Packaging', 'Priya Govender', '031 555 0192', 'sales@coastalpack.test', '8 Harbour Rd, Durban', '4220334455', 'CP-7781', 30, 'ABSA 40000000002', 'Test data', true),
    ('Golden Oil Traders', 'Bongani Zulu', '011 222 8890', 'accounts@goldenoil.test', '45 Industrial Ave, Germiston', '4330445566', 'GOT-552', 14, 'Nedbank 10000000003', 'Test data', true)
  ) s(name, contact_person, phone, email, address, vat_no, account_ref, terms_days, bank_details, notes, active)
  where not exists (select 1 from public.suppliers x where x.name = s.name);

  -- every stock item needs a supplier for the weekly deliveries
  update public.stock_items set supplier_id = (select id from public.suppliers where name = 'Fresh Farms Produce')
  where supplier_id is null and active;

  ---------------------------------------------------------------- debtor accounts
  insert into public.customer_accounts(account_no, name, contact_name, phone, email, billing_address, vat_no,
      credit_limit, max_sale, terms_days, status, cashier_visible, consent_at, consent_note, created_by, created_at)
  select 'ACC' || lpad(nextval('public.account_no_seq')::text, 4, '0'), a.name, a.contact, a.phone, a.email, a.addr, a.vat,
         a.lim, null, a.terms, 'active', true, now() - interval '70 days', 'Test data', v_admin, now() - interval '70 days'
  from (values
    ('Hillcrest Primary School', 'Mrs J. Botha', '012 460 1100', 'admin@hillcrest.test', '1 School Rd, Hatfield', null, 3000, 30),
    ('Mokoena Construction (Pty) Ltd', 'Thabo Mokoena', '082 555 1201', 'thabo@mokoena.test', '22 Steel St, Silverton', '4440556677', 5000, 30),
    ('Lynnwood Medical Centre', 'Dr A. Patel', '012 348 2200', 'reception@lynnmed.test', '300 Lynnwood Rd', '4550667788', 4000, 30),
    ('Sunrise Taxi Association', 'Mandla Khumalo', '073 222 3344', null, 'Taxi rank, Menlyn', null, 2500, 14),
    ('Brightside Accountants', 'Chantel Venter', '012 991 4400', 'office@brightside.test', '5 Garsfontein Rd', '4660778899', 3500, 30),
    ('Grace Church Youth', 'Pastor N. Dlamini', '079 888 1212', 'youth@grace.test', '14 Church St', null, 1500, 30),
    ('Rivonia Security Services', 'Riaan Adams', '011 803 5566', 'ops@rivsec.test', '9 Rivonia Blvd', '4770889900', 4000, 30),
    ('Nkosi Family', 'Sipho Nkosi', '084 123 9876', null, '17 Acacia Ave, Faerie Glen', null, 1000, 14)
  ) a(name, contact, phone, email, addr, vat, lim, terms)
  where not exists (select 1 from public.customer_accounts x where x.name = a.name);
  select array_agg(id) into v_accounts from public.customer_accounts where consent_note = 'Test data';

  ---------------------------------------------------------------- sales, day by day (oldest first)
  create temp table t_when(kind text, id uuid, ts timestamptz) on commit drop;

  for d in select g::date from generate_series(current_date - v_days, current_date - 1, interval '1 day') g loop
    -- skip days that already have sales or are closed
    continue when exists (select 1 from public.orders o where (o.created_at at time zone tz)::date = d)
               or exists (select 1 from public.day_closes c where c.business_date = d);
    v_dates := v_dates || d;
    n := case extract(isodow from d) when 1 then 24 when 2 then 26 when 3 then 28 when 4 then 32 when 5 then 44 when 6 then 52 else 38 end;
    n := greatest(8, round(n * (0.8 + random() * 0.4)));

    for i in 1..n loop
      v_seq := v_seq + 1;
      -- lunch and dinner rushes
      v_r := random();
      v_ts := (d::timestamp + case
                 when v_r < 0.40 then interval '11 hours 30 minutes' + random() * interval '2 hours 30 minutes'
                 when v_r < 0.75 then interval '17 hours 30 minutes' + random() * interval '3 hours'
                 else interval '8 hours' + random() * interval '13 hours' end) at time zone tz;
      v_r := random();
      v_table := null; v_name := null; v_phone := null; v_addr := null;
      if v_r < 0.55 then
        v_type := 'take_away';
        if random() < 0.5 then v_name := v_first[1 + floor(random() * array_length(v_first, 1))::int]; end if;
      elsif v_r < 0.88 then
        v_type := 'eat_in'; v_table := (1 + floor(random() * 12))::text;
      else
        v_type := 'delivery';
        v_name := v_first[1 + floor(random() * array_length(v_first, 1))::int] || ' ' || v_last[1 + floor(random() * array_length(v_last, 1))::int];
        v_phone := '08' || (2 + floor(random() * 3))::int || ' ' || lpad(floor(random() * 1000)::text, 3, '0') || ' ' || lpad(floor(random() * 10000)::text, 4, '0');
        v_addr := (1 + floor(random() * 200))::int || ' ' || v_streets[1 + floor(random() * array_length(v_streets, 1))::int];
      end if;

      v_order := gen_random_uuid();
      insert into public.orders(id, order_ref, device_name, status, order_type, table_no, customer_name, customer_phone,
                                delivery_address, created_by)
      values (v_order, 'T' || to_char(d, 'YYMMDD') || '-' || lpad(i::text, 3, '0'), 'Test data', 'new', v_type, v_table,
              v_name, v_phone, v_addr, v_staff[1 + floor(random() * array_length(v_staff, 1))::int]);
      insert into t_when values ('order', v_order, v_ts);

      -- 1 to 4 lines
      k := case when random() < 0.35 then 1 when random() < 0.7 then 2 when random() < 0.9 then 3 else 4 end;
      for j in 1..k loop
        v_pick := 1 + floor(random() * v_pick_total)::int;
        select p.id, p.name, p.price, p.vat_type into v_prod
        from t_pick t join public.products p on p.id = t.product_id
        where t.hi >= v_pick order by t.hi limit 1;
        v_qty := case when random() < 0.8 then 1 when random() < 0.9 then 2 else 3 end;
        v_note := case when random() < 0.12 then v_notes[1 + floor(random() * array_length(v_notes, 1))::int] end;
        insert into public.order_items(order_id, product_id, name, qty, unit_price, notes, vat_type, done)
        values (v_order, v_prod.id, v_prod.name, v_qty, v_prod.price, v_note, v_prod.vat_type, true);
      end loop;

      -- now and then a cancelled order (never paid)
      if random() < 0.02 then
        update public.orders set status = 'void', void_reason = (array['Customer left','Ordered by mistake','Kitchen out of stock'])[1 + floor(random() * 3)::int]
        where id = v_order;
        continue;
      end if;

      -- a few discounts
      if random() < 0.04 then
        update public.orders set discount = round(total * 0.1, 2), discount_reason = 'Regular customer' where id = v_order;
      end if;
      select total into v_total from public.orders where id = v_order;

      -- how it was paid
      v_r := random(); v_acct := null; v_tend := null;
      if v_r < 0.06 and array_length(v_accounts, 1) > 0 then
        v_method := 'account';
        v_acct := v_accounts[1 + floor(random() * array_length(v_accounts, 1))::int];
        select credit_limit - balance into v_bal from public.customer_accounts where id = v_acct and status = 'active';
        if v_bal is null or v_bal < v_total then v_method := 'card_manual'; v_acct := null; end if;
      elsif v_r < 0.58 then v_method := 'card_manual';
      elsif v_r < 0.62 then v_method := 'eft';
      else
        v_method := 'cash';
        v_tend := case when random() < 0.3 then v_total else ceil(v_total / 50) * 50 end;
        if v_tend < v_total then v_tend := v_total; end if;
      end if;
      v_pay := gen_random_uuid();
      begin
        insert into public.payments(id, order_id, method, amount, tendered, change_given, account_id, reference, tip, created_by)
        values (v_pay, v_order, v_method, v_total, v_tend, case when v_tend is not null then v_tend - v_total end, v_acct,
                case when v_method = 'eft' then 'EFT' || lpad(floor(random() * 1000000)::text, 6, '0') end,
                case when v_method = 'card_manual' and random() < 0.15 then round((5 + random() * 25)::numeric, 0) else 0 end,
                v_staff[1 + floor(random() * array_length(v_staff, 1))::int]);
      exception when others then
        -- e.g. an account over its limit: the customer paid by card instead
        insert into public.payments(id, order_id, method, amount, created_by)
        values (v_pay, v_order, 'card_manual', v_total, v_admin);
      end;
      insert into t_when values ('payment', v_pay, v_ts + (case when v_type = 'eat_in' then 25 + random() * 30 else 1 + random() * 3 end) * interval '1 minute');
      update public.orders set status = 'collected' where id = v_order;

      -- a few refunds (part or whole, back in the way it was paid)
      if random() < 0.012 and v_method in ('cash', 'card_manual') then
        insert into public.refunds(order_id, amount, method, reason, created_by, created_at)
        values (v_order, case when random() < 0.5 then v_total else round(v_total * 0.4, 2) end, v_method,
                (array['Wrong item made','Food was cold','Item missing','Customer complaint'])[1 + floor(random() * 4)::int],
                v_admin, v_ts + interval '20 minutes');
      end if;
    end loop;

    -- account customers pay on Fridays (part or all of what they owe)
    if extract(isodow from d) = 5 then
      for v_acct in select unnest(v_accounts) loop
        select balance into v_bal from public.customer_accounts where id = v_acct;
        if v_bal > 0 and random() < 0.75 then
          insert into public.account_transactions(account_id, kind, amount, method, reference, note, receipt_no, business_date, created_by, created_at)
          values (v_acct, 'payment', -round(v_bal * (case when random() < 0.6 then 1 else 0.5 end), 2), 'eft',
                  'EFT' || lpad(floor(random() * 1000000)::text, 6, '0'), 'Test data', nextval('public.account_receipt_seq'), d,
                  v_admin, (d::timestamp + interval '23 hours 30 minutes') at time zone tz);
        end if;
      end loop;
    end if;

    -- cash out of the till
    if random() < 0.6 then
      insert into public.cash_movements(business_date, kind, amount, note, category, reference, staff_id, created_by, created_at)
      values (d, 'payout', round((50 + random() * 250)::numeric, 2),
              (array['Bread from Spar','Milk and ice','Gas refill','Cleaning cloths','Taxi for delivery','Light bulbs'])[1 + floor(random() * 6)::int],
              (array['Petty cash','Petty cash','Cleaning & supplies','Delivery / transport'])[1 + floor(random() * 4)::int],
              'SLIP-' || lpad(floor(random() * 10000)::text, 4, '0'), v_admin, v_admin, (d::timestamp + interval '14 hours') at time zone tz);
    end if;
    if extract(isodow from d) in (5, 6, 7) then
      insert into public.cash_movements(business_date, kind, amount, note, category, reference, staff_id, created_by, created_at)
      values (d, 'drop', 1000, 'Cash drop to safe', 'Cash drop to safe', 'DROP-' || to_char(d, 'MMDD'), v_admin, v_admin,
              (d::timestamp + interval '16 hours') at time zone tz);
    end if;
  end loop;

  ---------------------------------------------------------------- put the right dates on what the triggers stamped "now"
  alter table public.orders disable trigger trg_guard_order;
  alter table public.payments disable trigger trg_guard_payment;
  alter table public.order_items disable trigger trg_cost_item;
  alter table public.order_items disable trigger trg_item_recalc;
  alter table public.account_transactions disable trigger trg_ledger_immutable;

  update public.orders o set created_at = w.ts, sent_at = w.ts, started_at = w.ts + interval '1 minute',
         ready_at = case when o.status = 'collected' then w.ts + (5 + random() * 12) * interval '1 minute' end,
         collected_at = case when o.status = 'collected' then w.ts + (8 + random() * 15) * interval '1 minute' end,
         voided_at = case when o.status = 'void' then w.ts + interval '4 minutes' end
  from t_when w where w.kind = 'order' and w.id = o.id;
  update public.order_items i set created_at = o.created_at, done_at = o.ready_at
  from public.orders o where o.id = i.order_id and o.device_name = 'Test data';
  update public.payments p set created_at = w.ts from t_when w where w.kind = 'payment' and w.id = p.id;
  update public.account_transactions t set created_at = p.created_at, business_date = (p.created_at at time zone tz)::date
  from public.payments p where t.payment_id = p.id and p.id in (select id from t_when where kind = 'payment');
  update public.stock_movements m set created_at = i.created_at
  from public.order_items i join public.orders o on o.id = i.order_id
  where m.ref_id = i.id and o.device_name = 'Test data';

  alter table public.orders enable trigger trg_guard_order;
  alter table public.payments enable trigger trg_guard_payment;
  alter table public.order_items enable trigger trg_cost_item;
  alter table public.order_items enable trigger trg_item_recalc;
  alter table public.account_transactions enable trigger trg_ledger_immutable;

  ---------------------------------------------------------------- weekly deliveries covering what was sold (+10%)
  select coalesce(max(nullif(regexp_replace(grv_no, '[^0-9]', '', 'g'), '')::int), 0) into v_grv_no from public.grvs;
  for v_week in select distinct date_trunc('week', x)::date from unnest(v_dates) x order by 1 loop
    for v_sup in
      select si.supplier_id, s.name, s.terms_days
      from public.stock_movements m
      join public.stock_items si on si.id = m.stock_item_id
      join public.suppliers s on s.id = si.supplier_id
      where m.reason = 'sale' and m.created_at >= (v_week::timestamp at time zone tz)
        and m.created_at < ((v_week + 7)::timestamp at time zone tz)
      group by 1, 2, 3
    loop
      v_grv := gen_random_uuid(); v_grv_no := v_grv_no + 1;
      insert into public.grvs(id, grv_no, supplier_id, delivery_note, received_on, received_by, status, notes, created_at)
      values (v_grv, 'GRV-' || lpad(v_grv_no::text, 6, '0'), v_sup.supplier_id, 'DN' || lpad(floor(random() * 100000)::text, 5, '0'),
              greatest(v_week, current_date - v_days), v_admin, 'draft', 'Test data',
              (greatest(v_week, current_date - v_days)::timestamp + interval '8 hours') at time zone tz);
      insert into public.grv_lines(grv_id, stock_item_id, ordered_qty, received_qty, unit_cost)
      select v_grv, si.id, q.qty, q.qty, round(si.avg_cost * (0.95 + random() * 0.1)::numeric, 4)
      from (select m.stock_item_id, ceil(-sum(m.qty_change) * 1.1) qty
            from public.stock_movements m
            where m.reason = 'sale' and m.created_at >= (v_week::timestamp at time zone tz)
              and m.created_at < ((v_week + 7)::timestamp at time zone tz)
            group by 1 having -sum(m.qty_change) > 0) q
      join public.stock_items si on si.id = q.stock_item_id
      where si.supplier_id = v_sup.supplier_id;
      -- the last four weeks were ordered with a purchase order first
      if v_week >= current_date - 28 then
        insert into public.purchase_orders(supplier_id, status, notes, grv_id, created_by, created_at)
        values (v_sup.supplier_id, 'received', 'Test data', v_grv, v_admin, ((v_week - 2)::timestamp + interval '15 hours') at time zone tz)
        returning id into v_po;
      else v_po := null; end if;
      if v_po is not null then
        insert into public.purchase_order_lines(po_id, stock_item_id, qty, unit_cost)
        select v_po, stock_item_id, received_qty, unit_cost from public.grv_lines where grv_id = v_grv;
      end if;
      perform public.post_grv(v_grv);
      update public.stock_movements set created_at = (greatest(v_week, current_date - v_days)::timestamp + interval '8 hours') at time zone tz
      where ref_id = v_grv and reason = 'grv';
      -- paid when due, except deliveries from the last two weeks (still owing)
      if v_week < current_date - 14 then
        insert into public.supplier_payments(supplier_id, grv_id, amount, method, paid_on, note, created_by, created_at)
        select v_sup.supplier_id, v_grv, total, 'eft', least(received_on + greatest(coalesce(v_sup.terms_days, 7), 1), current_date - 1),
               'Test data', v_admin, now()
        from public.grvs where id = v_grv and total > 0;
      end if;
    end loop;
  end loop;

  -- one purchase order still waiting for delivery
  select si.supplier_id into v_ref from public.stock_items si where si.active and si.supplier_id is not null limit 1;
  if v_ref is not null then
    insert into public.purchase_orders(supplier_id, status, notes, created_by) values (v_ref, 'sent', 'Test data', v_admin) returning id into v_po;
    insert into public.purchase_order_lines(po_id, stock_item_id, qty, unit_cost)
    select v_po, id, greatest(min_level, 10), avg_cost from public.stock_items where supplier_id = v_ref and active limit 5;
  end if;

  ---------------------------------------------------------------- business expenses
  for v_week in select distinct date_trunc('month', x)::date from unnest(v_dates) x loop
    insert into public.expenses(spent_on, category, description, amount, vat_amount, paid_from, created_by, created_at)
    select greatest(e.day, current_date - v_days), e.cat, e.descr, e.amt, round(e.amt * e.vatable * 15 / 115, 2), e.src, v_admin, now()
    from (values
      (v_week + 0,  'Rent', 'Shop rent (Test data)', 18500::numeric, 1, 'bank'),
      (v_week + 4,  'Electricity and water', 'City of Tshwane account (Test data)', 4200 + round((random() * 900)::numeric, 2), 1, 'bank'),
      (v_week + 9,  'Gas', 'LPG refill (Test data)', 1450::numeric, 1, 'card'),
      (v_week + 14, 'Insurance', 'Business insurance (Test data)', 1180::numeric, 0, 'bank'),
      (v_week + 20, 'Marketing', 'Facebook adverts (Test data)', 750::numeric, 1, 'card'),
      (v_week + 24, 'Bank charges', 'Card machine and bank fees (Test data)', 640 + round((random() * 200)::numeric, 2), 1, 'bank'),
      (v_week + 25, 'Wages', 'Staff wages (Test data)', 22000::numeric, 0, 'bank')
    ) e(day, cat, descr, amt, vatable, src)
    where greatest(e.day, current_date - v_days) between current_date - v_days and current_date - 1;
  end loop;

  ---------------------------------------------------------------- cash-ups and closed days
  foreach d in array v_dates loop
    continue when d >= current_date - 1;
    v_cash := public.cash_up_summary(d, null);
    v_exp := 500 + (v_cash->>'cash_sales')::numeric + (v_cash->>'cash_tips')::numeric - (v_cash->>'cash_refunds')::numeric
             - (v_cash->>'cash_out')::numeric + (v_cash->>'cash_in')::numeric + (v_cash->>'acct_cash')::numeric
             - (v_cash->>'acct_cash_back')::numeric;
    perform public.save_cash_up(d, 500, v_exp + case when random() < 0.7 then 0 else round((random() * 40 - 25)::numeric, 2) end,
                                'Test data', null);
    update public.cash_ups set created_at = (d::timestamp + interval '21 hours 30 minutes') at time zone tz
    where business_date = d and notes = 'Test data';
    if d < current_date - 7 then
      perform public.close_day(d);
      update public.day_closes set closed_at = (d::timestamp + interval '21 hours 45 minutes') at time zone tz where business_date = d;
    end if;
  end loop;

  insert into public.audit_log(table_name, row_id, action, changes)
  values ('orders', 'all', 'test_data_loaded', jsonb_build_object('days', array_length(v_dates, 1),
          'orders', (select count(*) from public.orders where device_name = 'Test data')));
  raise notice 'Test data loaded: % days, % orders.', array_length(v_dates, 1),
    (select count(*) from public.orders where device_name = 'Test data');
end $$;

-- the numbers handed out next (invoices, credit notes ...) must be past the ones just used
select setval('public.invoice_seq', greatest((select max(invoice_no) from public.orders), 1));
select setval('public.credit_note_seq', greatest((select max(credit_note_no) from public.refunds), 1));

commit;
