-- SmileYobu pilot · Step 3: the real delivery flow on the server.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Nothing is deleted, so no "destructive" warning is expected.
--
-- Adds
--   * Payment status on each booking (awaiting / paid).
--   * Rider: move a delivery through its stages
--       assigned -> heading_to_pickup -> collected -> on_the_way -> delivered
--     with the agreed payment rules:
--       - "Pay now" and "Pay at pickup": the parcel cannot be collected until paid.
--       - Every delivery: no handover until paid.
--       - Cash is confirmed by the rider when it is in their hand.
--       - Mobile money / card: confirmed by the payment provider. Until Modem Pay
--         is connected, Dispatch confirms them ("Confirm payment (test)").
--   * Rider: list of their deliveries, earnings and statistics.
--   * Customer: delivery stage, payment status and the rider's live position.
-- Pilot: proof-of-delivery photo comes with photo storage (step 4).

begin;

-- 1. New columns ------------------------------------------------------------
alter table public.deliveries
  add column if not exists payment_status text not null default 'awaiting',
  add column if not exists paid_at timestamptz,
  add column if not exists paid_via text,
  add column if not exists heading_at timestamptz;

-- 2. Helpers (phones cannot call these) --------------------------------------

-- "Pay after delivery" was the earlier name of "Pay at delivery".
create or replace function public.spectrum_timing(p text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case when p = 'Pay after delivery' then 'Pay at delivery' else coalesce(p, '') end;
$$;

-- The rider's share of a delivery (trial 30% of the delivery charge).
create or replace function public.spectrum_rider_earnings(p_fee numeric)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select round(coalesce(p_fee, 0) * 0.30, 2);
$$;

-- One delivery in the shape the rider screens use.
create or replace function public.spectrum_rider_delivery_json(p_delivery uuid, p_offer uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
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
      'rider_earnings_gmd', public.spectrum_rider_earnings(d.estimated_fee_gmd),
      'payment_method', d.payment_method_preference,
      'payment_timing', public.spectrum_timing(d.payment_timing_preference),
      'payment_status', d.payment_status, 'paid_at', d.paid_at, 'paid_via', d.paid_via,
      'scheduled_for', d.scheduled_for, 'submitted_at', d.submitted_at,
      'heading_at', d.heading_at, 'collected_at', d.collected_at,
      'delivery_started_at', d.delivery_started_at, 'delivered_at', d.delivered_at,
      'cancelled_at', d.cancelled_at)
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;

-- Everything the rider Home needs (replaces the step 2 version).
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
      'estimated_km', d.estimated_km, 'fee_gmd', d.estimated_fee_gmd,
      'rider_earnings_gmd', public.spectrum_rider_earnings(d.estimated_fee_gmd),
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
   where o.rider_id = p_uid and o.status = 'accepted'
   order by o.decided_at desc
   limit 1;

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

-- 3. Rider functions -----------------------------------------------------------

-- Move the rider's current delivery to the next stage.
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
begin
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
         final_paid_gmd = case when p_to = 'delivered' then coalesce(final_paid_gmd, estimated_fee_gmd) else final_paid_gmd end,
         updated_at = now()
   where id = p_delivery;
  if p_to = 'delivered' then
    -- The rider is free for the next delivery.
    update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  end if;
  perform public.spectrum_log_event(p_delivery, 'stage', v_d.status, p_to::public.delivery_status,
    jsonb_build_object('rider_id', v_uid));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message', case p_to
      when 'heading_to_pickup' then 'On your way to the pickup'
      when 'collected' then 'Parcel collected'
      when 'on_the_way' then 'On your way to the recipient'
      else 'Delivered. Well done!' end,
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- Rider: the customer has paid in cash, and the cash is in the rider's hand.
create or replace function public.rider_confirm_cash(p_delivery uuid)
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
begin
  select * into v_o from public.delivery_offers
   where delivery_id = p_delivery and rider_id = v_uid and status = 'accepted'
   for update;
  if not found then
    raise exception 'This delivery is no longer yours. Please contact Dispatch';
  end if;
  select * into v_d from public.deliveries where id = p_delivery for update;
  v_timing := public.spectrum_timing(v_d.payment_timing_preference);
  if v_d.payment_method_preference is distinct from 'Cash' then
    raise exception 'This delivery is not paid in cash';
  end if;
  if v_d.payment_status = 'paid' then
    return jsonb_build_object('ok', true, 'message', 'Already paid',
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;
  if v_timing = 'Pay at pickup' and v_d.status not in ('assigned', 'heading_to_pickup') then
    raise exception 'Cash for this delivery is collected at the pickup';
  end if;
  if v_timing = 'Pay at delivery' and v_d.status <> 'on_the_way' then
    raise exception 'Cash for this delivery is collected at the destination';
  end if;
  update public.deliveries
     set payment_status = 'paid', paid_at = now(), paid_via = 'cash',
         final_paid_gmd = estimated_fee_gmd, updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'cash_received', null, null,
    jsonb_build_object('rider_id', v_uid, 'amount', v_d.estimated_fee_gmd));
  return jsonb_build_object('ok', true, 'message', 'Cash received',
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- Rider: one of their deliveries (current or past).
create or replace function public.rider_delivery(p_delivery uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_offer uuid;
begin
  select o.id into v_offer
    from public.delivery_offers o
   where o.delivery_id = p_delivery and o.rider_id = v_uid
     and o.status in ('accepted', 'completed', 'released')
   order by o.offered_at desc
   limit 1;
  if v_offer is null then
    raise exception 'Delivery not found';
  end if;
  return public.spectrum_rider_delivery_json(p_delivery, v_offer);
end;
$$;

-- Rider: deliveries, earnings and statistics in one answer.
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
      'missed_30d', count(*) filter (where o.status = 'expired'))
    into v_stats
    from public.delivery_offers o
   where o.rider_id = v_uid and o.offered_at > now() - interval '30 days';

  return jsonb_build_object('deliveries', v_list, 'stats', v_stats);
end;
$$;

-- 4. Dispatch: confirm an electronic payment (test, until Modem Pay is connected).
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

-- 5. Customer: stage, payment and the rider's position (replaces step 2 version).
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
      'payment_status', d.payment_status,
      'paid_via', d.paid_via,
      'heading_at', d.heading_at, 'collected_at', d.collected_at,
      'delivery_started_at', d.delivery_started_at, 'delivered_at', d.delivered_at,
      -- First name only, for the rider's privacy.
      'rider_name', (select split_part(btrim(p.full_name), ' ', 1)
                       from public.delivery_offers o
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

-- 6. Dispatch board with payment details (replaces step 2 version).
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

-- 7. Who may call what ----------------------------------------------------------
revoke all on function public.spectrum_timing(text) from public, anon, authenticated;
revoke all on function public.spectrum_rider_earnings(numeric) from public, anon, authenticated;
revoke all on function public.spectrum_rider_delivery_json(uuid, uuid) from public, anon, authenticated;
revoke all on function public.spectrum_rider_state(uuid) from public, anon, authenticated;

revoke all on function public.rider_advance(uuid, text) from public, anon;
revoke all on function public.rider_confirm_cash(uuid) from public, anon;
revoke all on function public.rider_delivery(uuid) from public, anon;
revoke all on function public.rider_overview() from public, anon;
revoke all on function public.dispatch_confirm_payment(uuid) from public, anon;
revoke all on function public.my_delivery_status(uuid) from public, anon;
revoke all on function public.dispatch_board() from public, anon;

grant execute on function public.rider_advance(uuid, text) to authenticated;
grant execute on function public.rider_confirm_cash(uuid) to authenticated;
grant execute on function public.rider_delivery(uuid) to authenticated;
grant execute on function public.rider_overview() to authenticated;
grant execute on function public.dispatch_confirm_payment(uuid) to authenticated;
grant execute on function public.my_delivery_status(uuid) to authenticated;
grant execute on function public.dispatch_board() to authenticated;

commit;

-- Check. Expected: "New columns" 4 and "Step 3 functions" 9.
select 'New columns (expect 4)' as item, count(*)::text as result
  from information_schema.columns
 where table_schema = 'public' and table_name = 'deliveries'
   and column_name in ('payment_status', 'paid_at', 'paid_via', 'heading_at')
union all
select 'Step 3 functions (expect 9)', count(distinct p.proname)::text
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public'
   and p.proname in ('spectrum_timing', 'spectrum_rider_earnings', 'spectrum_rider_delivery_json',
     'rider_advance', 'rider_confirm_cash', 'rider_delivery', 'rider_overview',
     'dispatch_confirm_payment', 'my_delivery_status');
