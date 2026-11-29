-- Pictures and file attachments for menu and stock items, and sign-in screen wallpapers.
-- Files are kept in the database (base64 text) so every till, including offline local
-- stores on a LAN, sees the same pictures without a separate file server.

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

alter table public.company_settings add column if not exists show_item_images boolean not null default false;
alter table public.company_settings add column if not exists wallpaper_seconds integer not null default 8;

alter table public.media enable row level security;

drop policy if exists media_select on public.media;
create policy media_select on public.media for select to authenticated using (true);

-- The sign-in screen shows wallpapers before anyone has signed in.
drop policy if exists media_select_wallpaper on public.media;
create policy media_select_wallpaper on public.media for select to anon using (kind = 'wallpaper');

drop policy if exists media_insert on public.media;
create policy media_insert on public.media for insert to authenticated
  with check ((select public.my_role())::text = 'admin'
              or ((select public.my_role())::text = 'stock' and kind <> 'wallpaper'));

drop policy if exists media_update on public.media;
create policy media_update on public.media for update to authenticated
  using ((select public.my_role())::text = 'admin'
         or ((select public.my_role())::text = 'stock' and kind <> 'wallpaper'));

drop policy if exists media_delete on public.media;
create policy media_delete on public.media for delete to authenticated
  using ((select public.my_role())::text = 'admin'
         or ((select public.my_role())::text = 'stock' and kind <> 'wallpaper'));

grant select on public.media to anon;
grant select, insert, update, delete on public.media to authenticated;
