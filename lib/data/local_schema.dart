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
        for (final stmt in e.value.split(';').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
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
