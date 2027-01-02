-- SmileYobu · SQL 046: several drop-offs in one booking – the server part (stage 1).
-- Needs SQL 045 (new prices) first. Run once in the SQL Editor. Safe to run again.
--
--  * One pickup, 2 or 3 drop-offs. A trip = 2–3 normal deliveries that share trip_id, numbered
--    trip_stop 1, 2, 3 in the order the rider rides. Each keeps its own recipient, status, photo, rating.
--  * Price: drop-off 1 = the normal price (D120 incl. 4 km, D20 per km);
--    each extra drop-off = D75 + D20 per km from the drop-off before it, rounded to D5.
--  * The sender pays the whole trip: online now, or in cash at the pickup. The whole price is on
--    drop-off 1; the others have price 0 and count as paid when drop-off 1 is paid.
--  * Refused when the trip is longer than 1.5 x the distance to the furthest drop-off + 2 km.
--  * One offer, one rider. Drop-offs one at a time, in order; undelivered parcels go back at the end
--    (return charge = half of that drop-off's part of the price).
--
-- Normal deliveries (one drop-off) work exactly as before. Nothing in your data is deleted.
-- Supabase may show its "destructive operation" warning: this file replaces some triggers and one
-- rule (index) that allowed only one accepted delivery per rider. That is expected – choose Run.
-- The last lines run a complete test trip and undo it again; the result must say OK on every line.

begin;

do $$
begin
  if public.spectrum_fare(5) <> 140 then
    raise exception 'Please run SQL 045 (new prices) first, then run this file again';
  end if;
end $$;

-- 1. Columns ------------------------------------------------------------------

alter table public.deliveries add column if not exists trip_id uuid;             -- same for all drop-offs of one booking
alter table public.deliveries add column if not exists trip_stop smallint;       -- 1, 2, 3 (order of the ride)
alter table public.deliveries add column if not exists trip_leg_fee_gmd numeric; -- this drop-off's part of the price
alter table public.delivery_offers add column if not exists trip_stop smallint;  -- copied from the delivery

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'deliveries_trip_complete'
                   and conrelid = 'public.deliveries'::regclass) then
    alter table public.deliveries add constraint deliveries_trip_complete check (
      (trip_id is null and trip_stop is null and trip_leg_fee_gmd is null)
      or (trip_id is not null and trip_stop between 1 and 3 and trip_stop is not null and trip_leg_fee_gmd >= 0
          and trip_leg_fee_gmd is not null));
  end if;
end $$;
create unique index if not exists deliveries_trip_stop_key on public.deliveries (trip_id, trip_stop) where trip_id is not null;

-- The old rule "one accepted delivery per rider" becomes "one accepted trip per rider":
-- a rider may hold drop-offs 1, 2 and 3 of the SAME trip (checked by spectrum_offer_trip below).
create unique index if not exists one_active_stop_per_rider
  on public.delivery_offers (rider_id, (coalesce(trip_stop, 1))) where status = 'accepted';
do $$
declare
  x record;
begin
  for x in
    select c.relname, pg_get_indexdef(i.indexrelid) as def
      from pg_index i
      join pg_class c on c.oid = i.indexrelid
     where i.indrelid = 'public.delivery_offers'::regclass
       and i.indisunique and i.indpred is not null and i.indnkeyatts = 1
       and i.indkey[0] = (select a.attnum from pg_attribute a
                           where a.attrelid = i.indrelid and a.attname = 'rider_id')
  loop
    if to_regclass('public.spectrum_backups') is not null then
      insert into public.spectrum_backups (name, definition) values (x.relname || ' (before SQL 046)', x.def);
    end if;
    execute format('drop index public.%I', x.relname);
  end loop;
end $$;

-- 2. Small helpers (phones cannot call these) -----------------------------------

-- Drop-off 1 of the trip (for a normal delivery: the delivery itself).
create or replace function public.spectrum_trip_lead(p_delivery uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select coalesce((select l.id from public.deliveries d
                     join public.deliveries l on l.trip_id = d.trip_id and l.trip_stop = 1
                    where d.id = p_delivery), p_delivery);
$$;

-- Until the parcels are collected everything concerns the whole trip (drop-off 1); after that, one drop-off.
create or replace function public.spectrum_trip_target(p_delivery uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select case when exists (select 1 from public.deliveries d where d.id = p_delivery and d.trip_stop > 1
                              and d.status in ('submitted', 'assigned', 'heading_to_pickup'))
              then public.spectrum_trip_lead(p_delivery) else p_delivery end;
$$;

-- The drop-off that must be finished before this one can start (null = go ahead).
create or replace function public.spectrum_trip_blocker(p_delivery uuid)
returns int language sql stable security definer set search_path = '' as $$
  select t.trip_stop::int
    from public.deliveries d
    join public.deliveries t on t.trip_id = d.trip_id and t.id <> d.id
   where d.id = p_delivery and d.return_started_at is null
     and t.status in ('collected', 'on_the_way') and t.return_started_at is null
     and (t.trip_stop < d.trip_stop or t.status = 'on_the_way')
   order by t.trip_stop limit 1;
$$;

-- What the rider does next in this trip (null = nothing left, or a normal delivery).
create or replace function public.spectrum_trip_next(p_delivery uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select t.id
    from public.deliveries d
    join public.deliveries t on t.trip_id = d.trip_id and t.id <> d.id
   where d.id = p_delivery and t.status in ('collected', 'on_the_way')
   order by (t.return_started_at is not null), t.trip_stop limit 1;
$$;

create or replace function public.spectrum_trip_next_text(p_delivery uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when t.return_started_at is not null then
                -- Still parcels to deliver? Then this is never reached (they come first).
                case when d.return_started_at is not null and d.status <> 'delivered' then null
                     else 'take the parcel for ' || t.recipient_name || ' back to the sender' end
              else format('deliver drop-off %s to %s', t.trip_stop,
                     concat_ws(' ', t.recipient_name, '(' || public.spectrum_area(t.destination_label) || ')')) end
    from public.deliveries d
    join public.deliveries t on t.id = public.spectrum_trip_next(d.id)
   where d.id = p_delivery;
$$;

-- The whole trip in one answer (null for a normal delivery). p_names = false: before a rider has
-- accepted, only the places – no names or phone numbers.
create or replace function public.spectrum_trip_json(p_delivery uuid, p_names boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
      'trip_id', d.trip_id, 'stop', d.trip_stop, 'leg_fee_gmd', d.trip_leg_fee_gmd,
      'count', count(*),
      'lead_id', (array_agg(t.id) filter (where t.trip_stop = 1))[1],
      'total_gmd', max(t.estimated_fee_gmd) filter (where t.trip_stop = 1),
      'total_km', sum(t.estimated_km),
      'finished', bool_and(t.status in ('delivered', 'cancelled')),
      -- The one the rider works on now: next to deliver first, parcels to take back last.
      'current_id', (array_agg(t.id order by (t.return_started_at is not null), t.trip_stop)
                      filter (where t.status not in ('delivered', 'cancelled')))[1],
      'stops', jsonb_agg(jsonb_build_object(
          'delivery_id', t.id, 'reference', t.reference, 'stop', t.trip_stop, 'status', t.status,
          'label', t.destination_label, 'lat', t.destination_lat, 'lng', t.destination_lng,
          'landmarks', t.destination_landmarks, 'leg_km', t.estimated_km, 'leg_fee_gmd', t.trip_leg_fee_gmd,
          'parcel_size', t.parcel_size, 'fragile', t.fragile,
          'delivered_at', t.delivered_at, 'handover_type', t.handover_type,
          'return_started_at', t.return_started_at, 'return_fee_gmd', t.return_fee_gmd)
        || case when p_names then jsonb_build_object(
          'recipient_name', t.recipient_name, 'recipient_phones', to_jsonb(t.recipient_phones)) else '{}'::jsonb end
        order by t.trip_stop))
    from public.deliveries d
    join public.deliveries t on t.trip_id = d.trip_id
   where d.id = p_delivery
   group by d.id;
$$;

-- 3. Price and booking ------------------------------------------------------------

-- One drop-off's part of the price. Drop-off 1: normal price. Drop-offs 2–3: D75 + D20 per km from the one before.
create or replace function public.spectrum_trip_leg_fare(p_stop int, p_km numeric)
returns numeric language sql immutable set search_path = '' as $$
  select case when p_stop = 1 then public.spectrum_fare(p_km)
              else round((75 + greatest(p_km, 0) * 20) / 5) * 5 end;
$$;

create or replace function public.spectrum_trip_fare(p_legs numeric[])
returns numeric language sql immutable set search_path = '' as $$
  select sum(public.spectrum_trip_leg_fare(l.n::int, l.km)) from unnest(p_legs) with ordinality l(km, n);
$$;

-- Checks the places and distances of a trip and works out the price. Used for the price shown in the
-- app AND for the booking itself, so they are always the same.
-- p: { pickup_lat, pickup_lng, stops: [ { destination_lat, destination_lng, leg_km, direct_km }, … ] }
--    stops are in the order of the ride; leg_km = road distance from the place before;
--    direct_km = road distance straight from the pickup (for the "different directions" rule).
create or replace function public.spectrum_trip_price(p jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_n int;
  s jsonb;
  i int;
  v_plat float8 := (p->>'pickup_lat')::float8;
  v_plng float8 := (p->>'pickup_lng')::float8;
  v_lat float8;
  v_lng float8;
  v_from_lat float8;
  v_from_lng float8;
  v_line float8;
  v_km numeric;
  v_direct numeric;
  v_total numeric := 0;      -- km so far
  v_far numeric := 0;        -- furthest drop-off, by road from the pickup
  v_fees numeric[] := '{}';
  v_kms numeric[] := '{}';
begin
  if p->'stops' is null or jsonb_typeof(p->'stops') <> 'array' then
    raise exception 'Please add the drop-offs';
  end if;
  v_n := jsonb_array_length(p->'stops');
  if v_n < 2 or v_n > 3 then
    raise exception 'A booking with several drop-offs has 2 or 3 drop-offs';
  end if;
  if v_plat is null or v_plng is null then
    raise exception 'The pickup needs a position on the map. Please choose it again.';
  end if;
  if not (v_plat between 13.0 and 13.9 and v_plng between -16.9 and -13.7) then
    raise exception 'Pickup is outside The Gambia';
  end if;
  v_from_lat := v_plat;
  v_from_lng := v_plng;

  for i in 1..v_n loop
    s := p->'stops'->(i - 1);
    v_lat := (s->>'destination_lat')::float8;
    v_lng := (s->>'destination_lng')::float8;
    if v_lat is null or v_lng is null then
      raise exception 'Drop-off % needs a position on the map. Please choose it again.', i;
    end if;
    if not (v_lat between 13.0 and 13.9 and v_lng between -16.9 and -13.7) then
      raise exception 'Drop-off % is outside The Gambia', i;
    end if;
    if public.spectrum_km(v_plat, v_plng, v_lat, v_lng) < 0.05 then
      raise exception 'Drop-off % is the same place as the pickup. Please check it on the map.', i;
    end if;

    -- Distances from the phone must be believable (same rule as a normal booking).
    v_km := round((s->>'leg_km')::numeric, 2);
    v_line := public.spectrum_km(v_from_lat, v_from_lng, v_lat, v_lng);
    if v_km is null or v_km < 0 or v_km > 200 or v_km < v_line * 0.9 - 0.2 or v_km > v_line * 3 + 2 then
      raise exception 'The distance could not be confirmed. Please go back and get a new price.';
    end if;
    v_total := v_total + v_km;
    v_direct := case when i = 1 then v_km else round((s->>'direct_km')::numeric, 2) end;
    v_line := public.spectrum_km(v_plat, v_plng, v_lat, v_lng);
    if v_direct is null or v_direct < v_line * 0.9 - 0.2 or v_direct > v_line * 3 + 2 then
      raise exception 'The distance could not be confirmed. Please go back and get a new price.';
    end if;
    -- Going straight there is never longer than going there past the other drop-offs.
    v_far := greatest(v_far, least(v_direct, v_total));

    v_fees := v_fees || public.spectrum_trip_leg_fare(i, v_km);
    v_kms := v_kms || v_km;
    v_from_lat := v_lat;
    v_from_lng := v_lng;
  end loop;

  if v_total > v_far * 1.5 + 2 then
    raise exception 'These places are in different directions – please book them separately';
  end if;
  return jsonb_build_object('total_gmd', public.spectrum_trip_fare(v_kms), 'total_km', v_total,
                            'leg_fees_gmd', to_jsonb(v_fees), 'leg_kms', to_jsonb(v_kms));
end;
$$;

-- App: the price of a trip before booking (or a clear reason why it cannot be one booking).
create or replace function public.trip_quote(p jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in to send a delivery'; end if;
  return public.spectrum_trip_price(p);
end;
$$;

-- App: book a trip. p = the places as for trip_quote, plus:
--   trip_id (made by the phone; sending the same booking twice does not book twice),
--   sender_name, sender_phones, pickup_label, pickup_landmarks, parcel_size, fragile, no_prohibited_items,
--   payment_method, payment_timing, scheduled_for, fee_gmd (the total the customer saw);
--   each stop also: recipient_name, recipient_phones, destination_label, destination_landmarks,
--   and (only if different) parcel_size, fragile.
create or replace function public.create_trip(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_trip uuid := coalesce(nullif(p->>'trip_id', '')::uuid, gen_random_uuid());
  v_price jsonb;
  v_total numeric;
  v_method text := p->>'payment_method';
  v_timing text := p->>'payment_timing';
  v_owner uuid;
  s jsonb;
  i int;
  v_id uuid;
begin
  if v_uid is null then raise exception 'Please sign in to send a delivery'; end if;

  -- The same booking sent again (bad connection): give the saved one back.
  perform pg_advisory_xact_lock(hashtextextended(v_trip::text, 46));
  select customer_id into v_owner from public.deliveries where trip_id = v_trip and trip_stop = 1;
  if found then
    if v_owner is distinct from v_uid then raise exception 'Please start the booking again'; end if;
    return public.spectrum_trip_json((select id from public.deliveries where trip_id = v_trip and trip_stop = 1), true);
  end if;

  if coalesce(btrim(p->>'sender_name'), '') = '' then raise exception 'Sender and recipient names are required'; end if;
  if coalesce(btrim(p->>'pickup_label'), '') = '' then raise exception 'Pickup and destination are required'; end if;
  if not (coalesce(v_method, '') = 'Cash' and coalesce(v_timing, '') = 'Pay at pickup')
     and not (coalesce(v_method, '') in ('Mobile Money', 'Bank Card') and coalesce(v_timing, '') = 'Pay now') then
    raise exception 'With several drop-offs the sender pays the whole trip: online now, or in cash at the pickup';
  end if;

  v_price := public.spectrum_trip_price(p);
  v_total := (v_price->>'total_gmd')::numeric;
  if (p->>'fee_gmd')::numeric is distinct from v_total then
    raise exception 'The price could not be confirmed (expected D%). Please go back and get a new price.', v_total;
  end if;

  for i in 1..jsonb_array_length(p->'stops') loop
    s := p->'stops'->(i - 1);
    if coalesce(btrim(s->>'recipient_name'), '') = '' then
      raise exception 'Enter the recipient''s name for drop-off %', i;
    end if;
    if coalesce(btrim(s->>'destination_label'), '') = '' then
      raise exception 'Choose the place for drop-off %', i;
    end if;
    insert into public.deliveries (
      trip_id, trip_stop, trip_leg_fee_gmd, reference, customer_id,
      sender_name, recipient_name, sender_phones, recipient_phones,
      pickup_label, pickup_lat, pickup_lng, pickup_landmarks,
      destination_label, destination_lat, destination_lng, destination_landmarks,
      parcel_size, fragile, no_prohibited_items_confirmed,
      estimated_km, estimated_fee_gmd, quoted_fee_gmd, tip_gmd,
      payment_timing_preference, payment_method_preference, payment_timing, payer, scheduled_for
    ) values (
      v_trip, i, (v_price->'leg_fees_gmd'->>(i - 1))::numeric, public.spectrum_new_reference(), v_uid,
      btrim(p->>'sender_name'), btrim(s->>'recipient_name'),
      array(select jsonb_array_elements_text(coalesce(p->'sender_phones', '[]'::jsonb))),
      array(select jsonb_array_elements_text(coalesce(s->'recipient_phones', '[]'::jsonb))),
      btrim(p->>'pickup_label'), (p->>'pickup_lat')::float8, (p->>'pickup_lng')::float8, nullif(btrim(p->>'pickup_landmarks'), ''),
      btrim(s->>'destination_label'), (s->>'destination_lat')::float8, (s->>'destination_lng')::float8,
      nullif(btrim(s->>'destination_landmarks'), ''),
      coalesce(nullif(s->>'parcel_size', ''), nullif(p->>'parcel_size', '')),
      coalesce((s->>'fragile')::boolean, (p->>'fragile')::boolean, false),
      coalesce((p->>'no_prohibited_items')::boolean, false),
      (v_price->'leg_kms'->>(i - 1))::numeric,
      case when i = 1 then v_total else 0 end, case when i = 1 then v_total else 0 end, 0,
      v_timing, v_method,
      (case when v_timing = 'Pay now' then 'immediately' else 'upon_pickup' end)::public.spectrum_payment_timing,
      'customer'::public.spectrum_payer, (p->>'scheduled_for')::timestamptz
    ) returning id into v_id;
    perform public.spectrum_log_event(v_id, 'created', null, 'submitted',
      jsonb_build_object('source', 'app', 'trip_id', v_trip, 'drop_off', i));
  end loop;
  return public.spectrum_trip_json(v_id, true);
end;
$$;

-- (from SQL 0020)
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
  -- Several drop-offs: create_trip has already checked the distances and the price.
  if new.trip_id is not null then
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

-- 4. Keeping the drop-offs of a trip together ------------------------------------------

-- Until the parcels are collected, drop-offs 2–3 follow drop-off 1: rider found, on the way, arrived,
-- paid, collected, cancelled, taken back, pickup corrected … whatever caused the change.
create or replace function public.spectrum_trip_sync()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.status in ('submitted', 'assigned', 'heading_to_pickup') then
    update public.deliveries
       set status = new.status, heading_at = new.heading_at, collected_at = new.collected_at,
           cancelled_at = new.cancelled_at, arrived_pickup_at = new.arrived_pickup_at,
           pickup_no_show_at = new.pickup_no_show_at,
           dispatch_round = new.dispatch_round, dispatch_search_from = new.dispatch_search_from,
           scheduled_for = new.scheduled_for,
           pickup_lat = new.pickup_lat, pickup_lng = new.pickup_lng, pickup_label = new.pickup_label,
           pickup_landmarks = new.pickup_landmarks,
           payment_status = new.payment_status, paid_at = new.paid_at, paid_via = new.paid_via,
           final_paid_gmd = case when new.payment_status = 'paid' then 0 else final_paid_gmd end,
           payment_method_preference = new.payment_method_preference,
           payment_timing_preference = new.payment_timing_preference,
           updated_at = now()
     where trip_id = new.trip_id and trip_stop > 1
       and status in ('submitted', 'assigned', 'heading_to_pickup');
  end if;
  return null;
end;
$$;
drop trigger if exists deliveries_trip_sync on public.deliveries;
create trigger deliveries_trip_sync
  after update on public.deliveries
  for each row when (new.trip_id is not null and new.trip_stop = 1)
  execute function public.spectrum_trip_sync();

-- Offers: remember the drop-off number, and never two different jobs for one rider.
create or replace function public.spectrum_offer_trip()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_trip uuid;
begin
  select trip_id, trip_stop into v_trip, new.trip_stop from public.deliveries where id = new.delivery_id;
  if new.status = 'accepted' and exists (
       select 1 from public.delivery_offers o
         join public.deliveries d on d.id = o.delivery_id
        where o.rider_id = new.rider_id and o.status = 'accepted' and o.id <> new.id
          and (v_trip is null or d.trip_id is distinct from v_trip)) then
    raise exception 'This rider already has a delivery';
  end if;
  return new;
end;
$$;
drop trigger if exists delivery_offers_trip on public.delivery_offers;
create trigger delivery_offers_trip
  before insert or update of status on public.delivery_offers
  for each row execute function public.spectrum_offer_trip();

-- Accepting drop-off 1 gives the rider the whole trip; losing it before collection takes it all back.
create or replace function public.spectrum_offer_trip_follow()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  select * into d from public.deliveries where id = new.delivery_id;
  if new.status = 'accepted' and old.status is distinct from 'accepted' then
    insert into public.delivery_offers (delivery_id, rider_id, status, offered_at, decided_at, expires_at, dispatch_round)
    select t.id, new.rider_id, 'accepted', new.offered_at, new.decided_at, new.expires_at, new.dispatch_round
      from public.deliveries t
     where t.trip_id = d.trip_id and t.trip_stop > 1
     order by t.trip_stop;
  elsif old.status = 'accepted' and new.status in ('released', 'withdrawn')
        and d.status in ('submitted', 'assigned', 'heading_to_pickup') then
    update public.delivery_offers o
       set status = new.status, released_at = new.released_at
      from public.deliveries t
     where t.id = o.delivery_id and t.trip_id = d.trip_id and t.trip_stop > 1
       and o.rider_id = new.rider_id and o.status = 'accepted';
  end if;
  return null;
end;
$$;
drop trigger if exists delivery_offers_trip_follow on public.delivery_offers;
create trigger delivery_offers_trip_follow
  after update of status on public.delivery_offers
  for each row when (new.trip_stop = 1)
  execute function public.spectrum_offer_trip_follow();

-- 5. Finding a rider ----------------------------------------------------------------
-- (from SQL 0018)
create or replace function public.spectrum_dispatch_tick()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  d record;
  r record;
begin
  -- Only one phone runs the engine at a time; the others simply skip.
  if not pg_try_advisory_xact_lock(726001) then
    return;
  end if;

  -- Offers that ran out of time (120 seconds).
  update public.delivery_offers
     set status = 'expired', decided_at = now()
   where status = 'pending'
     and coalesce(expires_at, offered_at + interval '120 seconds') <= now();

  -- Riders stay online until they tap "Go offline" or sign out (no time limit).
  -- A rider who does not answer an offer simply loses it after 120 seconds.

  for d in
    select x.*
      from public.deliveries x
     where x.status = 'submitted'
       -- Several drop-offs: one offer for the whole trip (drop-off 1).
       and coalesce(x.trip_stop, 1) = 1
       and now() >= public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at)
       and now() <  public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at)
                    + interval '15 minutes'
       and not exists (select 1 from public.delivery_offers o
                        where o.delivery_id = x.id and o.status in ('pending', 'accepted'))
     order by x.submitted_at
     limit 20
  loop
    select q.user_id, q.km
      into r
      from (
        select rd.user_id,
               public.spectrum_km(rd.last_lat, rd.last_lng, d.pickup_lat, d.pickup_lng) as km
          from public.riders rd
         where rd.is_online
           and rd.approved_at is not null
           and rd.suspended_at is null
           and rd.last_lat is not null
           and rd.user_id is distinct from d.customer_id
           and exists (select 1 from public.user_roles ur
                        where ur.user_id = rd.user_id and ur.role = 'rider')
           -- Pilot: one delivery (or one offer) per rider at a time.
           and not exists (select 1 from public.delivery_offers o
                            where o.rider_id = rd.user_id and o.status in ('pending', 'accepted'))
           -- Not a rider who already declined or missed this booking in this round.
           and not exists (select 1 from public.delivery_offers o
                            where o.rider_id = rd.user_id and o.delivery_id = d.id
                              and o.dispatch_round = d.dispatch_round)
      ) q
     -- About 30 minutes from the pickup at most (km x 1.35 road factor at 30 km/h).
     where q.km is null or q.km * 2.7 <= 30
     order by q.km nulls last
     limit 1;

    if found then
      insert into public.delivery_offers
        (delivery_id, rider_id, status, offered_at, expires_at, dispatch_round, distance_km, eta_minutes)
      values
        (d.id, r.user_id, 'pending', now(), now() + interval '120 seconds', d.dispatch_round,
         round((r.km * 1.35)::numeric, 2), round((r.km * 2.7)::numeric, 1));
      perform public.spectrum_log_event(d.id, 'offer_sent', null, null,
        jsonb_build_object('rider_id', r.user_id, 'round', d.dispatch_round));
    end if;
  end loop;
end;
$$;

-- (from SQL 0001)
create or replace function public.spectrum_search_state(p_delivery uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when d.status <> 'submitted' then d.status::text
    when exists (select 1 from public.delivery_offers o
                  where o.delivery_id = d.id and o.status = 'pending') then 'offering'
    when now() < public.spectrum_search_from(d.dispatch_search_from, d.scheduled_for, d.submitted_at)
      then 'scheduled'
    when now() < public.spectrum_search_from(d.dispatch_search_from, d.scheduled_for, d.submitted_at)
                 + interval '15 minutes' then 'searching'
    else 'no_rider'
  end
  from public.deliveries d
  where d.id = public.spectrum_trip_target(p_delivery);
$$;

-- 6. The rider ----------------------------------------------------------------------
-- (from SQL 0034)
create or replace function public.spectrum_rider_delivery_json(p_delivery uuid, p_offer uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
      'offer_id', o.id, 'offer_status', o.status, 'delivery_id', d.id, 'accepted_at', o.decided_at,
      'reference', d.reference, 'status', d.status,
      'sender_name', d.sender_name, 'sender_phones', to_jsonb(d.sender_phones),
      'recipient_name', d.recipient_name, 'recipient_phones', to_jsonb(d.recipient_phones),
      'pickup_label', d.pickup_label, 'pickup_lat', d.pickup_lat, 'pickup_lng', d.pickup_lng,
      'pickup_landmarks', d.pickup_landmarks,
      'destination_label', d.destination_label, 'destination_lat', d.destination_lat,
      'destination_lng', d.destination_lng, 'destination_landmarks', d.destination_landmarks,
      'parcel_size', d.parcel_size, 'fragile', d.fragile,
      'estimated_km', d.estimated_km, 'fee_gmd', d.estimated_fee_gmd,
      -- Several drop-offs: each drop-off earns its own part of the trip price.
      'rider_earnings_gmd', public.spectrum_rider_share(o.rider_id, case
          when d.trip_id is null then d.estimated_fee_gmd
          when d.handover_type = 'returned' then coalesce(d.return_fee_gmd, 0)
          else d.trip_leg_fee_gmd end),
      'payment_method', d.payment_method_preference,
      'payment_timing', public.spectrum_timing(d.payment_timing_preference),
      'payment_status', d.payment_status, 'paid_at', d.paid_at, 'paid_via', d.paid_via,
      'paid_so_far_gmd', coalesce(d.final_paid_gmd, 0), 'balance_gmd', public.spectrum_balance(d),
      'fare_status', d.fare_status, 'fare_new_fee', d.fare_new_fee, 'fare_old_fee', d.fare_old_fee, 'fare_kind', d.fare_kind,
      'change_due_gmd', d.change_due_gmd,
      'scheduled_for', d.scheduled_for, 'submitted_at', d.submitted_at,
      'heading_at', d.heading_at, 'collected_at', d.collected_at,
      'delivery_started_at', d.delivery_started_at, 'delivered_at', d.delivered_at,
      'cancelled_at', d.cancelled_at,
      'recipient_absent_at', d.recipient_absent_at, 'return_started_at', d.return_started_at,
      'return_fee_gmd', d.return_fee_gmd, 'handover_type', d.handover_type, 'handover_name', d.handover_name,
      'delivery_photo_path', d.delivery_photo_path, 'customer_rating', d.customer_rating,
      'rating_comment', d.rating_comment)
      || case when d.trip_id is null then '{}'::jsonb else jsonb_build_object(
           'trip', public.spectrum_trip_json(d.id, true),
           'trip_earnings_gmd', (select public.spectrum_rider_share(o.rider_id, l.estimated_fee_gmd)
                                   from public.deliveries l where l.trip_id = d.trip_id and l.trip_stop = 1)) end
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;

-- (from SQL 0012)
create or replace function public.spectrum_rider_state(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.riders;
  v_offer jsonb;
  v_active jsonb;
  v_accepted integer;
  v_answered integer;
begin
  select * into v_r from public.riders where user_id = p_uid;

  select jsonb_build_object(
      'offer_id', o.id,
      'seconds_left', greatest(0, floor(extract(epoch from (o.expires_at - now()))))::integer,
      'reference', d.reference,
      'pickup_label', d.pickup_label, 'pickup_lat', d.pickup_lat, 'pickup_lng', d.pickup_lng,
      'pickup_landmarks', d.pickup_landmarks,
      'destination_label', d.destination_label, 'destination_lat', d.destination_lat,
      'destination_lng', d.destination_lng, 'destination_landmarks', d.destination_landmarks,
      'parcel_size', d.parcel_size, 'fragile', d.fragile,
      'estimated_km', case when d.trip_id is null then d.estimated_km
                           else (select sum(t.estimated_km) from public.deliveries t where t.trip_id = d.trip_id) end,
      'fee_gmd', d.estimated_fee_gmd,
      -- Several drop-offs: the places (no names or phone numbers before accepting).
      'trip', public.spectrum_trip_json(d.id, false),
      'rider_earnings_gmd', public.spectrum_rider_share(o.rider_id, d.estimated_fee_gmd),
      'payment_method', d.payment_method_preference,
      'payment_timing', public.spectrum_timing(d.payment_timing_preference),
      'payment_status', d.payment_status,
      'distance_km', o.distance_km, 'eta_minutes', o.eta_minutes,
      'scheduled_for', d.scheduled_for)
    into v_offer
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.rider_id = p_uid and o.status = 'pending' and o.expires_at > now()
   order by o.offered_at
   limit 1;

  select public.spectrum_rider_delivery_json(o.delivery_id, o.id)
    into v_active
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.rider_id = p_uid and o.status = 'accepted'
   -- Several drop-offs: the next one to deliver; parcels to take back come last.
   order by (d.return_started_at is not null), coalesce(d.trip_stop, 1), o.decided_at desc
   limit 1;

  select count(*) filter (where o.status in ('accepted', 'completed', 'released')),
         count(*) filter (where o.status in ('accepted', 'completed', 'released', 'rejected', 'expired'))
    into v_accepted, v_answered
    from public.delivery_offers o
   where o.rider_id = p_uid and o.offered_at > now() - interval '30 days' and coalesce(o.trip_stop, 1) = 1;

  return jsonb_build_object(
    'online', coalesce(v_r.is_online, false),
    'online_since', v_r.online_since,
    'offer', v_offer,
    'active', v_active,
    'accepted_30d', coalesce(v_accepted, 0),
    'answered_30d', coalesce(v_answered, 0));
end;
$$;

-- (from SQL 0014)
create or replace function public.rider_advance(p_delivery uuid, p_to text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_o public.delivery_offers;
  v_d public.deliveries;
  v_timing text;
  v_expected text;
  v_first int;
  v_stops int;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  select * into v_o from public.delivery_offers
   where delivery_id = p_delivery and rider_id = v_uid and status = 'accepted'
   for update;
  if not found then
    raise exception 'This delivery is no longer yours. Please contact Dispatch';
  end if;
  select * into v_d from public.deliveries where id = p_delivery for update;
  v_timing := public.spectrum_timing(v_d.payment_timing_preference);

  v_expected := case v_d.status::text
    when 'assigned' then 'heading_to_pickup'
    when 'heading_to_pickup' then 'collected'
    when 'collected' then 'on_the_way'
    when 'on_the_way' then 'delivered'
    else null end;
  if v_expected is null or p_to is distinct from v_expected then
    return jsonb_build_object('ok', false, 'message', 'This step is not possible now. Please refresh',
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;

  -- Several drop-offs: one at a time, in order.
  if p_to = 'on_the_way' then
    v_first := public.spectrum_trip_blocker(p_delivery);
    if v_first is not null then
      return jsonb_build_object('ok', false, 'message', format('Finish drop-off %s first', v_first),
        'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
    end if;
  end if;
  -- Handing over needs the proof-of-delivery photo: use rider_complete.
  if p_to = 'delivered' then
    return jsonb_build_object('ok', false, 'message', 'Take the proof-of-delivery photo to finish',
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;
  if p_to = 'collected' and v_timing in ('Pay now', 'Pay at pickup') and v_d.payment_status <> 'paid' then
    return jsonb_build_object('ok', false, 'message',
      case when v_d.payment_method_preference = 'Cash'
        then 'Collect the cash and tap "Confirm cash received" before taking the parcel'
        else 'The payment has not been confirmed yet. Do not collect the parcel until it shows as paid' end,
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;
  if p_to = 'delivered' and v_d.payment_status <> 'paid' then
    return jsonb_build_object('ok', false, 'message',
      case when v_d.payment_method_preference = 'Cash'
        then 'Collect the cash and tap "Confirm cash received" before handing over the parcel'
        else 'The payment has not been confirmed yet. Do not hand over the parcel until it shows as paid' end,
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;

  update public.deliveries
     set status = p_to::public.delivery_status,
         heading_at = case when p_to = 'heading_to_pickup' then now() else heading_at end,
         collected_at = case when p_to = 'collected' then now() else collected_at end,
         delivery_started_at = case when p_to = 'on_the_way' then now() else delivery_started_at end,
         delivered_at = case when p_to = 'delivered' then now() else delivered_at end,
         updated_at = now()
   where id = p_delivery;
  if p_to = 'delivered' then
    -- The rider is free for the next delivery.
    update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  end if;
  perform public.spectrum_log_event(p_delivery, 'stage', v_d.status, p_to::public.delivery_status,
    jsonb_build_object('rider_id', v_uid));
  perform public.spectrum_dispatch_tick();
  select count(*) into v_stops from public.deliveries where trip_id = v_d.trip_id;
  return jsonb_build_object('ok', true, 'message', case p_to
      when 'heading_to_pickup' then 'On your way to the pickup'
      when 'collected' then case when v_stops > 1 then format('%s parcels collected', v_stops) else 'Parcel collected' end
      when 'on_the_way' then 'On your way to the recipient'
      else 'Delivered. Well done!' end,
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- (from SQL 0034)
create or replace function public.rider_confirm_cash(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_o public.delivery_offers;
  v_d public.deliveries;
  v_timing text;
  v_balance boolean;
begin
  -- Several drop-offs: money and rider search belong to the whole trip (kept on drop-off 1).
  p_delivery := public.spectrum_trip_lead(p_delivery);
  select * into v_o from public.delivery_offers
   where delivery_id = p_delivery and rider_id = v_uid and status = 'accepted' for update;
  if not found then raise exception 'This delivery is no longer yours. Please contact Dispatch'; end if;
  select * into v_d from public.deliveries where id = p_delivery for update;
  v_timing := public.spectrum_timing(v_d.payment_timing_preference);
  v_balance := coalesce(v_d.final_paid_gmd, 0) > 0;
  if v_d.payment_method_preference is distinct from 'Cash' then raise exception 'This delivery is not paid in cash'; end if;
  if v_d.payment_status = 'paid' then
    return jsonb_build_object('ok', true, 'message', 'Already paid',
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;
  if v_balance then
    if v_d.status <> 'on_the_way' then raise exception 'Collect the balance at the drop-off'; end if;
  elsif v_timing = 'Pay at pickup' and v_d.status not in ('assigned', 'heading_to_pickup') then
    raise exception 'Cash for this delivery is collected at the pickup';
  elsif v_timing = 'Pay at delivery' and v_d.status <> 'on_the_way' then
    raise exception 'Cash for this delivery is collected at the destination';
  end if;
  update public.deliveries
     set payment_status = 'paid', paid_at = now(), paid_via = 'cash',
         final_paid_gmd = estimated_fee_gmd, updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'cash_received', null, null,
    jsonb_build_object('rider_id', v_uid, 'amount', v_d.estimated_fee_gmd - coalesce(v_d.final_paid_gmd, 0)));
  return jsonb_build_object('ok', true, 'message', 'Cash received',
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- (from SQL 0023)
create or replace function public.rider_arrived(p_delivery uuid, p_lat double precision, p_lng double precision)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_km double precision;
  v_at_pickup boolean;
  v_until text;
  v_test boolean := public.spectrum_test_mode();
  v_first int;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  if auth.uid() is null or not public.spectrum_is_my_delivery(p_delivery) then
    raise exception 'This is not your delivery';
  end if;
  if (p_lat is null or p_lng is null) and not v_test then
    raise exception 'Your location is not available. Turn on location and try again';
  end if;
  select * into d from public.deliveries where id = p_delivery for update;
  if p_lat is not null and p_lng is not null then
    update public.riders set last_lat = p_lat, last_lng = p_lng, last_seen_at = now() where user_id = auth.uid();
  end if;

  if d.status in ('assigned', 'heading_to_pickup') then
    v_at_pickup := true;
    v_km := public.spectrum_km(p_lat, p_lng, d.pickup_lat, d.pickup_lng);
  elsif d.status in ('collected', 'on_the_way') then
    v_at_pickup := false;
    v_first := public.spectrum_trip_blocker(p_delivery);
    if v_first is not null then
      return jsonb_build_object('ok', false, 'message', format('Finish drop-off %s first', v_first));
    end if;
    v_km := public.spectrum_km(p_lat, p_lng, d.destination_lat, d.destination_lng);
  else
    raise exception 'This delivery is not active';
  end if;

  if not v_test and (v_km is null or v_km > 0.15) then
    return jsonb_build_object('ok', false, 'message',
      format('You are about %s m from the %s. "Arrived" works within 150 m.',
             round(coalesce(v_km, 0) * 1000), case when v_at_pickup then 'pickup' else 'destination' end));
  end if;

  if v_at_pickup then
    update public.deliveries set arrived_pickup_at = coalesce(arrived_pickup_at, now()), updated_at = now()
     where id = p_delivery returning * into d;
    v_until := to_char(d.arrived_pickup_at + interval '10 minutes', 'HH24:MI');
    perform public.spectrum_log_event(p_delivery, 'rider_arrived_pickup', d.status, d.status,
      jsonb_build_object('test_mode', v_test, 'metres', round(coalesce(v_km, -1) * 1000)));
    perform public.spectrum_push(d.customer_id, 'Your rider has arrived',
      format('%s · Waiting for you until %s (10 minutes, free).', d.reference, v_until),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  else
    update public.deliveries set arrived_drop_at = coalesce(arrived_drop_at, now()), updated_at = now()
     where id = p_delivery returning * into d;
    v_until := to_char(d.arrived_drop_at + interval '10 minutes', 'HH24:MI');
    perform public.spectrum_log_event(p_delivery, 'rider_arrived_destination', d.status, d.status,
      jsonb_build_object('test_mode', v_test, 'metres', round(coalesce(v_km, -1) * 1000)));
    perform public.spectrum_push(d.customer_id, 'Your rider is at the destination',
      format('%s · Handing over to the recipient now.', d.reference),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  end if;
  return jsonb_build_object('ok', true,
    'message', case when v_test then 'Arrived (test mode: location not checked).'
                    else 'Arrived. The 10-minute waiting time has started.' end,
    'wait_until', v_until);
end;
$$;

-- (from SQL 0021)
create or replace function public.rider_pickup_no_show(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  if auth.uid() is null or not public.spectrum_is_my_delivery(p_delivery) then
    raise exception 'This is not your delivery';
  end if;
  select * into d from public.deliveries where id = p_delivery for update;
  if d.status not in ('assigned', 'heading_to_pickup') then
    raise exception 'Only before the parcel is collected';
  end if;
  if d.arrived_pickup_at is null then
    raise exception 'Tap "Arrived" at the pickup first';
  end if;
  if now() < d.arrived_pickup_at + interval '10 minutes' then
    raise exception 'You can leave after %', to_char(d.arrived_pickup_at + interval '10 minutes', 'HH24:MI');
  end if;
  update public.delivery_offers set status = 'released', released_at = now()
   where delivery_id = p_delivery and status = 'accepted';
  update public.deliveries set status = 'cancelled', cancelled_at = now(), pickup_no_show_at = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'pickup_no_show', d.status, 'cancelled',
    jsonb_build_object('reason', 'Sender did not come within 10 minutes'));
  perform public.spectrum_push(d.customer_id, 'Delivery cancelled',
    format('%s · The rider waited 10 minutes at the pickup and had to leave. No charge. You can book again.', d.reference),
    jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  return jsonb_build_object('ok', true, 'message', 'Recorded as a no-show. You are free for the next delivery.');
end;
$$;

-- (from SQL 0014)
create or replace function public.rider_start_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  v_d public.deliveries;
begin
  select * into v_d from public.deliveries where id = p_delivery for update;
  if v_d.status <> 'on_the_way' or v_d.recipient_absent_at is null then
    raise exception 'First tap "Recipient not available" and try to reach them';
  end if;
  if v_d.recipient_absent_at > now() - interval '10 minutes' then
    raise exception 'Please wait the full 10 minutes and keep trying to reach the recipient';
  end if;
  update public.deliveries
     set return_started_at = coalesce(return_started_at, now()),
         return_fee_gmd = coalesce(return_fee_gmd, round(coalesce(trip_leg_fee_gmd, estimated_fee_gmd, 0) / 2)),
         updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'return_started', null, null, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'message',
    coalesce('Keep this parcel. First ' || public.spectrum_trip_next_text(p_delivery) || ', then take it back to the sender',
             'Take the parcel back to the sender'),
    'next', public.spectrum_trip_next(p_delivery),
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- (from SQL 0014)
create or replace function public.rider_complete(p_delivery uuid, p_photo text, p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  v_d public.deliveries;
  v_type text := coalesce(p->>'type', 'recipient');
begin
  select * into v_d from public.deliveries where id = p_delivery for update;
  if v_d.status <> 'on_the_way' then raise exception 'Start the delivery to the recipient first'; end if;
  if coalesce(btrim(p_photo), '') = '' or p_photo not like p_delivery::text || '/%' then
    raise exception 'Please take the proof-of-delivery photo';
  end if;
  if v_type = 'returned' then
    if v_d.return_started_at is null then raise exception 'The return has not been started'; end if;
    if exists (select 1 from public.deliveries t where t.trip_id = v_d.trip_id and t.id <> v_d.id
                 and t.status in ('collected', 'on_the_way') and t.return_started_at is null) then
      raise exception 'Deliver the other drop-offs first, then take this parcel back to the sender';
    end if;
  elsif v_d.return_started_at is not null then
    raise exception 'This parcel is being returned to the sender';
  elsif v_type = 'someone_else' then
    if coalesce(btrim(p->>'name'), '') = '' or coalesce(btrim(p->>'relationship'), '') = ''
       or coalesce(btrim(p->>'phone'), '') = '' or coalesce(btrim(p->>'how'), '') = '' then
      raise exception 'Enter the name, relationship and phone of the person, and how the recipient agreed';
    end if;
  elsif v_type <> 'recipient' then
    raise exception 'Unknown handover';
  end if;
  if v_type <> 'returned' and v_d.payment_status <> 'paid' then
    raise exception 'The delivery must be paid before the parcel is handed over';
  end if;

  update public.deliveries
     set status = 'delivered', delivered_at = now(), delivery_photo_path = p_photo,
         handover_type = v_type,
         handover_name = case when v_type = 'someone_else' then left(btrim(p->>'name'), 120) end,
         handover_relationship = case when v_type = 'someone_else' then left(btrim(p->>'relationship'), 80) end,
         handover_phone = case when v_type = 'someone_else' then left(btrim(p->>'phone'), 40) end,
         handover_how = case when v_type = 'someone_else' then left(btrim(p->>'how'), 40) end,
         returned_at = case when v_type = 'returned' then now() end,
         updated_at = now()
   where id = p_delivery;
  update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  perform public.spectrum_log_event(p_delivery, case when v_type = 'returned' then 'returned' else 'delivered' end,
    'on_the_way', 'delivered', jsonb_build_object('handover', v_type));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true,
    'message', case when v_type = 'returned' then 'Parcel returned to the sender' else 'Delivered. Well done!' end
      || coalesce(' Next: ' || public.spectrum_trip_next_text(p_delivery) || '.', ''),
    'next', public.spectrum_trip_next(p_delivery),
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- (from SQL 0045)
create or replace function public.rider_change_address(p_delivery uuid, p_kind text, p_lat double precision,
    p_lng double precision, p_km numeric, p_label text, p_reason text default 'wrong_address')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_pickup boolean := p_kind = 'pickup';
  v_line double precision;
  v_moved numeric;
  v_fee numeric;
  v_where text := case when p_kind = 'pickup' then 'pickup' else 'drop-off' end;
  v_why text;
  v_from public.deliveries;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  if not public.spectrum_is_my_delivery(p_delivery) then raise exception 'This is not your delivery'; end if;
  select * into d from public.deliveries where id = p_delivery for update;
  if d.return_started_at is not null
     or (v_pickup and d.status not in ('assigned', 'heading_to_pickup'))
     or (not v_pickup and d.status not in ('collected', 'on_the_way')) then
    raise exception 'The % address can only be changed %', v_where,
      case when v_pickup then 'before the parcel is collected' else 'while you are taking the parcel to the recipient' end;
  end if;
  if d.fare_status = 'awaiting_customer' then raise exception 'Still waiting for the customer to answer the last change'; end if;
  if p_lat is null or p_lng is null or not (p_lat between 12.9 and 14.0 and p_lng between -17.0 and -13.5) then
    raise exception 'The new % must be in The Gambia', v_where;
  end if;
  -- Several drop-offs: a place can only be corrected within 1 km, and the price stays the same.
  -- p_km = road distance from the stop before it (drop-off 1: from the pickup).
  if d.trip_id is not null then
    select * into v_from from public.deliveries where trip_id = d.trip_id and trip_stop = d.trip_stop - 1;
    v_line := case when v_pickup then public.spectrum_km(p_lat, p_lng, d.destination_lat, d.destination_lng)
                   else public.spectrum_km(coalesce(v_from.destination_lat, d.pickup_lat),
                                           coalesce(v_from.destination_lng, d.pickup_lng), p_lat, p_lng) end;
    if p_km is null or p_km < 0 or p_km > 200 or p_km < v_line * 0.9 - 0.2 or p_km > v_line * 3 + 2 then
      raise exception 'The distance could not be confirmed. Please try again';
    end if;
    if (case when v_pickup then public.spectrum_km(d.pickup_lat, d.pickup_lng, p_lat, p_lng)
             else public.spectrum_km(d.destination_lat, d.destination_lng, p_lat, p_lng) end) > 1.0
       or abs(p_km - d.estimated_km) > 1.0 then
      raise exception 'With several drop-offs a place can only be corrected within 1 km. Use the booked place, or ask Dispatch to book the new place separately';
    end if;
    update public.deliveries
       set fare_old_fee = d.estimated_fee_gmd, fare_new_fee = d.estimated_fee_gmd, fare_new_km = d.estimated_km,
           fare_new_lat = p_lat, fare_new_lng = p_lng, fare_new_label = nullif(left(btrim(coalesce(p_label, '')), 200), ''),
           fare_at = now(), fare_kind = case when v_pickup then 'pickup' else 'drop' end,
           fare_reason = case when p_reason in ('recipient_request', 'sender_request') then p_reason else 'wrong_address' end
     where id = d.id;
    perform public.spectrum_apply_new_fare(d.id);
    update public.deliveries set fare_status = 'applied' where id = d.id;
    perform public.spectrum_push(d.customer_id, initcap(v_where) || ' address corrected',
      format('%s · The place was corrected. The price stays the same.', d.reference),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    return jsonb_build_object('ok', true, 'message', format('New %s saved. The price stays the same.', v_where));
  end if;
  v_line := case when v_pickup then public.spectrum_km(p_lat, p_lng, d.destination_lat, d.destination_lng)
                 else public.spectrum_km(d.pickup_lat, d.pickup_lng, p_lat, p_lng) end;
  if p_km is null or p_km < 0 or p_km > 200 or p_km < v_line * 0.9 - 0.2 or p_km > v_line * 3 + 2 then
    raise exception 'The distance could not be confirmed. Please try again';
  end if;
  -- How far the right place is from the booked one (settlement names are too big to tell).
  v_moved := round((case when v_pickup then public.spectrum_km(d.pickup_lat, d.pickup_lng, p_lat, p_lng)
                         else public.spectrum_km(d.destination_lat, d.destination_lng, p_lat, p_lng) end)::numeric, 1);
  v_why := case when p_reason = 'recipient_request' then 'The recipient asked for another place'
                when p_reason = 'sender_request' then 'The sender asked for another pickup place'
                else format('The booked %s address was not correct', v_where) end
           || format(' – the right place is about %s km from the booked one', v_moved);
  v_fee := public.spectrum_fare(p_km);
  update public.deliveries
     set fare_old_fee = d.estimated_fee_gmd, fare_new_fee = v_fee, fare_new_km = round(p_km, 1),
         fare_new_lat = p_lat, fare_new_lng = p_lng, fare_new_label = nullif(left(btrim(coalesce(p_label, '')), 200), ''),
         fare_at = now(), fare_kind = case when v_pickup then 'pickup' else 'drop' end,
         fare_moved_km = v_moved,
         fare_reason = case when p_reason in ('recipient_request', 'sender_request') then p_reason else 'wrong_address' end
   where id = d.id;

  if abs(p_km - coalesce(d.estimated_km, p_km)) <= 1.0 or v_fee = d.estimated_fee_gmd then
    -- Small change: same price, just the corrected place.
    update public.deliveries set fare_new_fee = d.estimated_fee_gmd, fare_new_km = coalesce(d.estimated_km, round(p_km, 1)) where id = d.id;
    perform public.spectrum_apply_new_fare(d.id);
    update public.deliveries set fare_status = 'applied' where id = d.id;
    perform public.spectrum_push(d.customer_id, initcap(v_where) || ' address corrected',
      format('%s · %s. The price stays D%s.', d.reference, v_why, d.estimated_fee_gmd),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    return jsonb_build_object('ok', true, 'message', format('New %s saved. The price stays D%s.', v_where, d.estimated_fee_gmd));
  end if;

  if v_fee > d.estimated_fee_gmd then
    update public.deliveries set fare_status = 'awaiting_customer' where id = d.id;
    perform public.spectrum_push(d.customer_id, initcap(v_where) || ' address changed – approve the new price',
      format('%s · %s. New price D%s instead of D%s. Tap to approve or decline.',
        d.reference, v_why, v_fee, d.estimated_fee_gmd),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id, 'action', 'fare'));
    return jsonb_build_object('ok', true, 'message',
      format('New price D%s sent to the customer. Wait for their answer before going there.', v_fee));
  end if;

  perform public.spectrum_apply_new_fare(d.id);
  return jsonb_build_object('ok', true, 'message', format('New %s saved. The price went down to D%s.', v_where, v_fee));
end;
$$;

-- (from SQL 0031)
create or replace function public.spectrum_rider_moved()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_name text;
  v_cash boolean;
  v_timing text;
  v_last timestamptz;
begin
  if new.last_lat is null or new.last_lng is null then return null; end if;
  select x.* into d from public.deliveries x
    join public.delivery_offers o on o.delivery_id = x.id and o.rider_id = new.user_id and o.status = 'accepted'
   where x.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way')
   -- Several drop-offs: only the next one to deliver.
   order by (x.return_started_at is not null), coalesce(x.trip_stop, 1), o.offered_at desc limit 1;
  if found then
    v_name := public.spectrum_rider_first_name(new.user_id);
    v_cash := d.payment_method_preference = 'Cash' and d.payment_status is distinct from 'paid';
    v_timing := public.spectrum_timing(d.payment_timing_preference);
    if d.status in ('assigned', 'heading_to_pickup') and d.near_pickup_told_at is null and d.arrived_pickup_at is null
       and public.spectrum_km(new.last_lat, new.last_lng, d.pickup_lat, d.pickup_lng) <= 0.5 then
      update public.deliveries set near_pickup_told_at = now() where id = d.id;
      perform public.spectrum_push(d.customer_id, 'Arriving soon',
        format('%s · %s is nearby and will be at the pickup in a moment.%s', d.reference, v_name,
          case when v_cash and v_timing = 'Pay at pickup'
               then format(' Cash payment: please have D%s ready – the exact amount if you can.', d.estimated_fee_gmd) else '' end),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    elsif d.status in ('collected', 'on_the_way') and d.near_drop_told_at is null and d.arrived_drop_at is null
       and d.return_started_at is null
       and public.spectrum_km(new.last_lat, new.last_lng, d.destination_lat, d.destination_lng) <= 0.5 then
      update public.deliveries set near_drop_told_at = now() where id = d.id;
      perform public.spectrum_push(d.customer_id, 'Arriving soon',
        format('%s · %s is nearby with the parcel. Please let the recipient know.%s', d.reference, v_name,
          case when v_cash and v_timing = 'Pay at delivery'
               then format(' Cash payment at drop-off: D%s – the exact amount if possible.', d.estimated_fee_gmd) else '' end),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    end if;
  end if;

  select (value #>> '{}')::timestamptz into v_last from public.app_settings where key = 'rating_sweep_at';
  if v_last is null or v_last < now() - interval '1 minute' then
    insert into public.app_settings (key, value) values ('rating_sweep_at', to_jsonb(now()))
      on conflict (key) do update set value = excluded.value, updated_at = now();
    perform public.spectrum_rating_reminders();
  end if;
  return null;
exception when others then
  return null; -- never block a rider's location update
end;
$$;

-- (from SQL 0016)
create or replace function public.spectrum_rider_money(p_rider uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with done as (
    select d.*, o.rider_id
      from public.delivery_offers o
      join public.deliveries d on d.id = o.delivery_id
     where o.rider_id = p_rider and o.status in ('accepted', 'completed')
  ), sums as (
    select
      coalesce((select sum(coalesce(final_paid_gmd, estimated_fee_gmd)) from done where paid_via = 'cash'), 0) as cash_collected,
      coalesce((select sum(public.spectrum_rider_share(p_rider,
                  case when handover_type = 'returned' then coalesce(return_fee_gmd, 0) else coalesce(trip_leg_fee_gmd, estimated_fee_gmd) end))
                  from done where status = 'delivered'), 0) as earned,
      coalesce((select sum(amount_gmd) from public.cash_handins where rider_id = p_rider), 0) as handed_in,
      coalesce((select sum(amount_gmd) from public.rider_payouts where rider_id = p_rider), 0) as paid_out
  )
  select jsonb_build_object(
    'rider_id', p_rider,
    'cash_collected', s.cash_collected, 'handed_in', s.handed_in,
    'cash_to_hand_in', greatest(0, s.cash_collected - s.handed_in),
    'earned', s.earned, 'paid_out', s.paid_out,
    'owed', greatest(0, s.earned - s.paid_out),
    'history', coalesce((select jsonb_agg(h order by h->>'at' desc) from (
        select jsonb_build_object('kind', 'handin', 'amount', c.amount_gmd, 'note', c.note, 'at', c.created_at) as h
          from public.cash_handins c where c.rider_id = p_rider
        union all
        select jsonb_build_object('kind', 'payout', 'amount', p.amount_gmd, 'method', p.method,
                                  'reference', p.reference, 'note', p.note, 'at', p.created_at)
          from public.rider_payouts p where p.rider_id = p_rider
      ) x), '[]'::jsonb))
  from sums s;
$$;

-- (from SQL 0015)
create or replace function public.rider_overview()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_list jsonb;
  v_stats jsonb;
begin
  select coalesce(jsonb_agg(public.spectrum_rider_delivery_json(o.delivery_id, o.id) order by o.offered_at desc), '[]'::jsonb)
    into v_list
    from (select * from public.delivery_offers
           where rider_id = v_uid and status in ('accepted', 'completed', 'released')
           order by offered_at desc limit 200) o;

  select jsonb_build_object(
      'offered_today', count(*) filter (where o.offered_at >= date_trunc('day', now())),
      'accepted_today', count(*) filter (where o.offered_at >= date_trunc('day', now())
                                          and o.status in ('accepted', 'completed', 'released')),
      'offered_30d', count(*) filter (where o.status in ('accepted', 'completed', 'released', 'rejected', 'expired')),
      'accepted_30d', count(*) filter (where o.status in ('accepted', 'completed', 'released')),
      'declined_30d', count(*) filter (where o.status = 'rejected'),
      'missed_30d', count(*) filter (where o.status = 'expired'),
      'avg_rating', (select round(avg(d.customer_rating)::numeric, 1)
                       from public.delivery_offers x join public.deliveries d on d.id = x.delivery_id
                      where x.rider_id = v_uid and x.status = 'completed' and d.customer_rating is not null),
      'ratings', (select count(*)
                    from public.delivery_offers x join public.deliveries d on d.id = x.delivery_id
                   where x.rider_id = v_uid and x.status = 'completed' and d.customer_rating is not null))
    into v_stats
    from public.delivery_offers o
   where o.rider_id = v_uid and o.offered_at > now() - interval '30 days' and coalesce(o.trip_stop, 1) = 1;

  return jsonb_build_object('deliveries', v_list, 'stats', v_stats);
end;
$$;

-- 7. The customer --------------------------------------------------------------------
-- (from SQL 0001)
create or replace function public.customer_cancel_delivery(p_delivery uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.deliveries;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  if auth.uid() is null then
    raise exception 'Please sign in';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'Please choose a reason';
  end if;
  select * into v_d from public.deliveries
   where id = p_delivery and customer_id = auth.uid()
   for update;
  if not found then
    raise exception 'Delivery not found';
  end if;
  if v_d.status = 'cancelled' then
    return jsonb_build_object('ok', true, 'message', 'This delivery is already cancelled');
  end if;
  if v_d.status not in ('submitted', 'assigned', 'heading_to_pickup') then
    raise exception 'The parcel has already been collected, so this delivery can no longer be cancelled in the app. Please contact SmileYobu Dispatch';
  end if;
  update public.delivery_offers
     set status = 'withdrawn', decided_at = now(), rejection_reason = 'Customer cancelled'
   where delivery_id = p_delivery and status = 'pending';
  update public.delivery_offers
     set status = 'released', released_at = now()
   where delivery_id = p_delivery and status = 'accepted';
  update public.deliveries
     set status = 'cancelled', cancelled_at = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'cancelled_by_customer', v_d.status, 'cancelled',
    jsonb_build_object('reason', left(btrim(p_reason), 300)));
  return jsonb_build_object('ok', true, 'message', 'Delivery cancelled');
end;
$$;

-- (from SQL 0021)
create or replace function public.customer_find_another_rider(p_delivery uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid() for update;
  if not found then raise exception 'Delivery not found'; end if;
  if d.status not in ('assigned', 'heading_to_pickup') then
    raise exception 'A new rider can only be found before the parcel is collected';
  end if;
  if d.arrived_pickup_at is not null then
    raise exception 'Your rider has already arrived at the pickup';
  end if;
  update public.delivery_offers set status = 'released', released_at = now()
   where delivery_id = p_delivery and status = 'accepted';
  update public.deliveries set status = 'submitted', dispatch_search_from = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'customer_new_rider', d.status, 'submitted',
    jsonb_build_object('reason', left(coalesce(btrim(p_reason), 'Rider not getting closer'), 300), 'check', true));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message', 'Looking for another rider now.');
end;
$$;

-- (from SQL 0026)
create or replace function public.customer_change_payment(p_delivery uuid, p_method text, p_timing text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_rider uuid;
  v_label text;
begin
  -- Several drop-offs: money and rider search belong to the whole trip (kept on drop-off 1).
  p_delivery := public.spectrum_trip_lead(p_delivery);
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  if p_timing = 'Pay at drop-off' then p_timing := 'Pay at delivery'; end if;
  if p_method not in ('Cash', 'Mobile Money', 'Bank Card') then raise exception 'Choose Cash, Mobile Money or Bank Card'; end if;
  if p_timing not in ('Pay now', 'Pay at pickup', 'Pay at delivery') then raise exception 'Choose when you will pay'; end if;
  if p_method = 'Cash' and p_timing = 'Pay now' then
    raise exception 'Cash is paid to the rider. Choose Pay at pickup or Pay at drop-off';
  end if;

  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid() for update;
  if not found then raise exception 'Delivery not found'; end if;
  if d.trip_id is not null and not ((p_method = 'Cash' and p_timing = 'Pay at pickup')
                                    or (p_method <> 'Cash' and p_timing = 'Pay now')) then
    raise exception 'With several drop-offs the sender pays the whole trip: online now, or in cash at the pickup';
  end if;
  if d.status in ('cancelled', 'delivered') then raise exception 'This delivery is already finished'; end if;
  if d.payment_status = 'paid' then raise exception 'This delivery is already paid, so the payment cannot be changed'; end if;
  if p_timing = 'Pay at pickup' and d.status in ('collected', 'on_the_way') then
    raise exception 'The parcel has already been collected. Choose Pay now or Pay at drop-off';
  end if;
  if d.payment_method_preference = p_method
     and public.spectrum_timing(d.payment_timing_preference) = p_timing then
    return jsonb_build_object('ok', true, 'message', 'Nothing has changed');
  end if;

  update public.deliveries
     set payment_method_preference = p_method, payment_timing_preference = p_timing, updated_at = now()
   where id = d.id;
  -- An unfinished Modem Pay checkout is set aside (if it is still paid, it still counts).
  update public.payments set status = 'replaced' where delivery_id = d.id and status = 'pending';

  v_label := p_method || ' · ' || case p_timing when 'Pay at delivery' then 'Pay at drop-off' else p_timing end;
  perform public.spectrum_log_event(d.id, 'payment_changed_by_customer', d.status, d.status,
    jsonb_build_object('from', d.payment_method_preference || ' · ' || public.spectrum_timing(d.payment_timing_preference),
                       'to', v_label));

  select o.rider_id into v_rider from public.delivery_offers o
   where o.delivery_id = d.id and o.status = 'accepted' order by o.offered_at desc limit 1;
  if v_rider is not null then
    perform public.spectrum_push(v_rider, 'Payment changed',
      format('%s · The customer will now pay: %s.', d.reference, v_label),
      jsonb_build_object('kind', 'rider', 'delivery_id', d.id));
  end if;
  return jsonb_build_object('ok', true, 'message', 'Payment changed to ' || v_label);
end;
$$;

-- (from SQL 0034)
create or replace function public.customer_payment(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries; p public.payments;
begin
  -- Several drop-offs: money and rider search belong to the whole trip (kept on drop-off 1).
  p_delivery := public.spectrum_trip_lead(p_delivery);
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid();
  if not found then raise exception 'Delivery not found'; end if;
  select * into p from public.payments where delivery_id = d.id order by created_at desc limit 1;
  return jsonb_build_object(
    'method', d.payment_method_preference,
    'timing', public.spectrum_timing(d.payment_timing_preference),
    'amount', public.spectrum_balance(d),
    'total', d.estimated_fee_gmd,
    'paid_so_far', coalesce(d.final_paid_gmd, 0),
    'status', d.status,
    'payment_status', d.payment_status,
    'paid_via', d.paid_via, 'paid_at', d.paid_at,
    'refund_status', d.refund_status, 'refunded_at', d.refunded_at,
    'change_due', case when d.trip_id is null then d.change_due_gmd
                       else (select sum(t.change_due_gmd) from public.deliveries t where t.trip_id = d.trip_id) end,
    'trip', public.spectrum_trip_json(d.id, true),
    'fare', case when d.fare_status is null then null else jsonb_build_object(
      'status', d.fare_status, 'old_fee', d.fare_old_fee, 'new_fee', d.fare_new_fee,
      'new_km', d.fare_new_km, 'new_label', d.fare_new_label, 'reason', d.fare_reason,
      'kind', coalesce(d.fare_kind, 'drop'), 'moved_km', d.fare_moved_km) end,
    'attempt', case when p.id is null then null else jsonb_build_object(
      'status', p.status, 'test_mode', p.test_mode, 'paid_with', p.paid_with,
      'refund_message', p.refund_message, 'created_at', p.created_at) end);
end;
$$;

-- (from SQL 0014)
create or replace function public.my_delivery_status(p_delivery uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not exists (select 1 from public.deliveries d
                  where d.id = p_delivery and d.customer_id = auth.uid()) then
    raise exception 'Delivery not found';
  end if;
  perform public.spectrum_dispatch_tick();
  select jsonb_build_object(
      'status', d.status,
      'trip', public.spectrum_trip_json(d.id, true),
      'search_state', public.spectrum_search_state(d.id),
      'payment_status', d.payment_status,
      'delivery_photo_path', d.delivery_photo_path,
      'handover_type', d.handover_type, 'handover_name', d.handover_name, 'handover_relationship', d.handover_relationship,
      'recipient_absent_at', d.recipient_absent_at, 'return_started_at', d.return_started_at,
      'returned_at', d.returned_at, 'return_fee_gmd', d.return_fee_gmd,
      'customer_rating', d.customer_rating,
      'paid_via', d.paid_via,
      'heading_at', d.heading_at, 'collected_at', d.collected_at,
      'delivery_started_at', d.delivery_started_at, 'delivered_at', d.delivered_at,
      -- First name only, for the rider's privacy.
      'rider_name', (select coalesce(nullif(btrim(rd.display_name), ''), split_part(btrim(p.full_name), ' ', 1))
                       from public.delivery_offers o
                       join public.profiles p on p.id = o.rider_id
                       join public.riders rd on rd.user_id = o.rider_id
                      where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                      order by o.offered_at desc
                      limit 1),
      -- Who is coming: name, photo, phone and motorbike (like a ride app).
      'rider', (select jsonb_build_object(
                   'name', coalesce(nullif(btrim(rd.display_name), ''), split_part(btrim(p.full_name), ' ', 1)),
                   'phone', p.phone, 'photo_url', rd.photo_url,
                   'plate', rd.vehicle_plate, 'colour', rd.vehicle_colour, 'model', rd.vehicle_model)
                  from public.delivery_offers o
                  join public.riders rd on rd.user_id = o.rider_id
                  join public.profiles p on p.id = o.rider_id
                 where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                 order by o.offered_at desc
                 limit 1),
      -- The rider's position, only while the delivery is under way.
      'rider_position', (select jsonb_build_object('lat', rd.last_lat, 'lng', rd.last_lng,
                                  'seconds_ago', floor(extract(epoch from (now() - rd.last_seen_at)))::integer)
                           from public.delivery_offers o
                           join public.riders rd on rd.user_id = o.rider_id
                          where o.delivery_id = d.id and o.status = 'accepted'
                            and d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way')
                            and rd.last_lat is not null
                          limit 1))
    into v_result
    from public.deliveries d
   where d.id = p_delivery;
  return v_result;
end;
$$;

-- (from SQL 0022)
create or replace function public.public_track(p_token text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  d public.deliveries;
  v jsonb;
begin
  if p_token is null or length(p_token) < 40 then return null; end if;
  select * into d from public.deliveries where share_token = p_token;
  if not found then return null; end if;
  if d.status in ('delivered', 'cancelled')
     and coalesce(d.updated_at, now()) < now() - interval '2 hours' then
    return jsonb_build_object('ended', true, 'status', d.status);
  end if;
  select jsonb_build_object(
      'reference', d.reference,
      'status', d.status,
      -- Several drop-offs: how many come before this one (no places or names of the others).
      'stops_before', case when d.trip_id is null or d.status in ('delivered', 'cancelled') then 0 else
          (select count(*) from public.deliveries t where t.trip_id = d.trip_id and t.trip_stop < d.trip_stop
              and t.status not in ('delivered', 'cancelled') and t.return_started_at is null) end,
      'arrived_pickup_at', d.arrived_pickup_at,
      'pickup', jsonb_build_object('lat', d.pickup_lat, 'lng', d.pickup_lng),
      'destination', jsonb_build_object('lat', d.destination_lat, 'lng', d.destination_lng),
      'rider', (select jsonb_build_object(
                  'name', coalesce(nullif(btrim(rd.display_name), ''), split_part(btrim(p.full_name), ' ', 1)),
                  'photo_url', rd.photo_url, 'plate', rd.vehicle_plate,
                  'colour', rd.vehicle_colour, 'model', rd.vehicle_model)
                  from public.delivery_offers o
                  join public.riders rd on rd.user_id = o.rider_id
                  join public.profiles p on p.id = o.rider_id
                 where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                 order by o.offered_at desc limit 1),
      'rider_position', (select jsonb_build_object('lat', rd.last_lat, 'lng', rd.last_lng,
                                  'seconds_ago', floor(extract(epoch from (now() - rd.last_seen_at)))::integer)
                           from public.delivery_offers o
                           join public.riders rd on rd.user_id = o.rider_id
                          where o.delivery_id = d.id and o.status = 'accepted'
                            and d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way')
                            and rd.last_lat is not null
                          limit 1),
      'now', now())
    into v;
  return v;
end;
$$;

-- (from SQL 0031)
create or replace function public.spectrum_rating_reminders()
returns void language plpgsql security definer set search_path = '' as $$
declare d record;
begin
  for d in
    select x.id, x.customer_id, x.reference,
           (select public.spectrum_rider_first_name(o.rider_id) from public.delivery_offers o
             where o.delivery_id = x.id and o.status in ('accepted', 'completed')
             order by o.offered_at desc limit 1) as rider
      from public.deliveries x
     where x.status = 'delivered' and x.customer_rating is null and x.rating_reminded_at is null
       and x.delivered_at between now() - interval '6 hours' and now() - interval '10 minutes'
       -- Several drop-offs: one reminder, after the last one.
       and (x.trip_id is null or not exists (select 1 from public.deliveries t where t.trip_id = x.trip_id and t.id <> x.id
              and (t.status not in ('delivered', 'cancelled') or t.rating_reminded_at is not null or t.customer_rating is not null
                   or (t.status = 'delivered' and (t.delivered_at, t.trip_stop) > (x.delivered_at, x.trip_stop)))))
     limit 50
  loop
    update public.deliveries set rating_reminded_at = now() where id = d.id;
    perform public.spectrum_push(d.customer_id, 'How was your delivery?',
      format('%s · How was your delivery with %s? Tap to rate.', d.reference, coalesce(d.rider, 'your rider')),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id, 'action', 'rate'));
  end loop;
end;
$$;

-- 8. Dispatch -------------------------------------------------------------------------
-- (from SQL 0015)
create or replace function public.dispatch_board()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_riders jsonb;
  v_deliveries jsonb;
begin
  perform public.spectrum_dispatch_tick();

  select coalesce(jsonb_agg(x.j order by x.ord, x.name), '[]'::jsonb)
    into v_riders
    from (
      select p.full_name as name,
             case when rd.is_online then 0 else 1 end as ord,
             jsonb_build_object(
               'user_id', rd.user_id, 'name', p.full_name, 'phone', p.phone,
               'online', rd.is_online, 'online_since', rd.online_since,
               'last_lat', rd.last_lat, 'last_lng', rd.last_lng,
               'seconds_since_seen', floor(extract(epoch from (now() - rd.last_seen_at)))::integer,
               'state', case
                 when rd.suspended_at is not null then 'suspended'
                 when exists (select 1 from public.delivery_offers o
                               where o.rider_id = rd.user_id and o.status = 'accepted') then 'on_delivery'
                 when not rd.is_online then 'offline'
                 when exists (select 1 from public.delivery_offers o
                               where o.rider_id = rd.user_id and o.status = 'pending') then 'offer'
                 when rd.last_seen_at is null or rd.last_seen_at < now() - interval '3 minutes' then 'no_signal'
                 else 'available' end,
               'current_reference', (select dl.reference
                                       from public.delivery_offers o
                                       join public.deliveries dl on dl.id = o.delivery_id
                                      where o.rider_id = rd.user_id and o.status in ('accepted', 'pending')
                                      order by o.offered_at desc, (dl.return_started_at is not null), coalesce(dl.trip_stop, 1)
                                      limit 1),
               'offered_today', (select count(*) from public.delivery_offers o
                                  where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1),
               'accepted_today', (select count(*) from public.delivery_offers o
                                   where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1
                                     and o.status in ('accepted', 'completed', 'released')),
               'declined_today', (select count(*) from public.delivery_offers o
                                   where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1
                                     and o.status = 'rejected'),
               'missed_today', (select count(*) from public.delivery_offers o
                                 where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1
                                   and o.status = 'expired'),
               'avg_rating', (select round(avg(dl.customer_rating)::numeric, 1)
                                from public.delivery_offers o join public.deliveries dl on dl.id = o.delivery_id
                               where o.rider_id = rd.user_id and o.status = 'completed' and dl.customer_rating is not null),
               'ratings', (select count(*)
                             from public.delivery_offers o join public.deliveries dl on dl.id = o.delivery_id
                            where o.rider_id = rd.user_id and o.status = 'completed' and dl.customer_rating is not null)) as j
        from public.riders rd
        join public.profiles p on p.id = rd.user_id
       where rd.approved_at is not null
         and exists (select 1 from public.user_roles ur
                      where ur.user_id = rd.user_id and ur.role = 'rider')
    ) x;

  select coalesce(jsonb_agg(y.j order by y.submitted_at desc), '[]'::jsonb)
    into v_deliveries
    from (
      select d.submitted_at,
             jsonb_build_object(
               'id', d.id, 'reference', d.reference, 'status', d.status,
               'sender_name', d.sender_name, 'recipient_name', d.recipient_name,
               'pickup_label', d.pickup_label, 'destination_label', d.destination_label,
               'submitted_at', d.submitted_at, 'scheduled_for', d.scheduled_for,
               'collected_at', d.collected_at, 'delivered_at', d.delivered_at, 'cancelled_at', d.cancelled_at,
               'trip', public.spectrum_trip_json(d.id, true),
               'fee_gmd', d.estimated_fee_gmd, 'customer_rating', d.customer_rating,
               'payment_method', d.payment_method_preference,
               'payment_timing', public.spectrum_timing(d.payment_timing_preference),
               'payment_status', d.payment_status, 'paid_via', d.paid_via,
               'search_state', public.spectrum_search_state(d.id),
               'round', d.dispatch_round,
               'rider_name', (select p.full_name
                                from public.delivery_offers o
                                join public.profiles p on p.id = o.rider_id
                               where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                               order by o.offered_at desc
                               limit 1),
               'last_offer', (select jsonb_build_object(
                                  'rider_name', p.full_name, 'status', o.status,
                                  'reason', o.rejection_reason,
                                  'seconds_left', greatest(0, floor(extract(epoch from (o.expires_at - now()))))::integer)
                                from public.delivery_offers o
                                join public.profiles p on p.id = o.rider_id
                               where o.delivery_id = d.id
                               order by o.offered_at desc
                               limit 1)) as j
        from public.deliveries d
       order by d.submitted_at desc
       limit 100
    ) y;

  return jsonb_build_object('riders', v_riders, 'deliveries', v_deliveries);
end;
$$;

-- (from SQL 0001)
create or replace function public.dispatch_search_again(p_delivery uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_d public.deliveries;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  select * into v_d from public.deliveries where id = p_delivery for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Booking not found');
  end if;
  if v_d.status <> 'submitted' then
    return jsonb_build_object('ok', false, 'message', 'This booking is not waiting for a rider');
  end if;
  if exists (select 1 from public.delivery_offers o
              where o.delivery_id = p_delivery and o.status = 'pending') then
    return jsonb_build_object('ok', false, 'message', 'An offer is with a rider right now. Please wait for the answer');
  end if;
  update public.deliveries
     set dispatch_round = dispatch_round + 1, dispatch_search_from = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'search_again', null, null,
    jsonb_build_object('round', v_d.dispatch_round + 1));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message',
    case public.spectrum_search_state(p_delivery)
      when 'offering' then 'Offer sent to the nearest rider'
      else 'Searching. No eligible rider is online right now' end);
end;
$$;

-- (from SQL 0001)
create or replace function public.dispatch_take_back(p_delivery uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_d public.deliveries;
begin
  -- Several drop-offs: until the parcels are collected, this is about the whole trip.
  p_delivery := public.spectrum_trip_target(p_delivery);
  select * into v_d from public.deliveries where id = p_delivery for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Booking not found');
  end if;
  if v_d.status not in ('assigned', 'heading_to_pickup') then
    return jsonb_build_object('ok', false, 'message', 'Only a delivery that has not been collected can be taken back');
  end if;
  update public.delivery_offers
     set status = 'released', released_at = now()
   where delivery_id = p_delivery and status = 'accepted';
  -- Same round: the rider it was taken from is not asked again.
  update public.deliveries
     set status = 'submitted', dispatch_search_from = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'taken_back', v_d.status, 'submitted', '{}'::jsonb);
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message', 'Taken back. Looking for another rider');
end;
$$;

-- (from SQL 0002)
create or replace function public.dispatch_confirm_payment(p_delivery uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_d public.deliveries;
begin
  -- Several drop-offs: money and rider search belong to the whole trip (kept on drop-off 1).
  p_delivery := public.spectrum_trip_lead(p_delivery);
  select * into v_d from public.deliveries where id = p_delivery for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Booking not found');
  end if;
  if v_d.payment_status = 'paid' then
    return jsonb_build_object('ok', false, 'message', 'Already paid');
  end if;
  if v_d.payment_method_preference = 'Cash' then
    return jsonb_build_object('ok', false, 'message', 'Cash is confirmed by the rider when it is in their hand');
  end if;
  update public.deliveries
     set payment_status = 'paid', paid_at = now(), paid_via = 'dispatch_test',
         final_paid_gmd = estimated_fee_gmd, updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'payment_confirmed_test', null, null, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'message', 'Payment marked as received (test)');
end;
$$;

-- (from SQL 0001)
create or replace function public.dispatch_cancel_delivery(p_delivery uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_d public.deliveries;
begin
  -- Several drop-offs: before collection the whole trip is cancelled, afterwards only this drop-off.
  perform 1 from public.deliveries where id = public.spectrum_trip_lead(p_delivery) for update;
  p_delivery := public.spectrum_trip_target(p_delivery);
  select * into v_d from public.deliveries where id = p_delivery for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Booking not found');
  end if;
  if v_d.status in ('delivered', 'cancelled') then
    return jsonb_build_object('ok', false, 'message', 'This booking is already finished');
  end if;
  if v_d.trip_id is not null and v_d.status in ('collected', 'on_the_way') then
    -- 'completed' (not 'released'): the rider keeps the other drop-offs and any cash stays on their account.
    update public.delivery_offers set status = 'completed', completed_at = now()
     where delivery_id = p_delivery and status = 'accepted';
    update public.deliveries
       set status = 'cancelled', cancelled_at = now(), updated_at = now(),
           change_due_gmd = case when return_started_at is null and payment_status = 'paid' then trip_leg_fee_gmd end
     where id = p_delivery;
    perform public.spectrum_log_event(p_delivery, 'cancelled_by_dispatch', v_d.status, 'cancelled',
      jsonb_build_object('reason', left(coalesce(btrim(p_reason), ''), 300), 'drop_off', v_d.trip_stop));
    return jsonb_build_object('ok', true, 'message', 'This drop-off is cancelled; the others continue.'
      || case when v_d.return_started_at is null then format(' Please return D%s to the customer.', v_d.trip_leg_fee_gmd) else '' end);
  end if;
  update public.delivery_offers
     set status = 'withdrawn', decided_at = now()
   where delivery_id = p_delivery and status = 'pending';
  update public.delivery_offers
     set status = 'released', released_at = now()
   where delivery_id = p_delivery and status = 'accepted';
  update public.deliveries
     set status = 'cancelled', cancelled_at = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'cancelled_by_dispatch', v_d.status, 'cancelled',
    jsonb_build_object('reason', left(coalesce(btrim(p_reason), ''), 300)));
  return jsonb_build_object('ok', true, 'message',
    case when v_d.trip_id is null then 'Booking cancelled' else 'Booking cancelled (all drop-offs)' end);
end;
$$;

-- 9. Refunds and notifications -----------------------------------------------------------
-- (from SQL 0024)
create or replace function public.spectrum_refund_on_cancel()
returns trigger language plpgsql security definer set search_path = '' as $$
declare p public.payments;
begin
  -- One drop-off of a trip cancelled after collection: the payment still covers the others,
  -- so nothing is refunded automatically (Dispatch returns that part, see change_due_gmd).
  if new.trip_id is not null and old.status in ('collected', 'on_the_way') then return null; end if;
  if new.status = 'cancelled' and old.status is distinct from 'cancelled' then
    for p in select * from public.payments where delivery_id = new.id and status = 'paid' loop
      update public.payments set status = 'refund_requested', refund_requested_at = now() where id = p.id;
      perform public.spectrum_request_refund(p.id);
    end loop;
    if found then
      update public.deliveries set refund_status = 'requested' where id = new.id;
      perform public.spectrum_push(new.customer_id, 'Refund on its way',
        format('%s was cancelled. Your payment is being refunded to the account you paid from.', new.reference),
        jsonb_build_object('kind', 'delivery', 'delivery_id', new.id));
    end if;
  end if;
  return null;
end;
$$;

-- (from SQL 0025)
create or replace function public.spectrum_tell_rider_cancelled()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_rider uuid;
  v_who text;
begin
  if new.status = 'cancelled' and old.status is distinct from 'cancelled'
     and old.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way') then
    -- Several drop-offs: one message for the whole trip (drop-off 1).
    if new.trip_stop > 1 and old.status in ('assigned', 'heading_to_pickup') then return null; end if;
    select o.rider_id into v_rider
      from public.delivery_offers o
     where o.delivery_id = new.id and (o.status in ('accepted', 'released') or (new.trip_id is not null and o.status = 'completed'))
     order by o.offered_at desc limit 1;
    -- The rider who cancelled it themselves (sender no-show) does not need telling.
    if v_rider is null or v_rider = auth.uid() then return null; end if;
    v_who := case when auth.uid() = new.customer_id then 'The customer cancelled'
                  else 'SmileYobu Dispatch cancelled' end;
    if new.trip_id is not null and old.status in ('collected', 'on_the_way') then
      perform public.spectrum_push(v_rider, 'Drop-off cancelled',
        format('%s %s. Do not deliver this parcel – ask Dispatch what to do with it.', v_who, new.reference),
        jsonb_build_object('kind', 'rider', 'delivery_id', new.id));
      return null;
    end if;
    perform public.spectrum_push(v_rider, 'Delivery cancelled',
      format('%s %s. Do not go to the pickup – you are free for a new delivery.', v_who, new.reference),
      jsonb_build_object('kind', 'rider', 'delivery_id', new.id));
  end if;
  return null;
exception when others then
  return null; -- never block a cancellation because a notification failed
end;
$$;

-- (from SQL 0017)
create or replace function public.spectrum_push_offer()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  if new.status = 'pending' then
    select * into d from public.deliveries where id = new.delivery_id;
    perform public.spectrum_push(new.rider_id, 'New delivery offer'
        || coalesce((select ' · ' || count(*) || ' drop-offs' from public.deliveries t where t.trip_id = d.trip_id having count(*) > 1), ''),
      'Earn D' || public.spectrum_rider_share(new.rider_id, d.estimated_fee_gmd)::text
        || ' · pickup ' || split_part(coalesce(d.pickup_label, ''), ',', 1) || ' · answer within 2 minutes',
      jsonb_build_object('kind', 'offer', 'delivery_id', d.id));
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- (from SQL 0017)
create or replace function public.spectrum_push_delivery()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_rider text;
  v_text text;
begin
  -- Several drop-offs: what concerns the whole trip is told once (from drop-off 1).
  if new.trip_stop > 1 and new.status is distinct from old.status
     and old.status in ('submitted', 'assigned', 'heading_to_pickup') then
    return new;
  end if;
  select coalesce(nullif(btrim(r.display_name), ''), split_part(btrim(p.full_name), ' ', 1)) into v_rider
    from public.delivery_offers o
    join public.riders r on r.user_id = o.rider_id
    join public.profiles p on p.id = o.rider_id
   where o.delivery_id = new.id and o.status in ('accepted', 'completed')
   order by o.offered_at desc limit 1;
  v_rider := coalesce(v_rider, 'Your rider');

  if new.status is distinct from old.status then
    v_text := case new.status::text
      when 'assigned' then v_rider || ' accepted your delivery.'
      when 'heading_to_pickup' then v_rider || ' is on the way to the pickup.'
      when 'collected' then v_rider || case when new.trip_id is null then ' has collected the parcel.' else ' has collected the parcels.' end
      when 'on_the_way' then v_rider || ' is on the way to ' || coalesce(new.recipient_name, 'the recipient') || '.'
      when 'delivered' then case when new.handover_type = 'returned' then 'Your parcel was returned to you.'
                                 else 'Delivered to ' || coalesce(new.recipient_name, 'the recipient') || '.' end
      -- Only when SmileYobu cancelled it (not the customer's own cancellation).
      when 'cancelled' then case when auth.uid() is distinct from new.customer_id
                                 then case when new.trip_id is not null and old.status in ('collected', 'on_the_way')
                                           then 'SmileYobu cancelled the drop-off to ' || coalesce(new.recipient_name, 'the recipient') || '.'
                                           else 'SmileYobu cancelled your delivery.' end end
      else null end;
  elsif new.recipient_absent_at is not null and old.recipient_absent_at is null then
    v_text := v_rider || ' cannot reach the recipient and is calling them.';
  end if;
  if v_text is not null then
    perform public.spectrum_push(new.customer_id, 'SmileYobu · ' || new.reference, v_text,
      jsonb_build_object('kind', 'delivery', 'delivery_id', new.id));
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- 10. Self-test: books a test trip, rides it, cancels another – and undoes everything ---------
create or replace function public.spectrum_trip_selftest()
returns table (item text, result text) language plpgsql security definer set search_path = '' as $$
declare
  v_customer uuid;
  v_rider uuid;
  v_step text := 'start';
  v_items text[] := '{}';
  v_error text;
  t jsonb;
  a jsonb;
  ids uuid[];
  i int;
  v_before numeric;
  v_booking jsonb := jsonb_build_object(
    'sender_name', 'SELF-TEST', 'pickup_label', 'Self-test pickup', 'pickup_lat', 13.4400, 'pickup_lng', -16.6800,
    'parcel_size', 'Small', 'no_prohibited_items', true, 'payment_method', 'Cash', 'payment_timing', 'Pay at pickup', 'fee_gmd', 330,
    'stops', jsonb_build_array(
      jsonb_build_object('recipient_name', 'Test One', 'destination_label', 'Test 1', 'destination_lat', 13.4130, 'destination_lng', -16.6800, 'leg_km', 4),
      jsonb_build_object('recipient_name', 'Test Two', 'destination_label', 'Test 2', 'destination_lat', 13.3990, 'destination_lng', -16.6800, 'leg_km', 2, 'direct_km', 6),
      jsonb_build_object('recipient_name', 'Test Three', 'destination_label', 'Test 3', 'destination_lat', 13.3920, 'destination_lng', -16.6800, 'leg_km', 1, 'direct_km', 7)));
begin
  begin
    v_step := 'Price 4 km + 2 km = D235';
    if public.spectrum_trip_fare(array[4, 2]) <> 235 then raise exception 'got D%', public.spectrum_trip_fare(array[4, 2]); end if;
    v_items := v_items || v_step;

    select r.user_id into v_rider from public.riders r
     where r.approved_at is not null and r.suspended_at is null
       and exists (select 1 from public.user_roles u where u.user_id = r.user_id and u.role = 'rider')
       and not exists (select 1 from public.delivery_offers o where o.rider_id = r.user_id and o.status in ('accepted', 'pending'))
     limit 1;
    select p.id into v_customer from public.profiles p where p.id is distinct from v_rider limit 1;
    if v_rider is null or v_customer is null then
      raise exception 'no free rider to test with (finish the open test delivery, then run the last line again)';
    end if;

    v_step := 'Booking with 3 drop-offs saved';
    perform set_config('request.jwt.claim.sub', v_customer::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_customer, 'role', 'authenticated')::text, true);
    t := public.create_trip(v_booking);
    select array_agg((x->>'delivery_id')::uuid order by (x->>'stop')::int) into ids from jsonb_array_elements(t->'stops') x;
    if cardinality(ids) <> 3 or (t->>'total_gmd')::numeric <> 330 then raise exception 'got %', t; end if;
    v_items := v_items || v_step;

    v_step := 'One rider gets the whole trip';
    delete from public.delivery_offers where delivery_id = any(ids);
    insert into public.delivery_offers (delivery_id, rider_id, status, expires_at)
    values (ids[1], v_rider, 'pending', now() + interval '2 minutes');
    perform set_config('request.jwt.claim.sub', v_rider::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_rider, 'role', 'authenticated')::text, true);
    v_before := (public.spectrum_rider_money(v_rider)->>'earned')::numeric;
    a := public.rider_respond_offer((select id from public.delivery_offers where delivery_id = ids[1]), true, null);
    if not (a->>'ok')::boolean or (select count(*) from public.delivery_offers where delivery_id = any(ids) and status = 'accepted') <> 3 then
      raise exception 'got %', a->>'message';
    end if;
    v_items := v_items || v_step;

    v_step := 'Cash for the trip taken at the pickup';
    perform public.rider_advance(ids[1], 'heading_to_pickup');
    perform public.rider_arrived(ids[1], 13.4400, -16.6800);
    perform public.rider_confirm_cash(ids[1]);
    a := public.rider_advance(ids[1], 'collected');
    if (select count(*) from public.deliveries where id = any(ids) and status = 'collected' and payment_status = 'paid') <> 3 then
      raise exception 'got %', a->>'message';
    end if;
    v_items := v_items || v_step;

    v_step := 'Drop-offs one at a time, in order';
    if (public.rider_advance(ids[2], 'on_the_way')->>'ok')::boolean then raise exception 'drop-off 2 started before drop-off 1'; end if;
    for i in 1..3 loop
      a := public.rider_advance(ids[i], 'on_the_way');
      if not (a->>'ok')::boolean then raise exception 'drop-off %: %', i, a->>'message'; end if;
      perform public.rider_arrived(ids[i], (t->'stops'->(i - 1)->>'lat')::float8, (t->'stops'->(i - 1)->>'lng')::float8);
      perform public.rider_complete(ids[i], ids[i]::text || '/test.jpg', '{"type":"recipient"}'::jsonb);
    end loop;
    if (select count(*) from public.deliveries where id = any(ids) and status = 'delivered') <> 3 then raise exception 'not all delivered'; end if;
    v_items := v_items || v_step;

    v_step := 'Rider earns their share of the whole trip';
    if (public.spectrum_rider_money(v_rider)->>'earned')::numeric - v_before <> public.spectrum_rider_share(v_rider, 330) then
      raise exception 'got D%', (public.spectrum_rider_money(v_rider)->>'earned')::numeric - v_before;
    end if;
    v_items := v_items || v_step;

    v_step := 'Cancelling before pickup cancels all drop-offs';
    perform set_config('request.jwt.claim.sub', v_customer::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_customer, 'role', 'authenticated')::text, true);
    t := public.create_trip(v_booking);
    perform public.customer_cancel_delivery((t->'stops'->1->>'delivery_id')::uuid, 'Self-test');
    if (select count(*) from public.deliveries where trip_id = (t->>'trip_id')::uuid and status = 'cancelled') <> 3 then
      raise exception 'not all cancelled';
    end if;
    v_items := v_items || v_step;
    raise exception using errcode = 'SYOK1', message = 'undo';
  exception
    when sqlstate 'SYOK1' then null;               -- everything above is undone
    when others then v_error := sqlerrm;           -- also undone
  end;
  return query select x, 'OK' from unnest(v_items) with ordinality u(x, n) order by n;
  if v_error is not null then
    return query select v_step, 'PROBLEM: ' || v_error;
  else
    return query select 'Test bookings left behind (must be 0)', count(*)::text from public.deliveries where sender_name = 'SELF-TEST';
  end if;
end;
$$;

-- 11. Who may call what -----------------------------------------------------------------
revoke all on function public.spectrum_trip_lead(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_trip_target(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_trip_blocker(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_trip_next(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_trip_next_text(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_trip_json(uuid, boolean) from public, anon, authenticated;
revoke all on function public.spectrum_trip_leg_fare(int, numeric) from public, anon, authenticated;
revoke all on function public.spectrum_trip_fare(numeric[]) from public, anon, authenticated;
revoke all on function public.spectrum_trip_price(jsonb) from public, anon, authenticated;
revoke all on function public.spectrum_trip_sync() from public, anon, authenticated;
revoke all on function public.spectrum_offer_trip() from public, anon, authenticated;
revoke all on function public.spectrum_offer_trip_follow() from public, anon, authenticated;
revoke all on function public.spectrum_trip_selftest() from public, anon, authenticated;
revoke all on function public.trip_quote(jsonb) from public, anon;
revoke all on function public.create_trip(jsonb) from public, anon;
grant execute on function public.trip_quote(jsonb) to authenticated;
grant execute on function public.create_trip(jsonb) to authenticated;

commit;

notify pgrst, 'reload schema';

-- Check: 8 lines, "OK" on the first 7 and 0 on the last. Nothing of the test is kept.
select * from public.spectrum_trip_selftest();
