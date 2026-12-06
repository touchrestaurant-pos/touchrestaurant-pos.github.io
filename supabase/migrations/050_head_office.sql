-- 050: head office for several stores (cloud database only). Each store's server PC uploads its
-- day figures when it has internet; the owner sees every store, sends price changes to the stores
-- and stores send stock to each other. Stores and the owner prove who they are with long random
-- keys (only their SHA-256 is kept here). Tables are closed to everyone; only these functions open
-- them. Additive and safe to run again.

create table if not exists public.hq_settings (id int primary key default 1 check (id = 1), owner_hash text);
create table if not exists public.hq_stores (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  token_hash text not null unique,
  store_code text,
  app_version text,
  last_upload_at timestamptz,
  created_at timestamptz not null default now()
);
create table if not exists public.hq_days (
  store_id uuid not null references public.hq_stores(id) on delete cascade,
  business_date date not null,
  figures jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (store_id, business_date)
);
create table if not exists public.hq_pushes (
  id uuid primary key default gen_random_uuid(),
  note text,
  items jsonb not null,
  stores uuid[],
  created_at timestamptz not null default now()
);
create table if not exists public.hq_push_done (
  push_id uuid not null references public.hq_pushes(id) on delete cascade,
  store_id uuid not null references public.hq_stores(id) on delete cascade,
  result text,
  applied_at timestamptz not null default now(),
  primary key (push_id, store_id)
);
create table if not exists public.hq_transfers (
  id uuid primary key default gen_random_uuid(),
  from_store uuid not null references public.hq_stores(id) on delete cascade,
  to_store uuid not null references public.hq_stores(id) on delete cascade,
  items jsonb not null,
  note text,
  status text not null default 'sent' check (status in ('sent', 'received')),
  created_at timestamptz not null default now(),
  received_at timestamptz
);
alter table public.hq_settings enable row level security;
alter table public.hq_stores enable row level security;
alter table public.hq_days enable row level security;
alter table public.hq_pushes enable row level security;
alter table public.hq_push_done enable row level security;
alter table public.hq_transfers enable row level security;

create or replace function public.hq_hash(p text) returns text language sql immutable as $$
  select encode(sha256(convert_to(coalesce(p, ''), 'UTF8')), 'hex')
$$;

create or replace function public.hq_owner_ok(p_owner text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.hq_settings where id = 1 and owner_hash = public.hq_hash(p_owner) and length(p_owner) >= 24)
$$;

create or replace function public.hq_store_of(p_token text) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.hq_stores where token_hash = public.hq_hash(p_token) and length(p_token) >= 24
$$;

-- The first owner key wins; after that it can only be changed with the old one.
create or replace function public.hq_init(p_owner text, p_old text default null) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if length(coalesce(p_owner, '')) < 24 then raise exception 'The key is too short'; end if;
  insert into public.hq_settings (id) values (1) on conflict do nothing;
  update public.hq_settings set owner_hash = public.hq_hash(p_owner)
   where id = 1 and (owner_hash is null or owner_hash = public.hq_hash(p_old));
  return found;
end $$;

create or replace function public.hq_add_store(p_owner text, p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_token text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''); v_id uuid;
begin
  if not public.hq_owner_ok(p_owner) then raise exception 'Not allowed'; end if;
  insert into public.hq_stores (name, token_hash) values (trim(p_name), public.hq_hash(v_token)) returning id into v_id;
  return jsonb_build_object('id', v_id, 'token', v_token);
end $$;

create or replace function public.hq_remove_store(p_owner text, p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.hq_owner_ok(p_owner) then raise exception 'Not allowed'; end if;
  delete from public.hq_stores where id = p_id;
end $$;

-- Every store with its figures for a period (one row per store per day).
create or replace function public.hq_overview(p_owner text, p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.hq_owner_ok(p_owner) then raise exception 'Not allowed'; end if;
  return (select jsonb_build_object(
    'stores', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'last_upload_at', s.last_upload_at,
                 'app_version', s.app_version, 'store_code', s.store_code) order by s.name) from public.hq_stores s), '[]'::jsonb),
    'days', coalesce((select jsonb_agg(jsonb_build_object('store_id', d.store_id, 'date', d.business_date, 'figures', d.figures))
                 from public.hq_days d where d.business_date between p_from and p_to), '[]'::jsonb),
    'transfers', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from
                 (select * from public.hq_transfers order by created_at desc limit 50) t), '[]'::jsonb),
    'pushes', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'note', p.note, 'created_at', p.created_at, 'count', jsonb_array_length(p.items),
                 'done', (select count(*) from public.hq_push_done x where x.push_id = p.id)) order by p.created_at desc)
                 from (select * from public.hq_pushes order by created_at desc limit 20) p), '[]'::jsonb)));
end $$;

create or replace function public.hq_push_prices(p_owner text, p_items jsonb, p_note text, p_stores uuid[] default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  if not public.hq_owner_ok(p_owner) then raise exception 'Not allowed'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Nothing to send'; end if;
  insert into public.hq_pushes (note, items, stores) values (p_note, p_items, p_stores) returning id into v;
  return v;
end $$;

-- A store reports in: its day figures go up; price changes and stock sent to it come back.
create or replace function public.hq_upload(p_token text, p_days jsonb, p_version text default null, p_store_code text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_store uuid := public.hq_store_of(p_token); d jsonb;
begin
  if v_store is null then raise exception 'This store key is not known at head office'; end if;
  for d in select * from jsonb_array_elements(coalesce(p_days, '[]'::jsonb)) loop
    if d ? 'date' and d ? 'figures' and jsonb_typeof(d->'figures') = 'object' then
      insert into public.hq_days (store_id, business_date, figures, updated_at)
      values (v_store, (d->>'date')::date, d->'figures', now())
      on conflict (store_id, business_date) do update set figures = excluded.figures, updated_at = now();
    end if;
  end loop;
  update public.hq_stores set last_upload_at = now(), app_version = coalesce(p_version, app_version),
         store_code = coalesce(p_store_code, store_code) where id = v_store;
  return jsonb_build_object(
    'store', (select jsonb_build_object('id', id, 'name', name) from public.hq_stores where id = v_store),
    'pushes', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'note', p.note, 'items', p.items) order by p.created_at)
        from public.hq_pushes p
       where (p.stores is null or v_store = any(p.stores))
         and not exists (select 1 from public.hq_push_done x where x.push_id = p.id and x.store_id = v_store)
         and p.created_at > now() - interval '60 days'), '[]'::jsonb),
    'incoming', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'from', s.name, 'items', t.items, 'note', t.note, 'created_at', t.created_at))
        from public.hq_transfers t join public.hq_stores s on s.id = t.from_store
       where t.to_store = v_store and t.status = 'sent'), '[]'::jsonb),
    'stores', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name) order by name) from public.hq_stores where id <> v_store), '[]'::jsonb));
end $$;

create or replace function public.hq_push_applied(p_token text, p_push uuid, p_result text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_store uuid := public.hq_store_of(p_token);
begin
  if v_store is null then raise exception 'Not allowed'; end if;
  insert into public.hq_push_done (push_id, store_id, result) values (p_push, v_store, p_result) on conflict do nothing;
end $$;

create or replace function public.hq_send_transfer(p_token text, p_to uuid, p_items jsonb, p_note text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_store uuid := public.hq_store_of(p_token); v uuid;
begin
  if v_store is null then raise exception 'Not allowed'; end if;
  if p_to = v_store or not exists (select 1 from public.hq_stores where id = p_to) then raise exception 'Unknown store'; end if;
  insert into public.hq_transfers (from_store, to_store, items, note) values (v_store, p_to, p_items, p_note) returning id into v;
  return v;
end $$;

create or replace function public.hq_receive_transfer(p_token text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_store uuid := public.hq_store_of(p_token); r jsonb;
begin
  if v_store is null then raise exception 'Not allowed'; end if;
  update public.hq_transfers set status = 'received', received_at = now()
   where id = p_id and to_store = v_store and status = 'sent' returning items into r;
  if r is null then raise exception 'That transfer was already received or is not for this store'; end if;
  return r;
end $$;

do $$ declare f text; begin
  foreach f in array array['hq_init(text,text)', 'hq_add_store(text,text)', 'hq_remove_store(text,uuid)', 'hq_overview(text,date,date)',
      'hq_push_prices(text,jsonb,text,uuid[])', 'hq_upload(text,jsonb,text,text)', 'hq_push_applied(text,uuid,text)',
      'hq_send_transfer(text,uuid,jsonb,text)', 'hq_receive_transfer(text,uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated', f);
  end loop;
end $$;
revoke all on function public.hq_owner_ok(text), public.hq_store_of(text) from public, anon, authenticated;
