-- SmileYobu · SQL 023: the rider must tap "I have arrived" before taking cash, collecting
-- the parcel, handing it over or reporting the recipient absent. Plus a pilot test mode:
-- while it is on, "I have arrived" is accepted from anywhere (owner testing from abroad).
-- Turn test mode OFF before launch (see the last lines). Safe to run again.

begin;

-- App-wide settings (only the server reads them).
create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.app_settings enable row level security;
insert into public.app_settings (key, value) values ('pilot_test_mode', 'true'::jsonb)
  on conflict (key) do nothing;

create or replace function public.spectrum_test_mode()
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select value = 'true'::jsonb from public.app_settings where key = 'pilot_test_mode'), false);
$$;
revoke all on function public.spectrum_test_mode() from public, anon, authenticated;

-- "I have arrived": 150 m check, skipped in test mode (recorded in the event).
create or replace function public.rider_arrived(p_delivery uuid, p_lat double precision, p_lng double precision)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_km double precision;
  v_at_pickup boolean;
  v_until text;
  v_test boolean := public.spectrum_test_mode();
begin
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

-- The order is checked on the server too, whatever the phone does.
create or replace function public.spectrum_require_arrival()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Parcel collected: only after arriving at the pickup.
  if new.status = 'collected' and old.status in ('assigned', 'heading_to_pickup')
     and new.arrived_pickup_at is null then
    raise exception 'Tap "I have arrived at the pickup" first';
  end if;
  -- Parcel delivered: only after arriving at the destination (a return to the sender is exempt).
  if new.status = 'delivered' and old.status in ('collected', 'on_the_way')
     and new.arrived_drop_at is null and new.return_started_at is null then
    raise exception 'Tap "I have arrived at the destination" first';
  end if;
  -- Recipient not available: only after arriving at the destination.
  if new.recipient_absent_at is not null and old.recipient_absent_at is null and new.arrived_drop_at is null then
    raise exception 'Tap "I have arrived at the destination" first';
  end if;
  -- Cash received: at the place where it is collected, after arriving there.
  if new.paid_via = 'cash' and new.payment_status = 'paid'
     and old.payment_status is distinct from 'paid' then
    if old.status in ('assigned', 'heading_to_pickup') and new.arrived_pickup_at is null then
      raise exception 'Tap "I have arrived at the pickup" before confirming the cash';
    end if;
    if old.status in ('collected', 'on_the_way') and new.arrived_drop_at is null then
      raise exception 'Tap "I have arrived at the destination" before confirming the cash';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists deliveries_require_arrival on public.deliveries;
create trigger deliveries_require_arrival
  before update on public.deliveries
  for each row execute function public.spectrum_require_arrival();

commit;

-- Check: expect test mode = true and the rule installed = 1.
select 'Pilot test mode (true while testing)' as item, public.spectrum_test_mode()::text as result
union all
select 'Arrive-first rule installed (expect 1)', count(*)::text from pg_trigger where tgname = 'deliveries_require_arrival';

-- BEFORE LAUNCH, switch test mode off with:
--   update public.app_settings set value = 'false'::jsonb, updated_at = now() where key = 'pilot_test_mode';
