-- 045: ready to sell to many stores. Additive and safe to run again.
--  * install_id: a fixed id for each store database, so a licence key can be locked to one store.
--  * license_key: the key pasted on any till is kept here, so every till picks it up by itself.
--  * devices: every till says "I am here" every few minutes (version, who is signed in, unsent
--    changes). Used for the licence's till limit, the Health screen and app updates.

alter table public.company_settings add column if not exists install_id uuid not null default gen_random_uuid();
alter table public.company_settings add column if not exists license_key text;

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
);
create index if not exists devices_last_seen_idx on public.devices (last_seen);

-- A till reports in. Returns where it stands among the tills seen in the last 30 days (oldest first),
-- so the app can apply the licence's till limit. Works the same on a store database and in the cloud.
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
end $$;
revoke all on function public.device_seen(uuid, text, text, text, text, boolean, text, integer, jsonb) from public, anon;
grant execute on function public.device_seen(uuid, text, text, text, text, boolean, text, integer, jsonb) to authenticated;

alter table public.devices enable row level security;
drop policy if exists devices_select on public.devices;
create policy devices_select on public.devices for select to authenticated using (true);
drop policy if exists devices_delete on public.devices;
create policy devices_delete on public.devices for delete to authenticated
  using ((select public.my_role())::text = 'admin');
grant select, delete on public.devices to authenticated;
