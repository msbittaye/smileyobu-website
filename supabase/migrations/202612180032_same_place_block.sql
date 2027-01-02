-- SmileYobu · SQL 032: refuse a booking whose pickup and drop-off are under 50 m apart
-- (almost always a mistake, e.g. both set to "my location"). 50–300 m is allowed after the app asks.
-- Safe to run again.

begin;

create or replace function public.spectrum_check_same_place()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null
     and new.pickup_lat is not null and new.destination_lat is not null
     and public.spectrum_km(new.pickup_lat, new.pickup_lng, new.destination_lat, new.destination_lng) < 0.05 then
    raise exception 'The pickup and drop-off are the same place. Please check the drop-off on the map.';
  end if;
  return new;
end;
$$;
drop trigger if exists deliveries_same_place on public.deliveries;
create trigger deliveries_same_place
  before insert on public.deliveries
  for each row execute function public.spectrum_check_same_place();

commit;

select 'Same-place rule (expect 1)' as item, count(*)::text as result
  from pg_trigger where tgname = 'deliveries_same_place';
