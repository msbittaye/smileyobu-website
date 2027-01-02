-- SmileYobu · SQL 029: fix for SQL 027 – deliveries use "submitted_at", not "created_at".
-- Until this runs, new bookings fail with: column "created_at" does not exist. Safe to run again.

begin;

create or replace function public.spectrum_new_reference()
returns text language plpgsql security definer set search_path = '' as $$
declare v text; i int;
begin
  for i in 1..30 loop   -- a code never used before
    v := 'SY-' || (100000 + floor(random() * 900000)::int)::text;
    if not exists (select 1 from public.deliveries where reference = v) then return v; end if;
  end loop;
  for i in 1..200 loop  -- otherwise one last used more than a year ago
    v := 'SY-' || (100000 + floor(random() * 900000)::int)::text;
    if not exists (select 1 from public.deliveries where reference = v and submitted_at > now() - interval '365 days') then
      return v;
    end if;
  end loop;
  raise exception 'No free delivery code – please try again';
end;
$$;

create or replace function public.spectrum_check_reference()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.reference is null or new.reference !~ '^SY-[1-9][0-9]{5}$'
     or exists (select 1 from public.deliveries where reference = new.reference
                and submitted_at > now() - interval '365 days') then
    new.reference := public.spectrum_new_reference();
  end if;
  return new;
end;
$$;
commit;

select 'Example new code (expect SY- and 6 digits)' as item, public.spectrum_new_reference() as result;
