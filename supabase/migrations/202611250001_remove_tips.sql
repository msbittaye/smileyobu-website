-- SmileYobu · Tips removed (decision 25 Nov 2026).
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- New and changed bookings must have no tip. Bookings already saved are left as
-- they are ("not valid" skips the check for existing rows), so nothing is
-- deleted or rewritten. Supabase should not show its "destructive" warning.

begin;

do $$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'deliveries_no_tip'
                    and conrelid = 'public.deliveries'::regclass) then
    alter table public.deliveries
      add constraint deliveries_no_tip check (coalesce(tip_gmd, 0) = 0) not valid;
  end if;
end $$;

commit;

-- Check: expect one row, "deliveries_no_tip".
select conname
  from pg_constraint
 where conname = 'deliveries_no_tip'
   and conrelid = 'public.deliveries'::regclass;
