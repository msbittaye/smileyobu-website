-- SmileYobu pilot · Fix "final fee verification and payment settlement required before handover".
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- Why: an older database rule (function guard_paid_handover, from the first schema) blocks
-- every "delivered" until a "final fee verification" step that the app does not use.
-- The app's rule is simpler and is already checked by the server: no handover until the
-- delivery shows as paid (cash confirmed by the rider, or the payment confirmed).
--
-- What this does:
--   1. Saves a copy of the old rule in table spectrum_backups (so it can be restored).
--   2. Replaces the rule with the app's rule: a delivery can only become "delivered"
--      when payment_status = 'paid'. The trigger itself stays as it is.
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

-- 1. Keep the old rule (only the first time).
insert into public.spectrum_backups (name, definition)
select 'guard_paid_handover (before 26 Nov 2026)', pg_get_functiondef(p.oid)
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public' and p.proname = 'guard_paid_handover'
   and pg_get_functiondef(p.oid) not ilike '%SmileYobu pilot rule%'
   and not exists (select 1 from public.spectrum_backups b
                    where b.name = 'guard_paid_handover (before 26 Nov 2026)');

-- 2. The app's rule.
create or replace function public.guard_paid_handover()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- SmileYobu pilot rule: no handover until the delivery is paid.
  if new.status::text = 'delivered' and old.status::text is distinct from 'delivered'
     and coalesce(new.payment_status, 'awaiting') <> 'paid' then
    raise exception 'The delivery must be paid before the parcel is handed over';
  end if;
  return new;
end;
$$;

commit;

-- Check: expect "Old rule saved" = 1 and "New rule in place" = 1.
select 'Old rule saved' as item, count(*)::text as result
  from public.spectrum_backups where name = 'guard_paid_handover (before 26 Nov 2026)'
union all
select 'New rule in place', count(*)::text
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public' and p.proname = 'guard_paid_handover'
   and pg_get_functiondef(p.oid) ilike '%SmileYobu pilot rule%';
