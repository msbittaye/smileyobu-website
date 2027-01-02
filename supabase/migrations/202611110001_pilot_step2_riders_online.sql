-- SmileYobu pilot · Step 2: riders online and server offers.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- What it adds
--   * Riders can go online and share their position (only through secure functions).
--   * The server offers each waiting booking to the NEAREST eligible online rider.
--     The rider has 120 seconds. Decline or no answer -> the next nearest rider.
--     Riders more than about 30 minutes from the pickup are not offered.
--   * Accept / Decline are decided on the server (row locking: an expired or
--     withdrawn offer can never be accepted).
--   * Dispatch sees online riders, who each booking was offered to, and can
--     Search again, Take back a delivery from a rider, or Cancel a booking.
--
-- Pilot simplifications (agreed): one delivery per rider at a time; travel time is
-- estimated from straight-line distance (x 1.35, 30 km/h), the same as the app.
-- Nothing is deleted. Phones still cannot write to tables directly.

begin;

-- 1. New columns ------------------------------------------------------------

alter table public.riders
  add column if not exists is_online boolean not null default false,
  add column if not exists online_since timestamptz,
  add column if not exists last_lat double precision,
  add column if not exists last_lng double precision,
  add column if not exists last_seen_at timestamptz;

alter table public.delivery_offers
  add column if not exists expires_at timestamptz,
  add column if not exists dispatch_round integer not null default 1,
  add column if not exists distance_km numeric,
  add column if not exists eta_minutes numeric;

alter table public.deliveries
  add column if not exists dispatch_round integer not null default 1,
  add column if not exists dispatch_search_from timestamptz;

create index if not exists delivery_offers_pending_idx
  on public.delivery_offers (delivery_id) where status = 'pending';

-- 2. Internal helpers (phones cannot call these) -----------------------------

-- Straight-line distance in km between two points.
create or replace function public.spectrum_km(lat1 double precision, lng1 double precision,
                                              lat2 double precision, lng2 double precision)
returns double precision
language sql
immutable
set search_path = ''
as $$
  select 6371.0 * 2 * asin(sqrt(least(1.0,
    power(sin(radians(lat2 - lat1) / 2), 2)
    + cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2))));
$$;

-- When the search for a rider starts: now for normal bookings, 45 minutes before
-- the chosen time for scheduled ones, or when Dispatch tapped "Search again".
create or replace function public.spectrum_search_from(p_from timestamptz, p_scheduled timestamptz,
                                                       p_submitted timestamptz)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  select coalesce(p_from,
    case when p_scheduled is null then p_submitted else p_scheduled - interval '45 minutes' end);
$$;

-- History entry. A problem writing history must never block the real action.
create or replace function public.spectrum_log_event(p_delivery uuid, p_type text,
  p_from public.delivery_status, p_to public.delivery_status, p_details jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.delivery_events (delivery_id, actor_id, event_type, from_status, to_status, details)
  values (p_delivery, auth.uid(), p_type, p_from, p_to, coalesce(p_details, '{}'::jsonb));
exception when others then
  null;
end;
$$;

-- Where a booking stands in the search for a rider:
--   offering   an offer is with a rider right now
--   searching  no eligible rider at this moment; still trying (15 minutes)
--   no_rider   the search ended; Dispatch can tap "Search again"
--   scheduled  too early to offer (scheduled booking)
--   otherwise  the delivery status (assigned, cancelled, ...)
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
  where d.id = p_delivery;
$$;

-- The engine. Runs whenever a rider, Dispatch or a customer phone checks in:
-- closes offers that ran out of time, then offers each waiting booking to the
-- nearest eligible rider.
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

  -- Riders whose phone has been silent for 10 minutes are set offline.
  update public.riders
     set is_online = false, online_since = null
   where is_online
     and (last_seen_at is null or last_seen_at < now() - interval '10 minutes');

  for d in
    select x.*
      from public.deliveries x
     where x.status = 'submitted'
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
           and rd.last_seen_at > now() - interval '3 minutes'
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

-- The signed-in account must be an approved rider. Returns the account id.
create or replace function public.spectrum_require_rider()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_r public.riders;
begin
  if v_uid is null then
    raise exception 'Please sign in';
  end if;
  select * into v_r from public.riders where user_id = v_uid;
  if not found or v_r.approved_at is null
     or not exists (select 1 from public.user_roles ur where ur.user_id = v_uid and ur.role = 'rider') then
    raise exception 'This account is not an approved rider';
  end if;
  if v_r.suspended_at is not null then
    raise exception 'This rider account is suspended. Please contact Dispatch';
  end if;
  return v_uid;
end;
$$;

-- The signed-in account must be Dispatch (or admin).
create or replace function public.spectrum_require_dispatch()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null or not exists (select 1 from public.user_roles ur
        where ur.user_id = v_uid and ur.role in ('dispatcher', 'admin')) then
    raise exception 'Only Dispatch can do this';
  end if;
  return v_uid;
end;
$$;

-- Everything the rider screen needs, in one answer.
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

  -- The offer waiting for an answer. No names or phone numbers until accepted.
  select jsonb_build_object(
      'offer_id', o.id,
      'seconds_left', greatest(0, floor(extract(epoch from (o.expires_at - now()))))::integer,
      'reference', d.reference,
      'pickup_label', d.pickup_label, 'pickup_lat', d.pickup_lat, 'pickup_lng', d.pickup_lng,
      'pickup_landmarks', d.pickup_landmarks,
      'destination_label', d.destination_label, 'destination_lat', d.destination_lat,
      'destination_lng', d.destination_lng, 'destination_landmarks', d.destination_landmarks,
      'parcel_size', d.parcel_size, 'fragile', d.fragile,
      'estimated_km', d.estimated_km, 'fee_gmd', d.estimated_fee_gmd, 'tip_gmd', d.tip_gmd,
      -- Trial split: the rider earns 30% of the delivery charge, plus any tip.
      'rider_earnings_gmd', round(coalesce(d.estimated_fee_gmd, 0) * 0.30, 2) + coalesce(d.tip_gmd, 0),
      'payment_method', d.payment_method_preference, 'payment_timing', d.payment_timing_preference,
      'distance_km', o.distance_km, 'eta_minutes', o.eta_minutes,
      'scheduled_for', d.scheduled_for)
    into v_offer
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.rider_id = p_uid and o.status = 'pending' and o.expires_at > now()
   order by o.offered_at
   limit 1;

  -- The delivery this rider has accepted.
  select jsonb_build_object(
      'offer_id', o.id, 'delivery_id', d.id, 'accepted_at', o.decided_at,
      'reference', d.reference, 'status', d.status,
      'sender_name', d.sender_name, 'sender_phones', to_jsonb(d.sender_phones),
      'recipient_name', d.recipient_name, 'recipient_phones', to_jsonb(d.recipient_phones),
      'pickup_label', d.pickup_label, 'pickup_lat', d.pickup_lat, 'pickup_lng', d.pickup_lng,
      'pickup_landmarks', d.pickup_landmarks,
      'destination_label', d.destination_label, 'destination_lat', d.destination_lat,
      'destination_lng', d.destination_lng, 'destination_landmarks', d.destination_landmarks,
      'parcel_size', d.parcel_size, 'fragile', d.fragile,
      'estimated_km', d.estimated_km, 'fee_gmd', d.estimated_fee_gmd, 'tip_gmd', d.tip_gmd,
      'rider_earnings_gmd', round(coalesce(d.estimated_fee_gmd, 0) * 0.30, 2) + coalesce(d.tip_gmd, 0),
      'payment_method', d.payment_method_preference, 'payment_timing', d.payment_timing_preference,
      'scheduled_for', d.scheduled_for)
    into v_active
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.rider_id = p_uid and o.status = 'accepted'
   order by o.decided_at desc
   limit 1;

  -- Acceptance rate over the last 30 days.
  select count(*) filter (where o.status in ('accepted', 'completed', 'released')),
         count(*) filter (where o.status in ('accepted', 'completed', 'released', 'rejected', 'expired'))
    into v_accepted, v_answered
    from public.delivery_offers o
   where o.rider_id = p_uid and o.offered_at > now() - interval '30 days';

  return jsonb_build_object(
    'online', coalesce(v_r.is_online, false),
    'online_since', v_r.online_since,
    'offer', v_offer,
    'active', v_active,
    'accepted_30d', coalesce(v_accepted, 0),
    'answered_30d', coalesce(v_answered, 0));
end;
$$;

-- 3. Functions the app calls --------------------------------------------------

-- Which screens this account may see.
create or replace function public.my_access()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'roles', coalesce((select jsonb_agg(ur.role::text) from public.user_roles ur
                        where ur.user_id = auth.uid()), '[]'::jsonb),
    'rider_approved', exists (select 1 from public.riders rd
                               where rd.user_id = auth.uid() and rd.approved_at is not null
                                 and rd.suspended_at is null));
$$;

-- Rider: go online (position required, inside The Gambia) or offline.
create or replace function public.rider_set_online(p_online boolean, p_lat double precision,
                                                   p_lng double precision)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
begin
  if coalesce(p_online, false) then
    if p_lat is null or p_lng is null
       or not (p_lat between 12.9 and 14.0 and p_lng between -17.0 and -13.5) then
      raise exception 'Your position must be inside The Gambia to go online';
    end if;
    update public.riders
       set online_since = case when is_online then online_since else now() end,
           is_online = true, last_lat = p_lat, last_lng = p_lng, last_seen_at = now()
     where user_id = v_uid;
  else
    -- An unanswered offer counts as declined, so the next rider is tried at once.
    update public.delivery_offers
       set status = 'rejected', decided_at = now(), rejection_reason = 'Went offline'
     where rider_id = v_uid and status = 'pending';
    update public.riders
       set is_online = false, online_since = null
     where user_id = v_uid;
  end if;
  perform public.spectrum_dispatch_tick();
  return public.spectrum_rider_state(v_uid);
end;
$$;

-- Rider: "I am still here, at this position". Called every few seconds while
-- the rider screen is open. Answers with the current offer, if any.
create or replace function public.rider_heartbeat(p_lat double precision, p_lng double precision)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_inside boolean := coalesce(p_lat between 12.9 and 14.0 and p_lng between -17.0 and -13.5, false);
begin
  update public.riders
     set last_seen_at = now(),
         last_lat = case when v_inside then p_lat else last_lat end,
         last_lng = case when v_inside then p_lng else last_lng end
   where user_id = v_uid and is_online;
  perform public.spectrum_dispatch_tick();
  return public.spectrum_rider_state(v_uid);
end;
$$;

-- Rider: accept or decline an offer. The server decides; the phone only asks.
create or replace function public.rider_respond_offer(p_offer uuid, p_accept boolean, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_o public.delivery_offers;
  v_d public.deliveries;
  v_ok boolean := false;
  v_message text;
begin
  -- Lock the offer so nothing else can change it while we decide.
  select * into v_o from public.delivery_offers
   where id = p_offer and rider_id = v_uid
   for update;

  if not found then
    v_message := 'This offer was not found';
  elsif v_o.status <> 'pending' then
    v_message := 'This offer is no longer available';
  elsif coalesce(v_o.expires_at, v_o.offered_at + interval '120 seconds') <= now() then
    update public.delivery_offers set status = 'expired', decided_at = now() where id = v_o.id;
    v_message := 'This offer ran out of time';
  elsif coalesce(p_accept, false) then
    select * into v_d from public.deliveries where id = v_o.delivery_id for update;
    if v_d.status <> 'submitted' then
      update public.delivery_offers set status = 'withdrawn', decided_at = now() where id = v_o.id;
      v_message := 'This delivery is no longer available';
    elsif exists (select 1 from public.delivery_offers x
                   where x.status = 'accepted' and x.id <> v_o.id
                     and (x.rider_id = v_uid or x.delivery_id = v_o.delivery_id)) then
      update public.delivery_offers set status = 'withdrawn', decided_at = now() where id = v_o.id;
      v_message := 'This delivery could not be given to you. Please tell Dispatch';
    else
      update public.delivery_offers set status = 'accepted', decided_at = now() where id = v_o.id;
      update public.deliveries set status = 'assigned', updated_at = now() where id = v_d.id;
      perform public.spectrum_log_event(v_d.id, 'rider_accepted', 'submitted', 'assigned',
        jsonb_build_object('offer_id', v_o.id, 'rider_id', v_uid));
      v_ok := true;
      v_message := 'Delivery accepted';
    end if;
  else
    if coalesce(btrim(p_reason), '') = '' then
      raise exception 'Please choose a reason';
    end if;
    update public.delivery_offers
       set status = 'rejected', decided_at = now(), rejection_reason = left(btrim(p_reason), 300)
     where id = v_o.id;
    perform public.spectrum_log_event(v_o.delivery_id, 'offer_declined', null, null,
      jsonb_build_object('offer_id', v_o.id, 'rider_id', v_uid, 'reason', left(btrim(p_reason), 300)));
    v_ok := true;
    v_message := 'Offer declined';
  end if;

  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', v_ok, 'message', v_message,
                            'state', public.spectrum_rider_state(v_uid));
end;
$$;

-- Customer: where my booking stands (looking for a rider, accepted by ...).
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
      'search_state', public.spectrum_search_state(d.id),
      -- First name only, for the rider's privacy.
      'rider_name', (select split_part(btrim(p.full_name), ' ', 1)
                       from public.delivery_offers o
                       join public.profiles p on p.id = o.rider_id
                      where o.delivery_id = d.id and o.status = 'accepted'
                      limit 1))
    into v_result
    from public.deliveries d
   where d.id = p_delivery;
  return v_result;
end;
$$;

-- Dispatch: riders and bookings in one answer.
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
                 when not rd.is_online then 'offline'
                 when exists (select 1 from public.delivery_offers o
                               where o.rider_id = rd.user_id and o.status = 'accepted') then 'on_delivery'
                 when exists (select 1 from public.delivery_offers o
                               where o.rider_id = rd.user_id and o.status = 'pending') then 'offer'
                 when rd.last_seen_at is null or rd.last_seen_at < now() - interval '3 minutes' then 'no_signal'
                 else 'available' end,
               'current_reference', (select dl.reference
                                       from public.delivery_offers o
                                       join public.deliveries dl on dl.id = o.delivery_id
                                      where o.rider_id = rd.user_id and o.status in ('accepted', 'pending')
                                      order by o.offered_at desc
                                      limit 1),
               'offered_today', (select count(*) from public.delivery_offers o
                                  where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now())),
               'accepted_today', (select count(*) from public.delivery_offers o
                                   where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now())
                                     and o.status in ('accepted', 'completed', 'released')),
               'declined_today', (select count(*) from public.delivery_offers o
                                   where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now())
                                     and o.status = 'rejected'),
               'missed_today', (select count(*) from public.delivery_offers o
                                 where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now())
                                   and o.status = 'expired')) as j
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
               'fee_gmd', d.estimated_fee_gmd,
               'search_state', public.spectrum_search_state(d.id),
               'round', d.dispatch_round,
               'rider_name', (select p.full_name
                                from public.delivery_offers o
                                join public.profiles p on p.id = o.rider_id
                               where o.delivery_id = d.id and o.status = 'accepted'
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

-- Dispatch: start a new search round (riders who declined can be asked again).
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

-- Dispatch: take an accepted delivery back from its rider (before collection)
-- and offer it to other riders.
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

-- Dispatch: cancel a booking (frees its rider).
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
  select * into v_d from public.deliveries where id = p_delivery for update;
  if not found then
    return jsonb_build_object('ok', false, 'message', 'Booking not found');
  end if;
  if v_d.status in ('delivered', 'cancelled') then
    return jsonb_build_object('ok', false, 'message', 'This booking is already finished');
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
  return jsonb_build_object('ok', true, 'message', 'Booking cancelled');
end;
$$;

-- 4. Who may call what ---------------------------------------------------------

-- Internal helpers: nobody calls these from a phone.
revoke all on function public.spectrum_km(double precision, double precision, double precision, double precision) from public, anon, authenticated;
revoke all on function public.spectrum_search_from(timestamptz, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.spectrum_log_event(uuid, text, public.delivery_status, public.delivery_status, jsonb) from public, anon, authenticated;
revoke all on function public.spectrum_search_state(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_dispatch_tick() from public, anon, authenticated;
revoke all on function public.spectrum_require_rider() from public, anon, authenticated;
revoke all on function public.spectrum_require_dispatch() from public, anon, authenticated;
revoke all on function public.spectrum_rider_state(uuid) from public, anon, authenticated;

-- App functions: signed-in accounts only (each function checks the role itself).
revoke all on function public.my_access() from public, anon;
revoke all on function public.rider_set_online(boolean, double precision, double precision) from public, anon;
revoke all on function public.rider_heartbeat(double precision, double precision) from public, anon;
revoke all on function public.rider_respond_offer(uuid, boolean, text) from public, anon;
revoke all on function public.my_delivery_status(uuid) from public, anon;
revoke all on function public.dispatch_board() from public, anon;
revoke all on function public.dispatch_search_again(uuid) from public, anon;
revoke all on function public.dispatch_take_back(uuid) from public, anon;
revoke all on function public.dispatch_cancel_delivery(uuid, text) from public, anon;

grant execute on function public.my_access() to authenticated;
grant execute on function public.rider_set_online(boolean, double precision, double precision) to authenticated;
grant execute on function public.rider_heartbeat(double precision, double precision) to authenticated;
grant execute on function public.rider_respond_offer(uuid, boolean, text) to authenticated;
grant execute on function public.my_delivery_status(uuid) to authenticated;
grant execute on function public.dispatch_board() to authenticated;
grant execute on function public.dispatch_search_again(uuid) to authenticated;
grant execute on function public.dispatch_take_back(uuid) to authenticated;
grant execute on function public.dispatch_cancel_delivery(uuid, text) to authenticated;

commit;

-- Check. Expected:
--   New columns ................................ 11
--   New functions .............................. 17
--   Unexpected required columns ................ none
--   Approved riders ............................ msbittaye@live.com
--   Riders already holding a delivery .......... none
select *
from (
  select 1 as n, 'New columns (expect 11)' as item, count(*)::text as result
    from information_schema.columns
   where table_schema = 'public'
     and ((table_name = 'riders' and column_name in ('is_online', 'online_since', 'last_lat', 'last_lng', 'last_seen_at'))
       or (table_name = 'delivery_offers' and column_name in ('expires_at', 'dispatch_round', 'distance_km', 'eta_minutes'))
       or (table_name = 'deliveries' and column_name in ('dispatch_round', 'dispatch_search_from')))
  union all
  select 2, 'New functions (expect 17)', count(distinct p.proname)::text
    from pg_proc p
    join pg_namespace ns on ns.oid = p.pronamespace
   where ns.nspname = 'public'
     and p.proname in ('spectrum_km', 'spectrum_search_from', 'spectrum_log_event', 'spectrum_search_state',
       'spectrum_dispatch_tick', 'spectrum_require_rider', 'spectrum_require_dispatch', 'spectrum_rider_state',
       'my_access', 'rider_set_online', 'rider_heartbeat', 'rider_respond_offer', 'my_delivery_status',
       'dispatch_board', 'dispatch_search_again', 'dispatch_take_back', 'dispatch_cancel_delivery')
  union all
  select 3, 'Unexpected required columns in delivery_offers (expect none)',
         coalesce(string_agg(column_name, ', '), 'none')
    from information_schema.columns
   where table_schema = 'public' and table_name = 'delivery_offers'
     and is_nullable = 'NO' and column_default is null and is_identity = 'NO'
     and column_name not in ('delivery_id', 'rider_id')
  union all
  select 4, 'Approved riders', coalesce(string_agg(u.email, ', '), 'none')
    from public.riders rd
    join auth.users u on u.id = rd.user_id
   where rd.approved_at is not null and rd.suspended_at is null
  union all
  select 5, 'Riders already holding a delivery (expect none)', coalesce(string_agg(distinct u.email, ', '), 'none')
    from public.delivery_offers o
    join auth.users u on u.id = o.rider_id
   where o.status = 'accepted'
) checks
order by n;
