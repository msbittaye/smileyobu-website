-- SmileYobu · SQL 048: recipient not available, second try, free returns, sharing (owner, 25 Dec 2026).
-- Needs SQL 046 and 047 first. Run once in the SQL Editor. Safe to run again.
-- The old test deliveries that were returned are corrected from "delivered" to "returned". Nothing is deleted.

-- Two new states. They must be saved before the rest can use them, so this part ends with its own commit.
begin;
alter type public.delivery_status add value if not exists 'not_available';
alter type public.delivery_status add value if not exists 'returned';
commit;

begin;

do $$
begin
  if to_regprocedure('public.spectrum_waits_for_payment(text, text, numeric)') is null then
    raise exception 'Please run SQL 047 (pay before a rider is asked) first, then run this file again';
  end if;
end $$;

alter table public.deliveries
  add column if not exists call_recipient_at timestamptz,
  add column if not exists call_sender_at timestamptz,
  add column if not exists decide_until timestamptz,
  add column if not exists retry_quote_lat double precision,
  add column if not exists retry_quote_lng double precision,
  add column if not exists retry_quote_km numeric,
  add column if not exists retry_quote_gmd numeric,
  add column if not exists retry_quote_at timestamptz,
  add column if not exists retry_method text,
  add column if not exists retry_fee_gmd numeric,
  add column if not exists retry_km numeric,
  add column if not exists retry_ready_at timestamptz,
  add column if not exists retry_started_at timestamptz,
  add column if not exists retry_paid_at timestamptz,
  add column if not exists retry_paid_via text,
  add column if not exists retry_failed_at timestamptz,
  add column if not exists retry_owed_gmd numeric,
  add column if not exists return_from_lat double precision,
  add column if not exists return_from_lng double precision,
  add column if not exists return_km numeric,
  add column if not exists return_km_measured boolean not null default false,
  add column if not exists return_pay_gmd numeric,
  add column if not exists return_handed_at timestamptz,
  add column if not exists trip_share_token text;
create unique index if not exists deliveries_trip_share_token_key on public.deliveries (trip_share_token) where trip_share_token is not null;
alter table public.payments add column if not exists purpose text not null default 'delivery';

-- ---------------------------------------------------------------------------------------------
-- Small helpers

-- The rider's price for a ride back: the normal price for that distance (SmileYobu pays the rider's share of it).
create or replace function public.spectrum_return_price(p_km numeric)
returns numeric language sql immutable set search_path = '' as $$
  select case when p_km is null then null else public.spectrum_fare(p_km) end;
$$;

-- Extra charge for a second try: D20 per km, rounded to D5, at least D20.
create or replace function public.spectrum_second_try_price(p_km numeric)
returns numeric language sql immutable set search_path = '' as $$
  select greatest(20, round(greatest(coalesce(p_km, 0), 0) * 20 / 5) * 5);
$$;

-- What the rider's share is worked out on: the drop-off + the second try + the ride back.
-- (Returns made before SQL 048 keep the old rule: only the return charge.)
create or replace function public.spectrum_rider_base(d public.deliveries)
returns numeric language sql stable set search_path = '' as $$
  select case when d.handover_type = 'returned' and coalesce(d.return_fee_gmd, 0) > 0 then d.return_fee_gmd
    else coalesce(d.trip_leg_fee_gmd, d.estimated_fee_gmd, 0)
         + case when d.retry_started_at is not null then coalesce(d.retry_fee_gmd, 0) else 0 end
         + coalesce(d.return_pay_gmd, 0) end;
$$;

-- What the sender still owes after a return: an unpaid delivery charge and an unpaid second try (or an old return charge).
create or replace function public.spectrum_sender_owes(d public.deliveries)
returns numeric language sql stable set search_path = '' as $$
  select case when d.return_fee_paid_at is not null then 0
    else coalesce(d.return_fee_gmd, 0) + coalesce(d.retry_owed_gmd, 0)
         + case when d.recipient_absent_at is not null and d.status in ('not_available', 'returned')
                     and coalesce(d.return_fee_gmd, 0) = 0 then public.spectrum_balance(d) else 0 end end;
$$;

-- Last 7 digits: the same phone before and after the change to 9 digits, with or without +220.
create or replace function public.spectrum_phone7(p text)
returns text language sql immutable set search_path = '' as $$
  select case when length(regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g')) >= 7
              then right(regexp_replace(p, '[^0-9]', '', 'g'), 7) end;
$$;
create or replace function public.spectrum_phones7(p text[])
returns text[] language sql immutable set search_path = '' as $$
  select coalesce(array_agg(distinct public.spectrum_phone7(x)) filter (where public.spectrum_phone7(x) is not null), '{}')
    from unnest(coalesce(p, '{}')) x;
$$;

-- Is the signed-in person this sender / recipient? The phone number decides; without numbers, the full name.
create or replace function public.spectrum_is_me(p_name text, p_phones text[])
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles p where p.id = auth.uid() and case
    when public.spectrum_phone7(p.phone) is not null and cardinality(public.spectrum_phones7(p_phones)) > 0
      then public.spectrum_phone7(p.phone) = any(public.spectrum_phones7(p_phones))
    else btrim(coalesce(p_name, '')) <> '' and lower(btrim(p.full_name)) = lower(btrim(p_name)) end);
$$;

-- Which calls the rider has tried in the app at this drop-off.
create or replace function public.spectrum_calls(d public.deliveries)
returns jsonb language sql stable set search_path = '' as $$
  with x as (
    select public.spectrum_phones7(d.recipient_phones) as r, public.spectrum_phones7(d.sender_phones) as s
  ), y as (
    select x.r && x.s as same,
           d.call_recipient_at is not null or cardinality(coalesce(d.recipient_phones, '{}')) = 0 as r_ok,
           d.call_sender_at is not null or cardinality(coalesce(d.sender_phones, '{}')) = 0 as s_ok
      from x)
  select jsonb_build_object('same_person', same, 'recipient', r_ok, 'sender', s_ok,
    'ready', case when same then d.call_recipient_at is not null or d.call_sender_at is not null else r_ok and s_ok end) from y;
$$;

-- What the rider works on first: going there now, to deliver, waiting for the sender, taking back.
create or replace function public.spectrum_work_order(d public.deliveries)
returns int language sql immutable set search_path = '' as $$
  select case when d.status = 'on_the_way' then 0
              when d.status <> 'not_available' then 1
              when d.return_started_at is null then 2 else 3 end;
$$;

-- One word for what is happening with a stop.
create or replace function public.spectrum_phase(d public.deliveries)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when d.status = 'not_available' then case
      when d.return_handed_at is not null then 'handed_back'
      when d.return_started_at is not null then 'returning'
      when d.retry_ready_at is not null and d.retry_started_at is null then 'second_try'
      else 'not_available' end
    when d.status = 'collected' then case
      when exists (select 1 from public.deliveries t where t.trip_id = d.trip_id and t.id <> d.id
                     and (t.status = 'on_the_way' or (t.status = 'collected' and t.trip_stop < d.trip_stop)))
        then 'waiting' else 'next' end
    when d.status in ('submitted', 'assigned', 'heading_to_pickup') then case when coalesce(d.trip_stop, 1) = 1 then 'next' else 'waiting' end
    else d.status::text end;
$$;

-- One stop for the apps (customer, rider, Dispatch). p_names = false: before a rider has accepted.
create or replace function public.spectrum_stop_json(d public.deliveries, p_names boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
      'delivery_id', d.id, 'reference', d.reference, 'stop', coalesce(d.trip_stop, 1), 'status', d.status,
      'phase', public.spectrum_phase(d),
      'label', d.destination_label, 'area', public.spectrum_area(d.destination_label),
      'lat', d.destination_lat, 'lng', d.destination_lng,
      'landmarks', d.destination_landmarks, 'leg_km', d.estimated_km, 'leg_fee_gmd', d.trip_leg_fee_gmd,
      'parcel_size', d.parcel_size, 'fragile', d.fragile,
      'delivered_at', d.delivered_at, 'handover_type', d.handover_type,
      'return_started_at', d.return_started_at, 'return_fee_gmd', d.return_fee_gmd)
    || case when not p_names then '{}'::jsonb else jsonb_build_object(
      'recipient_name', d.recipient_name, 'recipient_phones', to_jsonb(d.recipient_phones),
      'is_me', public.spectrum_is_me(d.recipient_name, d.recipient_phones),
      'arrived_at', d.arrived_drop_at, 'not_available_at', d.recipient_absent_at,
      'decide_until', d.decide_until, 'seconds_left', case when d.decide_until is not null
        then greatest(0, floor(extract(epoch from d.decide_until - now())))::int end,
      'can_try_again', d.status = 'not_available' and d.return_handed_at is null and d.retry_ready_at is null and d.retry_started_at is null
        and not exists (select 1 from public.deliveries t where t.trip_id = d.trip_id and t.status = 'collected')
        and not exists (select 1 from public.deliveries t where t.trip_id = d.trip_id and t.status = 'on_the_way' and t.retry_started_at is null),
      'second_try', d.retry_started_at is not null, 'retry_fee_gmd', d.retry_fee_gmd, 'retry_method', d.retry_method,
      'retry_paid', d.retry_paid_at is not null, 'retry_failed_at', d.retry_failed_at,
      'handed_back_at', d.return_handed_at, 'returned_at', d.returned_at,
      'paid_fee_gmd', case when d.payment_status = 'paid' then coalesce(d.trip_leg_fee_gmd, d.estimated_fee_gmd) end,
      'owes_gmd', public.spectrum_sender_owes(d),
      'delivery_photo_path', d.delivery_photo_path,
      'handover_name', d.handover_name, 'handover_relationship', d.handover_relationship) end;
$$;

create or replace function public.spectrum_trip_json(p_delivery uuid, p_names boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
      'trip_id', d.trip_id, 'stop', d.trip_stop, 'leg_fee_gmd', d.trip_leg_fee_gmd,
      'count', count(*),
      'lead_id', (array_agg(t.id) filter (where t.trip_stop = 1))[1],
      'total_gmd', max(t.estimated_fee_gmd) filter (where t.trip_stop = 1),
      'total_km', sum(t.estimated_km),
      'finished', bool_and(t.status in ('delivered', 'cancelled', 'returned')),
      -- The one the rider works on now (nothing left when the last parcel was handed back).
      'current_id', (array_agg(t.id order by public.spectrum_work_order(t), t.trip_stop)
                      filter (where t.status not in ('delivered', 'cancelled', 'returned') and t.return_handed_at is null))[1],
      'stops', jsonb_agg(public.spectrum_stop_json(t, p_names) order by t.trip_stop))
    from public.deliveries d
    join public.deliveries t on t.trip_id = d.trip_id
   where d.id = p_delivery
   group by d.id;
$$;

create or replace function public.spectrum_trip_next(p_delivery uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select t.id
    from public.deliveries d
    join public.deliveries t on t.trip_id = d.trip_id and t.id <> d.id
   where d.id = p_delivery and t.status in ('collected', 'on_the_way', 'not_available') and t.return_handed_at is null
   order by public.spectrum_work_order(t), t.trip_stop limit 1;
$$;

create or replace function public.spectrum_trip_next_text(p_delivery uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case
      when t.status = 'not_available' and t.return_started_at is null
        then 'wait here for the sender''s answer about the parcel for ' || t.recipient_name || ' (5 minutes at most)'
      when t.status = 'not_available' then 'take the parcel for ' || t.recipient_name || ' back to the sender'
      else format('deliver drop-off %s to %s', t.trip_stop,
             concat_ws(' ', t.recipient_name, '(' || public.spectrum_area(t.destination_label) || ')')) end
    from public.deliveries t
   where t.id = public.spectrum_trip_next(p_delivery);
$$;

-- A notification to the rider of this delivery.
create or replace function public.spectrum_tell_rider(p_delivery uuid, p_title text, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_rider uuid;
begin
  select o.rider_id into v_rider from public.delivery_offers o
   where o.delivery_id = p_delivery and o.status = 'accepted' order by o.offered_at desc limit 1;
  if v_rider is not null then
    perform public.spectrum_push(v_rider, p_title, p_body, jsonb_build_object('kind', 'rider', 'delivery_id', p_delivery));
  end if;
exception when others then null;
end;
$$;

-- Always locks the drop-offs of a trip in the same order, so two phones can never block each other.
create or replace function public.spectrum_lock_trip(p_delivery uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.deliveries x
    where x.id = p_delivery or x.trip_id = (select d.trip_id from public.deliveries d where d.id = p_delivery)
    order by coalesce(x.trip_stop, 1) for update;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- What happens next

-- Starts the next drop-off by itself (one at a time); after the drop-offs, a second try the sender paid for.
create or replace function public.spectrum_next_step(p_delivery uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v uuid;
begin
  perform public.spectrum_lock_trip(p_delivery);
  select * into d from public.deliveries where id = p_delivery;
  if exists (select 1 from public.deliveries x where (x.id = d.id or x.trip_id = d.trip_id) and x.status = 'on_the_way') then return; end if;
  select x.id into v from public.deliveries x
   where x.trip_id = d.trip_id and x.status = 'collected' order by x.trip_stop limit 1;
  if v is not null then
    update public.deliveries set status = 'on_the_way', delivery_started_at = now(), updated_at = now() where id = v;
    perform public.spectrum_log_event(v, 'stage', 'collected', 'on_the_way', '{"automatic": true}'::jsonb);
    return;
  end if;
  select x.id into v from public.deliveries x
   where (x.id = d.id or x.trip_id = d.trip_id) and x.status = 'not_available' and x.return_handed_at is null
     and x.retry_ready_at is not null and x.retry_started_at is null
   order by x.retry_ready_at limit 1;
  if v is not null then
    update public.deliveries
       set status = 'on_the_way', retry_started_at = now(), delivery_started_at = now(), updated_at = now(),
           return_started_at = null, return_km = null, return_km_measured = false, return_from_lat = null, return_from_lng = null,
           decide_until = null, recipient_absent_at = null, arrived_drop_at = null, near_drop_told_at = null,
           call_recipient_at = null, call_sender_at = null
     where id = v;
    perform public.spectrum_log_event(v, 'second_try_started', 'not_available', 'on_the_way', '{}'::jsonb);
  end if;
end;
$$;

-- The parcel goes back to the sender, free of charge.
create or replace function public.spectrum_start_return(p_delivery uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_lat double precision;
  v_lng double precision;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  if d.status <> 'not_available' or d.return_started_at is not null or d.return_handed_at is not null
     or (d.retry_ready_at is not null and d.retry_started_at is null) then return false; end if;
  select r.last_lat, r.last_lng into v_lat, v_lng from public.delivery_offers o join public.riders r on r.user_id = o.rider_id
   where o.delivery_id = d.id and o.status = 'accepted' and r.last_seen_at > now() - interval '15 minutes' limit 1;
  v_lat := coalesce(v_lat, d.destination_lat); v_lng := coalesce(v_lng, d.destination_lng);
  update public.deliveries
     set return_started_at = now(), decide_until = null, return_fee_gmd = null,
         return_from_lat = v_lat, return_from_lng = v_lng, return_km_measured = false,
         -- A first estimate; the rider's app then sends the real road distance.
         return_km = round((public.spectrum_km(v_lat, v_lng, d.pickup_lat, d.pickup_lng) * 1.35)::numeric, 1),
         updated_at = now()
   where id = d.id;
  perform public.spectrum_log_event(d.id, 'return_started', null, null, '{}'::jsonb);
  return true;
end;
$$;

-- After the last drop-off: ask the sender what to do with every parcel that was not delivered (5 minutes).
create or replace function public.spectrum_ask_sender(p_delivery uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare d public.deliveries; x record;
begin
  select * into d from public.deliveries where id = p_delivery;
  if exists (select 1 from public.deliveries t where (t.id = d.id or t.trip_id = d.trip_id) and t.status in ('collected', 'on_the_way')) then return; end if;
  for x in
    update public.deliveries t set decide_until = now() + interval '5 minutes', updated_at = now()
     where (t.id = d.id or t.trip_id = d.trip_id) and t.status = 'not_available' and t.decide_until is null
       and t.return_started_at is null and t.retry_ready_at is null and t.retry_started_at is null
    returning t.id, t.customer_id, t.reference, t.recipient_name
  loop
    perform public.spectrum_push(x.customer_id, 'What should we do with your parcel?',
      format('%s · %s could not be reached. Tap to choose: get it back for free, or try again for an extra charge. Without an answer in 5 minutes it comes back to you.',
             x.reference, x.recipient_name),
      jsonb_build_object('kind', 'delivery', 'delivery_id', x.id));
  end loop;
end;
$$;

-- No answer in time: the parcel goes back. Runs every minute and with every phone that checks in.
create or replace function public.spectrum_undelivered_tick()
returns void language plpgsql security definer set search_path = '' as $$
declare x record;
begin
  for x in select d.id, d.customer_id, d.reference, d.recipient_name from public.deliveries d
            where d.status = 'not_available' and d.return_started_at is null and d.return_handed_at is null
              and d.retry_ready_at is null and d.decide_until < now()
            order by d.trip_id, d.trip_stop limit 50 for update skip locked
  loop
    if public.spectrum_start_return(x.id) then
      perform public.spectrum_push(x.customer_id, 'Your parcel is coming back',
        format('%s · There was no answer, so the parcel for %s is on its way back to you. Returning it is free.', x.reference, x.recipient_name),
        jsonb_build_object('kind', 'delivery', 'delivery_id', x.id));
      perform public.spectrum_tell_rider(x.id, 'Take the parcel back',
        format('%s · The sender did not answer. Take the parcel for %s back to the sender.', x.reference, x.recipient_name));
    end if;
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Rider

-- The rider tapped "Call" (the phone app opens; nobody can see whether the other person answered).
create or replace function public.rider_call_logged(p_delivery uuid, p_who text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
begin
  if p_who not in ('recipient', 'sender') then raise exception 'Unknown call'; end if;
  update public.deliveries
     set call_recipient_at = case when p_who = 'recipient' then now() else call_recipient_at end,
         call_sender_at = case when p_who = 'sender' then now() else call_sender_at end
   where id = p_delivery and status = 'on_the_way' and arrived_drop_at is not null;
  if found then
    perform public.spectrum_log_event(p_delivery, 'rider_called', null, null, jsonb_build_object('who', p_who));
  end if;
  return jsonb_build_object('ok', true, 'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- "Recipient not available" (no waiting time), or on a second try "Cash not paid".
create or replace function public.rider_not_available(p_delivery uuid, p_reason text default 'not_available')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  d public.deliveries;
  v_second boolean;
  x record;
  v_message text;
begin
  perform public.spectrum_lock_trip(p_delivery);
  select * into d from public.deliveries where id = p_delivery;
  if d.status <> 'on_the_way' then raise exception 'This is only possible at the drop-off'; end if;
  if d.arrived_drop_at is null then raise exception 'Tap "I have arrived at the destination" first'; end if;
  v_second := d.retry_started_at is not null;
  if p_reason = 'not_paid' then
    if not v_second or d.retry_method is distinct from 'cash' or d.retry_paid_at is not null then
      raise exception 'There is no unpaid cash for a second try';
    end if;
  elsif not (public.spectrum_calls(d)->>'ready')::boolean then
    raise exception 'First call the recipient and the sender with the call buttons in the app';
  end if;
  update public.deliveries
     set status = 'not_available', recipient_absent_at = now(), updated_at = now(),
         retry_failed_at = case when v_second then now() end,
         -- The cash for the second try was not collected: the sender owes it.
         retry_owed_gmd = case when v_second and retry_method = 'cash' and retry_paid_at is null then retry_fee_gmd end
   where id = d.id;
  perform public.spectrum_log_event(d.id, case when p_reason = 'not_paid' then 'second_try_not_paid' else 'recipient_not_available' end,
    'on_the_way', 'not_available', jsonb_build_object('second_try', v_second));
  if v_second then perform public.spectrum_start_return(d.id); end if;
  perform public.spectrum_next_step(d.id);
  if not v_second and not exists (select 1 from public.deliveries t where (t.id = d.id or t.trip_id = d.trip_id) and t.status = 'on_the_way') then
    -- Nothing else to deliver: the return starts at once (the sender can still choose "Try again" on the way).
    for x in select t.id from public.deliveries t where (t.id = d.id or t.trip_id = d.trip_id) and t.status = 'not_available' loop
      perform public.spectrum_start_return(x.id);
    end loop;
  end if;
  select initcap(left(n, 1)) || substr(n, 2) into v_message from public.spectrum_trip_next_text(d.id) n;
  return jsonb_build_object('ok', true,
    'message', 'Saved. ' || coalesce('Now ' || lower(left(v_message, 1)) || substr(v_message, 2), 'Take the parcel back to the sender') || '.',
    'next', coalesce(public.spectrum_trip_next(d.id), d.id),
    'delivery', public.spectrum_rider_delivery_json(d.id, v_o.id));
end;
$$;

-- Older versions of the app.
create or replace function public.rider_recipient_absent(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin return public.rider_not_available(p_delivery); end;
$$;
create or replace function public.rider_start_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin raise exception 'Please update the SmileYobu app. The return now starts by itself'; end;
$$;

-- Cash for the second try is in the rider's hand.
create or replace function public.rider_confirm_extra(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  d public.deliveries;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  if d.status <> 'on_the_way' or d.retry_started_at is null or d.retry_method is distinct from 'cash' then
    raise exception 'There is no cash to collect for a second try';
  end if;
  if d.arrived_drop_at is null then raise exception 'Tap "I have arrived at the destination" before confirming the cash'; end if;
  if d.retry_paid_at is null then
    update public.deliveries set retry_paid_at = now(), retry_paid_via = 'cash', updated_at = now() where id = d.id;
    perform public.spectrum_log_event(d.id, 'second_try_cash', null, null, jsonb_build_object('amount', d.retry_fee_gmd));
  end if;
  return jsonb_build_object('ok', true, 'message', format('D%s cash received', d.retry_fee_gmd),
    'delivery', public.spectrum_rider_delivery_json(d.id, v_o.id));
end;
$$;

-- The real road distance of the ride back (measured once by the rider's app from where the return started).
create or replace function public.rider_return_km(p_delivery uuid, p_km numeric)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  d public.deliveries;
  v_line double precision;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  if d.return_started_at is not null and d.return_handed_at is null and not d.return_km_measured then
    v_line := public.spectrum_km(d.return_from_lat, d.return_from_lng, d.pickup_lat, d.pickup_lng);
    if p_km is not null and p_km >= v_line * 0.9 - 0.2 and p_km <= v_line * 2 + 1 then
      update public.deliveries set return_km = round(p_km, 1), return_km_measured = true where id = d.id;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'delivery', public.spectrum_rider_delivery_json(d.id, v_o.id));
end;
$$;

-- The parcel is back in the sender's hands (photo). The rider is free; "Returned" only after the sender confirms.
create or replace function public.rider_handed_back(p_delivery uuid, p_photo text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  d public.deliveries;
begin
  perform public.spectrum_lock_trip(p_delivery);
  select * into d from public.deliveries where id = p_delivery;
  if d.status <> 'not_available' or d.return_started_at is null then raise exception 'The return has not been started'; end if;
  if exists (select 1 from public.deliveries t where t.trip_id = d.trip_id and t.id <> d.id and t.return_handed_at is null
               and (t.status in ('collected', 'on_the_way') or (t.status = 'not_available' and t.return_started_at is null))) then
    raise exception 'Finish the other drop-offs first, then take this parcel back to the sender';
  end if;
  if coalesce(btrim(p_photo), '') = '' or p_photo not like p_delivery::text || '/%' then
    raise exception 'Please take the photo of the parcel back with the sender';
  end if;
  update public.deliveries
     set return_handed_at = now(), delivery_photo_path = p_photo, updated_at = now(),
         -- One ride back = paid once, however many parcels are on it.
         return_pay_gmd = case when exists (select 1 from public.deliveries t where t.trip_id = d.trip_id and t.return_pay_gmd > 0) then 0
           else public.spectrum_return_price((select t.return_km from public.deliveries t
                  where (t.id = d.id or t.trip_id = d.trip_id) and t.return_started_at is not null order by t.return_started_at desc, t.trip_stop limit 1)) end
   where id = d.id;
  update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  perform public.spectrum_log_event(d.id, 'handed_back', 'not_available', 'not_available', '{}'::jsonb);
  perform public.spectrum_push(d.customer_id, 'Do you have your parcel back?',
    format('%s · The rider says the parcel for %s is back with you. Please confirm.', d.reference, d.recipient_name),
    jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message', 'Thank you. The sender is asked to confirm.'
      || coalesce(' Next: ' || public.spectrum_trip_next_text(d.id) || '.', ''),
    'next', public.spectrum_trip_next(d.id), 'delivery', public.spectrum_rider_delivery_json(d.id, v_o.id));
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Sender

create or replace function public.spectrum_my_undelivered(p_delivery uuid)
returns public.deliveries language plpgsql security definer set search_path = '' as $$
declare d public.deliveries;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  perform 1 from public.deliveries where id = p_delivery and customer_id = auth.uid();
  if not found then raise exception 'Delivery not found'; end if;
  perform public.spectrum_lock_trip(p_delivery);
  select * into d from public.deliveries where id = p_delivery;
  if d.return_handed_at is not null or d.status = 'returned' then
    raise exception 'The parcel is already back with you. To send it again, please book a new delivery';
  end if;
  if d.retry_started_at is not null then raise exception 'There is only one second try. The parcel is coming back to you'; end if;
  if d.status <> 'not_available' then raise exception 'This is not possible now'; end if;
  if d.retry_ready_at is not null then raise exception 'You have already chosen to try again'; end if;
  if exists (select 1 from public.deliveries t where t.trip_id = d.trip_id
              and (t.status = 'collected' or (t.status = 'on_the_way' and t.retry_started_at is null))) then
    raise exception 'The rider first finishes the other drop-offs. Then you can choose';
  end if;
  return d;
end;
$$;

-- Price of a second try. First call without p_km: from where to where. Second call with the road distance: the price to accept.
create or replace function public.customer_second_try_quote(p_delivery uuid, p_km numeric default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries := public.spectrum_my_undelivered(p_delivery);
  v_lat double precision;
  v_lng double precision;
  v_line double precision;
begin
  if d.retry_quote_gmd is not null and p_km is not null and d.retry_quote_lat is not null then
    v_lat := d.retry_quote_lat; v_lng := d.retry_quote_lng;  -- the starting point given in the first call
  else
    -- Another parcel is tried again first: from there. On the way back: from where the rider is. Otherwise: from the last drop-off.
    select t.destination_lat, t.destination_lng into v_lat, v_lng from public.deliveries t
     where t.trip_id = d.trip_id and t.id <> d.id and t.retry_ready_at is not null and t.status in ('not_available', 'on_the_way')
     order by t.retry_ready_at desc limit 1;
    if v_lat is null and d.return_started_at is not null then
      select r.last_lat, r.last_lng into v_lat, v_lng from public.delivery_offers o join public.riders r on r.user_id = o.rider_id
       where o.delivery_id = d.id and o.status = 'accepted' limit 1;
    end if;
    if v_lat is null then
      select t.destination_lat, t.destination_lng into v_lat, v_lng from public.deliveries t
       where (t.id = d.id or t.trip_id = d.trip_id) and t.status in ('delivered', 'not_available')
       order by coalesce(t.delivered_at, t.recipient_absent_at) desc, t.trip_stop desc limit 1;
    end if;
  end if;
  v_line := public.spectrum_km(v_lat, v_lng, d.destination_lat, d.destination_lng);
  -- No (believable) road distance: an estimate from the straight line.
  if p_km is null or p_km < v_line * 0.9 - 0.2 or p_km > v_line * 3 + 2 then p_km := round((v_line * 1.35)::numeric, 1); end if;
  update public.deliveries
     set retry_quote_lat = v_lat, retry_quote_lng = v_lng, retry_quote_km = round(p_km, 1),
         retry_quote_gmd = public.spectrum_second_try_price(round(p_km, 1)), retry_quote_at = now()
   where id = d.id returning * into d;
  return jsonb_build_object('from_lat', v_lat, 'from_lng', v_lng, 'to_lat', d.destination_lat, 'to_lng', d.destination_lng,
    'km', d.retry_quote_km, 'fee_gmd', d.retry_quote_gmd, 'name', d.recipient_name,
    'paid_gmd', case when d.payment_status = 'paid' then coalesce(d.trip_leg_fee_gmd, d.estimated_fee_gmd) end,
    'unpaid_gmd', public.spectrum_balance(d));
end;
$$;

-- "Try again": p_pay = 'online' (paid in the app before the rider leaves) or 'cash' (the recipient pays the rider).
create or replace function public.customer_second_try(p_delivery uuid, p_pay text, p_fee numeric)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries := public.spectrum_my_undelivered(p_delivery);
begin
  if p_pay not in ('online', 'cash') then raise exception 'Choose how the extra charge is paid'; end if;
  if d.retry_quote_gmd is null or d.retry_quote_at < now() - interval '10 minutes' or p_fee is distinct from d.retry_quote_gmd then
    raise exception 'The price has changed. Please look at it again';
  end if;
  update public.deliveries
     set retry_method = p_pay, retry_fee_gmd = d.retry_quote_gmd, retry_km = d.retry_quote_km, updated_at = now(),
         retry_ready_at = case when p_pay = 'cash' then now() end,
         -- Time to pay: at least 5 minutes from now (the rider waits, unless already on the way back).
         decide_until = case when p_pay = 'cash' or d.return_started_at is not null then null
                             else greatest(d.decide_until, now() + interval '5 minutes') end
   where id = d.id;
  perform public.spectrum_log_event(d.id, 'second_try_chosen', d.status, d.status,
    jsonb_build_object('pay', p_pay, 'fee', d.retry_quote_gmd, 'km', d.retry_quote_km));
  if p_pay = 'cash' then
    perform public.spectrum_tell_rider(d.id, 'Try the recipient again',
      format('%s · Go to %s again and collect D%s cash before handing over.', d.reference, d.recipient_name, d.retry_quote_gmd));
    perform public.spectrum_next_step(d.id);
    return jsonb_build_object('ok', true, 'message', format('The rider tries again. %s pays D%s cash before getting the parcel.', d.recipient_name, d.retry_quote_gmd));
  end if;
  return jsonb_build_object('ok', true, 'pay', true, 'fee_gmd', d.retry_quote_gmd, 'message', 'Pay now, then the rider goes there');
end;
$$;

-- "Return it to me".
create or replace function public.customer_choose_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries := public.spectrum_my_undelivered(p_delivery);
begin
  update public.deliveries set retry_method = null, retry_fee_gmd = null where id = d.id;
  if public.spectrum_start_return(d.id) then
    perform public.spectrum_tell_rider(d.id, 'Take the parcel back',
      format('%s · The sender wants the parcel for %s back.', d.reference, d.recipient_name));
  end if;
  return jsonb_build_object('ok', true, 'message', 'Your parcel is coming back to you, free of charge');
end;
$$;

create or replace function public.spectrum_confirm_return(p_delivery uuid, p_event text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  if d.status = 'returned' then return jsonb_build_object('ok', true, 'message', 'Already confirmed'); end if;
  if d.status <> 'not_available' or d.return_handed_at is null then raise exception 'The rider has not brought this parcel back yet'; end if;
  update public.deliveries set status = 'returned', handover_type = 'returned', returned_at = now(), updated_at = now() where id = d.id;
  perform public.spectrum_log_event(d.id, p_event, 'not_available', 'returned', '{}'::jsonb);
  return jsonb_build_object('ok', true, 'message', 'Thank you. The parcel is marked as returned');
end;
$$;
create or replace function public.customer_confirm_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.deliveries where id = p_delivery and customer_id = auth.uid()) then raise exception 'Delivery not found'; end if;
  return public.spectrum_confirm_return(p_delivery, 'return_confirmed');
end;
$$;
-- When the sender does not confirm in the app (Dispatch has spoken to them).
create or replace function public.dispatch_confirm_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := public.spectrum_require_dispatch();
begin return public.spectrum_confirm_return(p_delivery, 'return_confirmed_by_dispatch'); end;
$$;

-- Dispatch received what the sender still owed.
create or replace function public.dispatch_return_fee_received(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  d public.deliveries;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  if not found or not (d.status = 'returned' or d.return_handed_at is not null) or public.spectrum_sender_owes(d) <= 0 then
    raise exception 'Nothing to collect for this delivery';
  end if;
  update public.deliveries
     set return_fee_paid_at = now(), return_fee_received_by = v_uid, updated_at = now(),
         paid_at = case when payment_status = 'paid' then paid_at else now() end,
         paid_via = case when payment_status = 'paid' then paid_via else 'office' end,
         final_paid_gmd = case when payment_status = 'paid' then final_paid_gmd else estimated_fee_gmd end,
         payment_status = 'paid'
   where id = d.id;
  return jsonb_build_object('ok', true, 'message', 'Payment received');
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Sharing

create table if not exists public.shared_deliveries (
  user_id uuid not null references auth.users(id) on delete cascade,
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  whole_trip boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (user_id, delivery_id, whole_trip)
);
alter table public.shared_deliveries enable row level security;
revoke all on public.shared_deliveries from anon, authenticated;

create or replace function public.customer_share_trip(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  select * into d from public.deliveries where id = public.spectrum_trip_lead(p_delivery) and customer_id = auth.uid() for update;
  if not found or d.trip_id is null then raise exception 'Trip not found'; end if;
  if (public.spectrum_trip_json(d.id, false)->>'finished')::boolean then raise exception 'This trip has ended'; end if;
  if d.trip_share_token is null then
    update public.deliveries
       set trip_share_token = replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')
     where id = d.id returning * into d;
  end if;
  return jsonb_build_object('token', d.trip_share_token);
end;
$$;

-- Everything a person with a link may see. No prices; one delivery only shows itself.
create or replace function public.public_track(p_token text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_trip boolean := false;
  v_phase text;
  v_next boolean;
  v_rider jsonb;
  v_position jsonb;
  v_active boolean;
begin
  if p_token is null or length(p_token) < 40 then return null; end if;
  select * into d from public.deliveries where share_token = p_token;
  if not found then
    select * into d from public.deliveries where trip_share_token = p_token;
    if not found then return null; end if;
    v_trip := true;
  end if;

  -- The link ends with the delivery (or the trip).
  if v_trip and (public.spectrum_trip_json(d.id, false)->>'finished')::boolean then
    return jsonb_build_object('ended', true, 'trip', true, 'status', 'finished');
  elsif not v_trip and d.status in ('delivered', 'cancelled', 'returned') then
    return jsonb_build_object('ended', true, 'status', d.status, 'ended_at', coalesce(d.delivered_at, d.returned_at, d.cancelled_at));
  end if;

  v_phase := public.spectrum_phase(d);
  v_active := v_trip and exists (select 1 from public.deliveries t where t.trip_id = d.trip_id and t.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available') and t.return_handed_at is null)
              or d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available') and d.return_handed_at is null;
  -- Live map only when this stop is the next one (parcel collected, nobody before it).
  v_next := case when v_trip then d.status not in ('submitted', 'assigned', 'heading_to_pickup')
                 else v_phase = 'on_the_way' or (v_phase = 'next' and d.status = 'collected') end;
  if v_active then
    select jsonb_build_object(
             'name', coalesce(nullif(btrim(rd.display_name), ''), split_part(btrim(p.full_name), ' ', 1)),
             'photo_url', rd.photo_url, 'plate', rd.vehicle_plate, 'colour', rd.vehicle_colour, 'model', rd.vehicle_model,
             'phone', p.phone),
           case when v_next and rd.last_lat is not null then jsonb_build_object('lat', rd.last_lat, 'lng', rd.last_lng,
             'seconds_ago', floor(extract(epoch from (now() - rd.last_seen_at)))::integer) end
      into v_rider, v_position
      from public.delivery_offers o
      join public.riders rd on rd.user_id = o.rider_id
      join public.profiles p on p.id = o.rider_id
     where o.status = 'accepted' and (o.delivery_id = d.id or (v_trip and o.delivery_id in (select t.id from public.deliveries t where t.trip_id = d.trip_id)))
     order by o.offered_at desc limit 1;
  end if;

  if v_trip then
    return jsonb_build_object('trip', true, 'status', d.status, 'rider', v_rider, 'rider_position', v_position, 'show_map', v_next,
      'stops', (select jsonb_agg(jsonb_build_object('stop', t.trip_stop, 'name', t.recipient_name, 'label', t.destination_label,
                    'lat', t.destination_lat, 'lng', t.destination_lng, 'phase', public.spectrum_phase(t), 'arrived', t.arrived_drop_at is not null,
                    'delivered_at', t.delivered_at) order by t.trip_stop)
                  from public.deliveries t where t.trip_id = d.trip_id),
      'now', now());
  end if;
  return jsonb_build_object('status', d.status, 'phase', v_phase, 'reference', d.reference, 'recipient_name', d.recipient_name,
      'arrived', d.status = 'on_the_way' and d.arrived_drop_at is not null,
      'rider', v_rider, 'rider_position', v_position, 'show_map', v_next,
      'destination', case when v_next then jsonb_build_object('lat', d.destination_lat, 'lng', d.destination_lng) end,
      'now', now());
end;
$$;

-- A link opened in the app by a signed-in person: kept under "Coming to me".
create or replace function public.save_shared_delivery(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries; v_trip boolean := false;
begin
  if auth.uid() is null then return jsonb_build_object('saved', false); end if;
  if p_token is null or length(p_token) < 40 then return jsonb_build_object('saved', false); end if;
  select * into d from public.deliveries where share_token = p_token;
  if not found then
    select * into d from public.deliveries where trip_share_token = p_token; v_trip := true;
  end if;
  -- Not the sender's own delivery, and not one that has already ended.
  if d.id is null or d.customer_id = auth.uid() or coalesce((public.public_track(p_token)->>'ended')::boolean, false) then
    return jsonb_build_object('saved', false);
  end if;
  insert into public.shared_deliveries (user_id, delivery_id, whole_trip) values (auth.uid(), d.id, v_trip) on conflict do nothing;
  return jsonb_build_object('saved', true);
end;
$$;

create or replace function public.my_shared_deliveries()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'token', case when s.whole_trip then d.trip_share_token else d.share_token end,
      'whole_trip', s.whole_trip, 'from_name', d.sender_name, 'recipient_name', d.recipient_name,
      'saved_at', s.created_at, 'delivery_id', d.id,
      'track', public.public_track(case when s.whole_trip then d.trip_share_token else d.share_token end)) order by s.created_at desc), '[]'::jsonb)
    from public.shared_deliveries s join public.deliveries d on d.id = s.delivery_id
   where s.user_id = auth.uid() and s.created_at > now() - interval '30 days';
$$;

create or replace function public.remove_shared_delivery(p_delivery uuid)
returns void language sql security definer set search_path = '' as $$
  delete from public.shared_deliveries where user_id = auth.uid() and delivery_id = p_delivery;
$$;

-- ---------------------------------------------------------------------------------------------
-- Existing functions, changed only where needed

-- (from SQL 0046)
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
      'estimated_km', d.estimated_km, 'fee_gmd', d.estimated_fee_gmd)
    || jsonb_build_object(
      -- Several drop-offs: each drop-off earns its own part of the trip price.
      'rider_earnings_gmd', public.spectrum_rider_share(o.rider_id, public.spectrum_rider_base(d)),
      -- What it is made of: the drop-off, the second try, the ride back (paid by SmileYobu).
      'earnings_drop_gmd', public.spectrum_rider_share(o.rider_id, coalesce(d.trip_leg_fee_gmd, d.estimated_fee_gmd)),
      'earnings_retry_gmd', public.spectrum_rider_share(o.rider_id, case when d.retry_started_at is not null then d.retry_fee_gmd end),
      'earnings_return_gmd', public.spectrum_rider_share(o.rider_id, coalesce(d.return_pay_gmd,
          case when d.return_started_at is not null and coalesce(d.return_fee_gmd, 0) = 0 then public.spectrum_return_price(d.return_km) end)),
      'parcel', public.spectrum_stop_json(d, true),
      'calls', public.spectrum_calls(d),
      'return_from_lat', d.return_from_lat, 'return_from_lng', d.return_from_lng, 'return_km_measured', d.return_km_measured,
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
           'trip_earnings_gmd', (select public.spectrum_rider_share(o.rider_id, max(l.estimated_fee_gmd) filter (where l.trip_stop = 1)
                                       + coalesce(sum(public.spectrum_rider_base(l) - coalesce(l.trip_leg_fee_gmd, 0))
                                                  filter (where coalesce(l.return_fee_gmd, 0) = 0), 0))
                                   from public.deliveries l where l.trip_id = d.trip_id)) end
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;


-- (from SQL 0046)
create or replace function public.rider_complete(p_delivery uuid, p_photo text, p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  v_d public.deliveries;
  v_type text := coalesce(p->>'type', 'recipient');
begin
  select * into v_d from public.deliveries where id = p_delivery for update;
  -- An app that is not updated yet: "returned" now means "handed back, waiting for the sender to confirm".
  if v_type = 'returned' then return public.rider_handed_back(p_delivery, p_photo); end if;
  if v_d.status <> 'on_the_way' then raise exception 'Start the delivery to the recipient first'; end if;
  if coalesce(btrim(p_photo), '') = '' or p_photo not like p_delivery::text || '/%' then
    raise exception 'Please take the proof-of-delivery photo';
  end if;
  if v_type = 'someone_else' then
    if coalesce(btrim(p->>'name'), '') = '' or coalesce(btrim(p->>'relationship'), '') = ''
       or coalesce(btrim(p->>'phone'), '') = '' or coalesce(btrim(p->>'how'), '') = '' then
      raise exception 'Enter the name, relationship and phone of the person, and how the recipient agreed';
    end if;
  elsif v_type <> 'recipient' then
    raise exception 'Unknown handover';
  end if;
  if v_d.retry_started_at is not null and v_d.retry_method = 'cash' and v_d.retry_paid_at is null then
    raise exception 'Collect the D% cash for the second try first', v_d.retry_fee_gmd;
  end if;
  if v_d.payment_status <> 'paid' then
    raise exception 'The delivery must be paid before the parcel is handed over';
  end if;

  update public.deliveries
     set status = 'delivered', delivered_at = now(), delivery_photo_path = p_photo,
         handover_type = v_type,
         handover_name = case when v_type = 'someone_else' then left(btrim(p->>'name'), 120) end,
         handover_relationship = case when v_type = 'someone_else' then left(btrim(p->>'relationship'), 80) end,
         handover_phone = case when v_type = 'someone_else' then left(btrim(p->>'phone'), 40) end,
         handover_how = case when v_type = 'someone_else' then left(btrim(p->>'how'), 40) end,
         updated_at = now()
   where id = p_delivery;
  update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  perform public.spectrum_log_event(p_delivery, 'delivered',
    'on_the_way', 'delivered', jsonb_build_object('handover', v_type));
  -- The next drop-off starts by itself; after the last one the sender is asked about parcels not delivered.
  perform public.spectrum_next_step(p_delivery);
  perform public.spectrum_ask_sender(p_delivery);
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true,
    'message', 'Delivered. Well done!'
      || coalesce(' Next: ' || public.spectrum_trip_next_text(p_delivery) || '.', ''),
    'next', public.spectrum_trip_next(p_delivery),
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;


-- (from SQL 0046)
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
    v_until := null; -- no waiting time at a drop-off
    perform public.spectrum_log_event(p_delivery, 'rider_arrived_destination', d.status, d.status,
      jsonb_build_object('test_mode', v_test, 'metres', round(coalesce(v_km, -1) * 1000)));
    perform public.spectrum_push(d.customer_id, 'Your rider is at the destination',
      format('%s · Handing over to the recipient now.', d.reference),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  end if;
  return jsonb_build_object('ok', true,
    'message', case when v_test then 'Arrived (test mode: location not checked).'
                    when not v_at_pickup then 'Arrived. Hand over the parcel. Nobody there? Call the recipient and the sender.'
                    else 'Arrived. The 10-minute waiting time has started.' end,
    'wait_until', v_until);
end;
$$;


-- (from SQL 0046)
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
   order by public.spectrum_work_order(d), coalesce(d.trip_stop, 1), o.decided_at desc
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


-- (from SQL 0046)
create or replace function public.spectrum_rider_money(p_rider uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with done as (
    select d.*, o.rider_id
      from public.delivery_offers o
      join public.deliveries d on d.id = o.delivery_id
     where o.rider_id = p_rider and o.status in ('accepted', 'completed')
  ), sums as (
    select
      coalesce((select sum(coalesce(final_paid_gmd, estimated_fee_gmd)) from done where paid_via = 'cash'), 0)
      + coalesce((select sum(retry_fee_gmd) from done where retry_paid_via = 'cash'), 0) as cash_collected,
      coalesce((select sum(public.spectrum_rider_share(p_rider, public.spectrum_rider_base(d)))
                  from public.deliveries d join done x on x.id = d.id where d.status in ('delivered', 'returned')), 0) as earned,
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


-- (from SQL 0016)
create or replace function public.staff_money()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
begin
  return jsonb_build_object(
    'is_admin', exists (select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role = 'admin'),
    'riders', coalesce((select jsonb_agg(public.spectrum_rider_money(r.user_id) || jsonb_build_object(
          'name', coalesce(nullif(btrim(r.display_name), ''), p.full_name),
          'payout_method', a.payout_method, 'payout_bank', a.payout_bank,
          'payout_name', a.payout_name, 'payout_number', a.payout_number)
        order by coalesce(nullif(btrim(r.display_name), ''), p.full_name))
      from public.riders r
      join public.profiles p on p.id = r.user_id
      left join public.rider_applications a on a.user_id = r.user_id
     where r.approved_at is not null), '[]'::jsonb),
    'return_charges', coalesce((select jsonb_agg(jsonb_build_object(
          'id', d.id, 'reference', d.reference, 'sender_name', d.sender_name,
          'amount', public.spectrum_sender_owes(d), 'returned_at', coalesce(d.returned_at, d.return_handed_at))
          order by coalesce(d.returned_at, d.return_handed_at) desc)
      from public.deliveries d
     where (d.status = 'returned' or d.return_handed_at is not null) and public.spectrum_sender_owes(d) > 0), '[]'::jsonb));
end;
$$;


-- (from SQL 0047)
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

  -- Parcels not delivered: no answer from the sender in time = the parcel goes back.
  perform public.spectrum_undelivered_tick();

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
       -- Mobile money and Bank Card: riders are asked only after the payment is confirmed.
       and not public.spectrum_waits_for_payment(x.payment_method_preference, x.payment_status, x.final_paid_gmd)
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


-- (from SQL 0047)
create or replace function public.spectrum_payment_succeeded(
  p_payment uuid, p_amount numeric, p_tx_id text, p_tx_ref text, p_paid_with text, p_test boolean, p_raw jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  p public.payments;
  d public.deliveries;
  v_total numeric;
begin
  select * into p from public.payments where id = p_payment for update;
  if not found then return jsonb_build_object('ok', false, 'message', 'payment not found'); end if;
  if p.status in ('paid', 'refund_requested', 'refunded') then return jsonb_build_object('ok', true, 'message', 'already handled'); end if;
  if coalesce(p_amount, 0) < p.amount_gmd then
    update public.payments set status = 'failed', raw = coalesce(p_raw, '{}'::jsonb),
      refund_message = format('Paid %s but %s was due', p_amount, p.amount_gmd) where id = p.id;
    return jsonb_build_object('ok', false, 'message', 'amount too low');
  end if;
  update public.payments set status = 'paid', paid_at = now(), transaction_id = nullif(btrim(p_tx_id), ''),
    transaction_reference = nullif(btrim(p_tx_ref), ''), paid_with = p_paid_with,
    test_mode = coalesce(p_test, test_mode), raw = coalesce(p_raw, '{}'::jsonb)
   where id = p.id;

  select * into d from public.deliveries where id = p.delivery_id for update;
  -- The extra charge for a second try: the rider goes as soon as it is paid.
  if p.purpose = 'second_try' then
    if d.status = 'not_available' and d.return_handed_at is null and d.retry_ready_at is null and d.retry_started_at is null then
      update public.deliveries
         set retry_method = 'online', retry_fee_gmd = p.amount_gmd, retry_paid_at = now(),
             retry_paid_via = case when coalesce(p_test, true) then 'modempay_test' else 'modempay' end,
             retry_ready_at = now(), decide_until = null, updated_at = now()
       where id = d.id;
      perform public.spectrum_log_event(d.id, 'second_try_paid', d.status, d.status, jsonb_build_object('amount', p.amount_gmd));
      perform public.spectrum_push(d.customer_id, 'Payment received',
        format('%s · D%s paid. The rider tries to deliver to %s again.', d.reference, p.amount_gmd, d.recipient_name),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
      perform public.spectrum_tell_rider(d.id, 'Try the recipient again',
        format('%s · The sender paid. Please go to %s again.', d.reference, d.recipient_name));
      perform public.spectrum_next_step(d.id);
      return jsonb_build_object('ok', true, 'message', 'second try paid');
    end if;
    update public.payments set status = 'refund_requested', refund_requested_at = now(),
      refund_message = 'The second try was no longer possible – refunded automatically' where id = p.id;
    perform public.spectrum_request_refund(p.id);
    perform public.spectrum_push(d.customer_id, 'Refund on its way',
      format('%s · The second try was no longer possible. D%s goes back to the account you paid from.', d.reference, p.amount_gmd),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    return jsonb_build_object('ok', true, 'message', 'refund requested');
  end if;

  if d.status = 'cancelled' or d.payment_status = 'paid' then
    -- Cancelled, or paid twice: give this payment back.
    update public.payments set status = 'refund_requested', refund_requested_at = now(),
      refund_message = case when d.status = 'cancelled' then 'Delivery cancelled – refunded automatically'
                            else 'Paid twice – the extra payment is refunded automatically' end
     where id = p.id;
    perform public.spectrum_request_refund(p.id);
    if d.status <> 'cancelled' then
      perform public.spectrum_push(d.customer_id, 'You paid twice – refund on its way',
        format('%s · The extra D%s goes back to the account you paid from.', d.reference, p.amount_gmd),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    end if;
    return jsonb_build_object('ok', true, 'message', 'refund requested');
  end if;

  v_total := coalesce(d.final_paid_gmd, 0) + p.amount_gmd;
  update public.deliveries
     set final_paid_gmd = v_total,
         payment_status = case when v_total >= d.estimated_fee_gmd then 'paid' else payment_status end,
         paid_at = case when v_total >= d.estimated_fee_gmd then now() else paid_at end,
         paid_via = case when coalesce(p_test, true) then 'modempay_test' else 'modempay' end,
         updated_at = now()
   where id = d.id;
  perform public.spectrum_log_event(d.id, 'payment_confirmed_modempay', d.status, d.status,
    jsonb_build_object('amount', p.amount_gmd, 'total_paid', v_total, 'with', p_paid_with, 'test_mode', p_test));
  perform public.spectrum_push(d.customer_id, 'Payment received',
    format('%s · D%s paid%s. Thank you!%s', d.reference, p.amount_gmd, case when p_test then ' (TEST)' else '' end,
           case when d.status = 'submitted' and d.scheduled_for is null and v_total >= d.estimated_fee_gmd
                then ' We are now looking for a rider.' else '' end),
    jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  -- Ask a rider straight away. A problem here must never undo the payment.
  begin
    perform public.spectrum_dispatch_tick();
  exception when others then null;
  end;
  return jsonb_build_object('ok', true, 'message', 'marked paid');
end;
$$;


-- (from SQL 0046)
create or replace function public.customer_payment(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries; p public.payments;
begin
  -- Several drop-offs: money and rider search belong to the whole trip (kept on drop-off 1).
  p_delivery := public.spectrum_trip_lead(p_delivery);
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid();
  if not found then raise exception 'Delivery not found'; end if;
  select * into p from public.payments where delivery_id = d.id and purpose = 'delivery' order by created_at desc limit 1;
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


-- (from SQL 0046)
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
      'reference', d.reference,
      -- This delivery with everything the tracking screen needs (same fields as each stop of a trip).
      'parcel', public.spectrum_stop_json(d, true),
      'pickup', jsonb_build_object('name', d.sender_name, 'phones', to_jsonb(d.sender_phones), 'label', d.pickup_label,
          'is_me', public.spectrum_is_me(d.sender_name, d.sender_phones),
          'arrived_at', d.arrived_pickup_at),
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
                            and d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available')
                            and rd.last_lat is not null
                          limit 1))
    into v_result
    from public.deliveries d
   where d.id = p_delivery;
  return v_result;
end;
$$;


-- (from SQL 0046)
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
                                      order by o.offered_at desc, public.spectrum_work_order(dl), coalesce(dl.trip_stop, 1)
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
               'parcel', public.spectrum_stop_json(d, true),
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


-- (from SQL 0022)
create or replace function public.customer_share_link(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid() for update;
  if not found then raise exception 'Delivery not found'; end if;
  if d.status in ('delivered', 'cancelled', 'returned') then raise exception 'This delivery has ended'; end if;
  if d.share_token is null then
    update public.deliveries
       set share_token = replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')
     where id = p_delivery
     returning * into d;
  end if;
  return jsonb_build_object('token', d.share_token, 'reference', d.reference);
end;
$$;


-- (from SQL 0046)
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
  if v_d.status in ('delivered', 'cancelled', 'returned') then
    return jsonb_build_object('ok', false, 'message', 'This booking is already finished');
  end if;
  if v_d.trip_id is not null and v_d.status in ('collected', 'on_the_way', 'not_available') then
    -- 'completed' (not 'released'): the rider keeps the other drop-offs and any cash stays on their account.
    update public.delivery_offers set status = 'completed', completed_at = now()
     where delivery_id = p_delivery and status = 'accepted';
    update public.deliveries
       set status = 'cancelled', cancelled_at = now(), updated_at = now(),
           change_due_gmd = case when recipient_absent_at is null and payment_status = 'paid' then trip_leg_fee_gmd end
     where id = p_delivery;
    perform public.spectrum_log_event(p_delivery, 'cancelled_by_dispatch', v_d.status, 'cancelled',
      jsonb_build_object('reason', left(coalesce(btrim(p_reason), ''), 300), 'drop_off', v_d.trip_stop));
    perform public.spectrum_next_step(p_delivery);
    perform public.spectrum_ask_sender(p_delivery);
    return jsonb_build_object('ok', true, 'message', 'This drop-off is cancelled; the others continue.'
      || case when v_d.recipient_absent_at is null then format(' Please return D%s to the customer.', v_d.trip_leg_fee_gmd) else '' end);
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


-- (from SQL 0046)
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
  if d.return_started_at is not null or d.retry_started_at is not null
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


-- (from SQL 0046)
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
   order by (x.status <> 'on_the_way'), coalesce(x.trip_stop, 1), o.offered_at desc limit 1;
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


-- (from SQL 0046)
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
      when 'delivered' then 'Delivered to ' || coalesce(new.recipient_name, 'the recipient') || '.'
      when 'returned' then 'You have your parcel for ' || coalesce(new.recipient_name, 'the recipient') || ' back.'
      when 'not_available' then coalesce(new.recipient_name, 'The recipient') || ' could not be reached. '
        || case when new.retry_failed_at is not null then 'Your parcel is coming back to you. Returning it is free.'
                when exists (select 1 from public.deliveries t where t.trip_id = new.trip_id and t.id <> new.id and t.status = 'collected')
                  then v_rider || ' goes on to the next drop-off. After the last one you choose: get this parcel back or try again.'
                else 'Your parcel is coming back to you for free. Tap to try again instead.' end
      -- Only when SmileYobu cancelled it (not the customer's own cancellation).
      when 'cancelled' then case when auth.uid() is distinct from new.customer_id
                                 then case when new.trip_id is not null and old.status in ('collected', 'on_the_way', 'not_available')
                                           then 'SmileYobu cancelled the drop-off to ' || coalesce(new.recipient_name, 'the recipient') || '.'
                                           else 'SmileYobu cancelled your delivery.' end end
      else null end;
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


-- (from SQL 0046)
create or replace function public.spectrum_tell_rider_cancelled()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_rider uuid;
  v_who text;
begin
  if new.status = 'cancelled' and old.status is distinct from 'cancelled'
     and old.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available') then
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
    if new.trip_id is not null and old.status in ('collected', 'on_the_way', 'not_available') then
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


-- (from SQL 0046)
create or replace function public.spectrum_refund_on_cancel()
returns trigger language plpgsql security definer set search_path = '' as $$
declare p public.payments;
begin
  -- One drop-off of a trip cancelled after collection: the payment still covers the others,
  -- so nothing is refunded automatically (Dispatch returns that part, see change_due_gmd).
  if new.trip_id is not null and old.status in ('collected', 'on_the_way', 'not_available') then return null; end if;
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


-- (from SQL 0014)
create or replace function public.guard_paid_handover()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- SmileYobu pilot rule: no handover until the delivery is paid (a return is settled afterwards).
  if new.status::text = 'delivered' and old.status::text is distinct from 'delivered'
     and coalesce(new.payment_status, 'awaiting') <> 'paid'
     and new.handover_type is distinct from 'returned' then
    raise exception 'The delivery must be paid before the parcel is handed over';
  end if;
  -- Second try paid in cash: the extra charge first.
  if new.status::text = 'delivered' and old.status::text is distinct from 'delivered'
     and new.retry_started_at is not null and new.retry_method = 'cash' and new.retry_paid_at is null then
    raise exception 'Collect the cash for the second try before handing over the parcel';
  end if;
  return new;
end;
$$;


-- (from SQL 0035)
create or replace function public.spectrum_chat_closes_at(p_delivery uuid)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select case
    when d.status = 'delivered' then coalesce(d.delivered_at, d.updated_at) + interval '10 minutes'
    when d.status = 'returned' then coalesce(d.returned_at, d.updated_at) + interval '10 minutes'
    when d.status = 'cancelled' then coalesce(d.cancelled_at, d.updated_at) + interval '10 minutes'
    else null end
  from public.deliveries d where d.id = p_delivery;
$$;


-- (from SQL 0031)
create or replace function public.customer_rate_tags(p_delivery uuid, p_stars integer, p_comment text, p_tags text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_tags text[];
  v_text text;
begin
  if p_stars is null or p_stars not between 1 and 5 then raise exception 'Choose 1 to 5 stars'; end if;
  select coalesce(array_agg(distinct left(btrim(t), 40)), '{}') into v_tags
    from unnest(coalesce(p_tags, '{}')) t where btrim(t) <> '';
  v_text := concat_ws(' — ', nullif(array_to_string(v_tags, ' · '), ''), nullif(left(btrim(coalesce(p_comment, '')), 500), ''));
  update public.deliveries
     set customer_rating = p_stars, rating_tags = v_tags, rating_comment = nullif(v_text, ''),
         rated_at = now(), updated_at = now()
   where id = p_delivery and customer_id = auth.uid() and status in ('delivered', 'returned');
  if not found then raise exception 'You can rate a delivery once it is delivered'; end if;
  return jsonb_build_object('ok', true, 'message', 'Thank you for your rating');
end;
$$;


-- (from SQL 0046)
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
              and (t.status not in ('delivered', 'cancelled', 'returned') or t.rating_reminded_at is not null or t.customer_rating is not null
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


-- (from SQL 0046)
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
      a := case when i = 1 then public.rider_advance(ids[1], 'on_the_way') end; -- 2 and 3 start by themselves
      if (select status from public.deliveries where id = ids[i]) <> 'on_the_way' then raise exception 'drop-off %: %', i, a->>'message'; end if;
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

    v_step := 'Recipient not available: next stop, then ask, return, sender confirms';
    perform set_config('request.jwt.claim.sub', v_customer::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_customer, 'role', 'authenticated')::text, true);
    t := public.create_trip(v_booking);
    select array_agg((x->>'delivery_id')::uuid order by (x->>'stop')::int) into ids from jsonb_array_elements(t->'stops') x;
    delete from public.delivery_offers where delivery_id = any(ids);
    insert into public.delivery_offers (delivery_id, rider_id, status, expires_at)
    values (ids[1], v_rider, 'pending', now() + interval '2 minutes');
    perform set_config('request.jwt.claim.sub', v_rider::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_rider, 'role', 'authenticated')::text, true);
    perform public.rider_respond_offer((select id from public.delivery_offers where delivery_id = ids[1]), true, null);
    perform public.rider_advance(ids[1], 'heading_to_pickup');
    perform public.rider_arrived(ids[1], 13.4400, -16.6800);
    perform public.rider_confirm_cash(ids[1]);
    perform public.rider_advance(ids[1], 'collected');
    perform public.rider_advance(ids[1], 'on_the_way');
    perform public.rider_arrived(ids[1], 13.4130, -16.6800);
    perform public.rider_not_available(ids[1]);
    if (select string_agg(status::text, ',' order by trip_stop) from public.deliveries where id = any(ids)) <> 'not_available,on_the_way,collected' then
      raise exception 'the next drop-off did not start by itself';
    end if;
    for i in 2..3 loop
      perform public.rider_arrived(ids[i], (t->'stops'->(i - 1)->>'lat')::float8, (t->'stops'->(i - 1)->>'lng')::float8);
      perform public.rider_complete(ids[i], ids[i]::text || '/test.jpg', '{"type":"recipient"}'::jsonb);
    end loop;
    if (select decide_until from public.deliveries where id = ids[1]) is null then raise exception 'the sender was not asked'; end if;
    update public.deliveries set decide_until = now() - interval '1 second' where id = ids[1];
    perform public.spectrum_undelivered_tick();
    perform public.rider_handed_back(ids[1], ids[1]::text || '/back.jpg');
    if (select status from public.deliveries where id = ids[1]) <> 'not_available' then raise exception 'returned before the sender confirmed'; end if;
    perform set_config('request.jwt.claim.sub', v_customer::text, true);
    perform set_config('request.jwt.claims', jsonb_build_object('sub', v_customer, 'role', 'authenticated')::text, true);
    perform public.customer_confirm_return(ids[1]);
    if (select status from public.deliveries where id = ids[1]) <> 'returned' then raise exception 'not saved as returned'; end if;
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


-- Older returns were saved as "delivered": correct them (also deliveries that are being returned right now).
do $$
begin
  perform set_config('session_replication_role', 'replica', true); -- no notifications for this correction
exception when others then null;
end $$;
update public.deliveries set status = 'returned', returned_at = coalesce(returned_at, delivered_at)
 where status = 'delivered' and handover_type = 'returned';
update public.deliveries set status = 'not_available', return_fee_gmd = null,
       return_from_lat = coalesce(return_from_lat, destination_lat), return_from_lng = coalesce(return_from_lng, destination_lng),
       return_km = coalesce(return_km, estimated_km)
 where status = 'on_the_way' and return_started_at is not null;
do $$
begin
  perform set_config('session_replication_role', 'origin', true);
exception when others then null;
end $$;

revoke all on function public.spectrum_return_price(numeric) from public, anon, authenticated;
revoke all on function public.spectrum_second_try_price(numeric) from public, anon, authenticated;
revoke all on function public.spectrum_rider_base(public.deliveries) from public, anon, authenticated;
revoke all on function public.spectrum_sender_owes(public.deliveries) from public, anon, authenticated;
revoke all on function public.spectrum_phone7(text) from public, anon, authenticated;
revoke all on function public.spectrum_phones7(text[]) from public, anon, authenticated;
revoke all on function public.spectrum_is_me(text, text[]) from public, anon, authenticated;
revoke all on function public.spectrum_calls(public.deliveries) from public, anon, authenticated;
revoke all on function public.spectrum_work_order(public.deliveries) from public, anon, authenticated;
revoke all on function public.spectrum_phase(public.deliveries) from public, anon, authenticated;
revoke all on function public.spectrum_stop_json(public.deliveries, boolean) from public, anon, authenticated;
revoke all on function public.spectrum_trip_json(uuid, boolean) from public, anon, authenticated;
revoke all on function public.spectrum_trip_next(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_trip_next_text(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_tell_rider(uuid, text, text) from public, anon, authenticated;
revoke all on function public.spectrum_lock_trip(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_next_step(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_start_return(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_ask_sender(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_undelivered_tick() from public, anon, authenticated;
revoke all on function public.spectrum_my_undelivered(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_confirm_return(uuid, text) from public, anon, authenticated;
revoke all on function public.rider_call_logged(uuid, text) from public, anon, authenticated;
revoke all on function public.rider_not_available(uuid, text) from public, anon, authenticated;
revoke all on function public.rider_recipient_absent(uuid) from public, anon, authenticated;
revoke all on function public.rider_start_return(uuid) from public, anon, authenticated;
revoke all on function public.rider_confirm_extra(uuid) from public, anon, authenticated;
revoke all on function public.rider_return_km(uuid, numeric) from public, anon, authenticated;
revoke all on function public.rider_handed_back(uuid, text) from public, anon, authenticated;
revoke all on function public.customer_second_try_quote(uuid, numeric) from public, anon, authenticated;
revoke all on function public.customer_second_try(uuid, text, numeric) from public, anon, authenticated;
revoke all on function public.customer_choose_return(uuid) from public, anon, authenticated;
revoke all on function public.customer_confirm_return(uuid) from public, anon, authenticated;
revoke all on function public.dispatch_confirm_return(uuid) from public, anon, authenticated;
revoke all on function public.dispatch_return_fee_received(uuid) from public, anon, authenticated;
revoke all on function public.customer_share_trip(uuid) from public, anon, authenticated;
revoke all on function public.save_shared_delivery(text) from public, anon, authenticated;
revoke all on function public.my_shared_deliveries() from public, anon, authenticated;
revoke all on function public.remove_shared_delivery(uuid) from public, anon, authenticated;
grant execute on function public.rider_call_logged(uuid, text) to authenticated;
grant execute on function public.rider_not_available(uuid, text) to authenticated;
grant execute on function public.rider_recipient_absent(uuid) to authenticated;
grant execute on function public.rider_start_return(uuid) to authenticated;
grant execute on function public.rider_confirm_extra(uuid) to authenticated;
grant execute on function public.rider_return_km(uuid, numeric) to authenticated;
grant execute on function public.rider_handed_back(uuid, text) to authenticated;
grant execute on function public.customer_second_try_quote(uuid, numeric) to authenticated;
grant execute on function public.customer_second_try(uuid, text, numeric) to authenticated;
grant execute on function public.customer_choose_return(uuid) to authenticated;
grant execute on function public.customer_confirm_return(uuid) to authenticated;
grant execute on function public.dispatch_confirm_return(uuid) to authenticated;
grant execute on function public.dispatch_return_fee_received(uuid) to authenticated;
grant execute on function public.customer_share_trip(uuid) to authenticated;
grant execute on function public.save_shared_delivery(text) to authenticated;
grant execute on function public.my_shared_deliveries() to authenticated;
grant execute on function public.remove_shared_delivery(uuid) to authenticated;

revoke all on function public.public_track(text) from public;
grant execute on function public.public_track(text) to anon, authenticated;

-- Every minute: no answer from the sender = the parcel goes back (also when no phone is open).
do $$
begin
  perform cron.unschedule(jobid) from cron.job where jobname = 'smileyobu_undelivered';
  perform cron.schedule('smileyobu_undelivered', '* * * * *', 'select public.spectrum_undelivered_tick()');
exception when others then
  raise notice 'pg_cron not available – the check runs whenever a phone checks in';
end $$;

commit;

-- Check: 8 lines OK, then "left behind" 0, then "Returned parcels saved as delivered" 0.
select * from public.spectrum_trip_selftest()
union all
select 'Returned parcels saved as delivered (must be 0)', count(*)::text from public.deliveries where status = 'delivered' and handover_type = 'returned';
