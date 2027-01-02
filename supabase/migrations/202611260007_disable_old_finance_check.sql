-- SmileYobu pilot · Fix "Post-handover financial change would create an outstanding balance".
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- Why: a second rule from the first schema (trigger delivery_finance_validate and the
-- function that raises this message) checks payments in the old finance tables, which
-- the app does not use. Our payments are recorded on the booking itself (payment_status),
-- and handover is already blocked until it is paid.
--
-- What this does:
--   1. Saves a copy of the old function(s) in spectrum_backups.
--   2. Switches OFF (does not delete) every trigger that calls them.
--      To switch one back on later:  alter table public.<table> enable trigger <name>;
-- Nothing is deleted, so no "destructive" warning is expected.

begin;

create table if not exists public.spectrum_backups (
  id bigint generated always as identity primary key,
  name text not null,
  definition text not null,
  saved_at timestamptz not null default now()
);
alter table public.spectrum_backups enable row level security;
revoke all on table public.spectrum_backups from anon, authenticated;

do $$
declare
  f record;
  t record;
begin
  for f in
    select p.oid, p.proname, pg_get_functiondef(p.oid) as def
      from pg_proc p
      join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.prokind = 'f'
       and p.prosrc ilike '%would create an outstanding balance%'
  loop
    insert into public.spectrum_backups (name, definition)
    select f.proname || ' (before 26 Nov 2026)', f.def
     where not exists (select 1 from public.spectrum_backups b where b.name = f.proname || ' (before 26 Nov 2026)');

    for t in
      select tg.tgname, c.relname
        from pg_trigger tg
        join pg_class c on c.oid = tg.tgrelid
       where tg.tgfoid = f.oid and not tg.tgisinternal and tg.tgenabled <> 'D'
    loop
      execute format('alter table public.%I disable trigger %I', t.relname, t.tgname);
      raise notice 'Switched off trigger % on %', t.tgname, t.relname;
    end loop;
  end loop;
end $$;

commit;

-- Check: the old rule(s) and their triggers. Expect each trigger with state "switched off".
select p.proname as rule, tg.tgname || ' on ' || c.relname as trig,
       case tg.tgenabled when 'D' then 'switched off' else 'ON' end as state,
       exists (select 1 from public.spectrum_backups b where b.name = p.proname || ' (before 26 Nov 2026)') as backed_up
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
  left join pg_trigger tg on tg.tgfoid = p.oid and not tg.tgisinternal
  left join pg_class c on c.oid = tg.tgrelid
 where ns.nspname = 'public' and p.prosrc ilike '%would create an outstanding balance%';
