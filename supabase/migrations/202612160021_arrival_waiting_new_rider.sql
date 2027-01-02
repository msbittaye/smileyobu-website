-- SmileYobu · SQL 021: rider "Arrived" (only within 150 m), 10-minute free waiting at pickup,
-- pickup no-show, "Find another rider" for the customer, and cancel reasons flagged for Dispatch.
-- No waiting charges (owner decision 11 Dec 2026). Safe to run again. Nothing is deleted.

begin;

alter table public.deliveries add column if not exists arrived_pickup_at timestamptz;
alter table public.deliveries add column if not exists arrived_drop_at timestamptz;
alter table public.deliveries add column if not exists pickup_no_show_at timestamptz;

-- True when the signed-in rider holds the accepted offer for this delivery.
create or replace function public.spectrum_is_my_delivery(p_delivery uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.delivery_offers o
                  where o.delivery_id = p_delivery and o.rider_id = auth.uid() and o.status = 'accepted');
$$;
revoke all on function public.spectrum_is_my_delivery(uuid) from public, anon, authenticated;

-- Rider taps "Arrived". Allowed only within 150 m of the pickup (before collection)
-- or of the destination (after collection). Starts the free waiting time.
create or replace function public.rider_arrived(p_delivery uuid, p_lat double precision, p_lng double precision)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_km double precision;
  v_at_pickup boolean;
  v_until text;
begin
  if auth.uid() is null or not public.spectrum_is_my_delivery(p_delivery) then
    raise exception 'This is not your delivery';
  end if;
  if p_lat is null or p_lng is null then
    raise exception 'Your location is not available. Turn on location and try again';
  end if;
  select * into d from public.deliveries where id = p_delivery for update;
  update public.riders set last_lat = p_lat, last_lng = p_lng, last_seen_at = now() where user_id = auth.uid();

  if d.status in ('assigned', 'heading_to_pickup') then
    v_at_pickup := true;
    v_km := public.spectrum_km(p_lat, p_lng, d.pickup_lat, d.pickup_lng);
  elsif d.status in ('collected', 'on_the_way') then
    v_at_pickup := false;
    v_km := public.spectrum_km(p_lat, p_lng, d.destination_lat, d.destination_lng);
  else
    raise exception 'This delivery is not active';
  end if;

  if v_km is null or v_km > 0.15 then
    return jsonb_build_object('ok', false, 'message',
      format('You are about %s m from the %s. "Arrived" works within 150 m.',
             round(coalesce(v_km, 0) * 1000), case when v_at_pickup then 'pickup' else 'destination' end));
  end if;

  if v_at_pickup then
    update public.deliveries set arrived_pickup_at = coalesce(arrived_pickup_at, now()), updated_at = now()
     where id = p_delivery returning * into d;
    v_until := to_char(d.arrived_pickup_at + interval '10 minutes', 'HH24:MI');
    perform public.spectrum_log_event(p_delivery, 'rider_arrived_pickup', d.status, d.status, '{}'::jsonb);
    perform public.spectrum_push(d.customer_id, 'Your rider has arrived',
      format('%s · Waiting for you until %s (10 minutes, free).', d.reference, v_until),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  else
    update public.deliveries set arrived_drop_at = coalesce(arrived_drop_at, now()), updated_at = now()
     where id = p_delivery returning * into d;
    v_until := to_char(d.arrived_drop_at + interval '10 minutes', 'HH24:MI');
    perform public.spectrum_log_event(p_delivery, 'rider_arrived_destination', d.status, d.status, '{}'::jsonb);
    perform public.spectrum_push(d.customer_id, 'Your rider is at the destination',
      format('%s · Handing over to the recipient now.', d.reference),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  end if;
  return jsonb_build_object('ok', true, 'message', 'Arrived. The 10-minute waiting time has started.',
                            'wait_until', v_until);
end;
$$;

-- After 10 minutes of waiting at the pickup the rider may leave: the booking is
-- cancelled free of charge and recorded as a no-show.
create or replace function public.rider_pickup_no_show(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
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

-- Customer: the rider seems stuck → look for another rider (before arrival and collection).
create or replace function public.customer_find_another_rider(p_delivery uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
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

-- Waiting times for the customer, the rider and staff.
create or replace function public.delivery_waiting(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  if auth.uid() is null or public.spectrum_chat_role(p_delivery) is null then
    raise exception 'Not allowed';
  end if;
  select * into d from public.deliveries where id = p_delivery;
  return jsonb_build_object(
    'arrived_pickup_at', d.arrived_pickup_at, 'arrived_drop_at', d.arrived_drop_at,
    'pickup_no_show_at', d.pickup_no_show_at, 'now', now(), 'wait_minutes', 10);
end;
$$;

grant execute on function public.rider_arrived(uuid, double precision, double precision) to authenticated;
grant execute on function public.rider_pickup_no_show(uuid) to authenticated;
grant execute on function public.customer_find_another_rider(uuid, text) to authenticated;
grant execute on function public.delivery_waiting(uuid) to authenticated;

-- Cancel reasons that point to a rider breaking the rules are flagged for Dispatch.
create or replace function public.spectrum_flag_cancel_reason()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_reason text := lower(coalesce(new.details->>'reason', ''));
begin
  if new.event_type in ('cancelled_by_customer') and (
       v_reason like '%outside the app%' or v_reason like '%asked me to cancel%'
    or v_reason like '%not getting closer%' or v_reason like '%price disagreement%') then
    new.details := coalesce(new.details, '{}'::jsonb) || jsonb_build_object('check', true);
  end if;
  return new;
exception when others then
  return new;
end;
$$;

do $$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'delivery_events' and column_name = 'details')
     and exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'delivery_events' and column_name = 'event_type') then
    drop trigger if exists delivery_events_flag_reason on public.delivery_events;
    create trigger delivery_events_flag_reason before insert on public.delivery_events
      for each row execute function public.spectrum_flag_cancel_reason();
  end if;
end $$;

commit;

-- Check: expect 4 new functions and 3 new columns.
select 'New functions (expect 4)' as item, count(*)::text as result from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname in ('rider_arrived', 'rider_pickup_no_show', 'customer_find_another_rider', 'delivery_waiting')
union all
select 'New columns (expect 3)', count(*)::text from information_schema.columns
 where table_schema = 'public' and table_name = 'deliveries'
   and column_name in ('arrived_pickup_at', 'arrived_drop_at', 'pickup_no_show_at')
union all
select 'Cancel-reason flag installed (1 = yes)', count(*)::text from pg_trigger where tgname = 'delivery_events_flag_reason';
