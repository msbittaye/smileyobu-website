-- SmileYobu pilot · Fix 3: switch off the old money check "delivery_finance_validate".
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- The message "Post-handover financial change would create an outstanding balance" is raised
-- by a helper that this old trigger calls (that is why the text search did not find it).
-- It belongs to the first schema's finance tables, which the app does not use.
-- The handover is still protected by guard_paid_handover (no "delivered" until paid).
--
-- Saves a copy of the rule, then switches the trigger OFF (nothing is deleted).
-- To switch it back on:  alter table public.deliveries enable trigger delivery_finance_validate;

begin;

create table if not exists public.spectrum_backups (
  id bigint generated always as identity primary key,
  name text not null,
  definition text not null,
  saved_at timestamptz not null default now()
);
alter table public.spectrum_backups enable row level security;
revoke all on table public.spectrum_backups from anon, authenticated;

insert into public.spectrum_backups (name, definition)
select 'guard_delivery_financial_update (before 26 Nov 2026)', pg_get_functiondef(p.oid)
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public' and p.proname = 'guard_delivery_financial_update'
   and not exists (select 1 from public.spectrum_backups b
                    where b.name = 'guard_delivery_financial_update (before 26 Nov 2026)');

alter table public.deliveries disable trigger delivery_finance_validate;

commit;

-- Check: delivery_finance_validate should say "switched off"; the other two stay ON.
select tg.tgname as trig, p.proname as rule,
       case tg.tgenabled when 'D' then 'switched off' else 'ON' end as state
  from pg_trigger tg
  join pg_class c on c.oid = tg.tgrelid
  join pg_proc p on p.oid = tg.tgfoid
 where c.relname = 'deliveries' and not tg.tgisinternal
 order by tg.tgname;
