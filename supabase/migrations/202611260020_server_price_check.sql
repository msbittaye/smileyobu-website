-- SmileYobu pre-launch · SQL 020: the server checks the price of every new booking.
-- Until now the server trusted the price sent by the phone. Now, when a booking is saved:
--   1. Pickup and destination must have map positions.
--   2. The road distance sent by the phone must be believable for those two positions
--      (not shorter than the straight line, not more than 3x the straight line + 2 km).
--   3. The price must match the SmileYobu fare for that distance
--      (D120 including the first 5 km, then D20 per km, rounded to D5; D5 tolerance).
-- If any check fails the booking is refused with a clear message. Normal bookings
-- made in the app are not affected.
-- Safe to run again. Nothing is deleted.

begin;

-- The fare rule in one place (same as lib/pricing.dart).
create or replace function public.spectrum_fare(p_km numeric)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select round((120 + greatest(p_km - 5, 0) * 20) / 5) * 5;
$$;

create or replace function public.spectrum_check_new_price()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_line double precision;
  v_km numeric := new.estimated_km;
  v_fare numeric;
begin
  -- Only bookings made from the app (a signed-in person). Staff inserts in the SQL Editor are not checked.
  if auth.uid() is null then
    return new;
  end if;
  if new.pickup_lat is null or new.pickup_lng is null
     or new.destination_lat is null or new.destination_lng is null then
    raise exception 'Pickup and destination need a position on the map. Please choose them again.';
  end if;
  if v_km is null or v_km < 0 or v_km > 200 then
    raise exception 'The distance could not be confirmed. Please go back and get a new price.';
  end if;

  v_line := public.spectrum_km(new.pickup_lat, new.pickup_lng, new.destination_lat, new.destination_lng);
  if v_km < v_line * 0.9 - 0.2 or v_km > v_line * 3 + 2 then
    raise exception 'The distance could not be confirmed. Please go back and get a new price.';
  end if;

  v_fare := public.spectrum_fare(v_km);
  if new.estimated_fee_gmd is null or abs(new.estimated_fee_gmd - v_fare) > 5 then
    raise exception 'The price could not be confirmed (expected D%). Please go back and get a new price.', v_fare;
  end if;
  if new.quoted_fee_gmd is not null and abs(new.quoted_fee_gmd - v_fare) > 5 then
    raise exception 'The price could not be confirmed (expected D%). Please go back and get a new price.', v_fare;
  end if;
  return new;
end;
$$;

drop trigger if exists deliveries_price_check on public.deliveries;
create trigger deliveries_price_check
  before insert on public.deliveries
  for each row execute function public.spectrum_check_new_price();

revoke all on function public.spectrum_check_new_price() from public, anon, authenticated;

commit;

-- Check: the fare rule (expect 120, 120, 165, 220) and the trigger (expect 1).
select 'Fare 3 km / 5 km / 7.26 km / 10 km' as item,
       public.spectrum_fare(3) || ' / ' || public.spectrum_fare(5) || ' / '
       || public.spectrum_fare(7.26) || ' / ' || public.spectrum_fare(10) as result
union all
select 'Price check installed (expect 1)', count(*)::text
  from pg_trigger where tgname = 'deliveries_price_check';
