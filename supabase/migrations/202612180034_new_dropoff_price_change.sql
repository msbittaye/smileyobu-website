-- SmileYobu · SQL 034: wrong pickup or drop-off address (or another place asked for) → new price, settled automatically.
--
-- Rider: "Change pickup address" (before collection) or "Change drop-off address" (after) – the booked
-- address/pin was wrong, or another place was asked for → the right place + new road distance.
--   * Within 1.5 km of the booked distance, or the same price: the drop-off just changes.
--   * HIGHER price: the customer must approve it in the app first. Declined → deliver to the
--     booked place at the booked price. Approved → the balance is due (Modem Pay "Pay the extra",
--     or the rider collects the balance in cash). No handover until it is paid.
--   * LOWER price: applied at once. Already paid by Modem Pay → the difference is refunded
--     automatically. Already paid in cash → recorded as change due (Dispatch returns it).
-- Prices always come from spectrum_fare (multiples of D5), so differences are never below D5.
-- Safe to run again.

begin;

alter table public.deliveries add column if not exists fare_status text;   -- awaiting_customer · approved · declined · applied
alter table public.deliveries add column if not exists fare_old_fee numeric;
alter table public.deliveries add column if not exists fare_new_fee numeric;
alter table public.deliveries add column if not exists fare_new_km numeric;
alter table public.deliveries add column if not exists fare_new_lat double precision;
alter table public.deliveries add column if not exists fare_new_lng double precision;
alter table public.deliveries add column if not exists fare_new_label text;
alter table public.deliveries add column if not exists fare_at timestamptz;
alter table public.deliveries add column if not exists fare_reason text;   -- wrong_address · recipient_request · sender_request
alter table public.deliveries add column if not exists fare_kind text;     -- pickup · drop
alter table public.deliveries add column if not exists fare_moved_km numeric;  -- right place ↔ booked place (straight line)
alter table public.deliveries add column if not exists change_due_gmd numeric;
alter table public.payments add column if not exists refund_amount_gmd numeric;

-- What is still to pay (0 when paid).
create or replace function public.spectrum_balance(d public.deliveries)
returns numeric language sql stable set search_path = '' as $$
  select case when d.payment_status = 'paid' then 0
              else greatest(coalesce(d.estimated_fee_gmd, 0) - coalesce(d.final_paid_gmd, 0), 0) end;
$$;

-- Applies the new drop-off and price, and settles what was already paid.
create or replace function public.spectrum_apply_new_fare(p_delivery uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  p public.payments;
  v_paid numeric;
  v_diff numeric;
begin
  select * into d from public.deliveries where id = p_delivery for update;
  v_paid := case when d.payment_status = 'paid' then coalesce(d.final_paid_gmd, d.estimated_fee_gmd)
                 else coalesce(d.final_paid_gmd, 0) end;
  update public.deliveries
     set destination_lat = case when d.fare_kind = 'pickup' then destination_lat else d.fare_new_lat end,
         destination_lng = case when d.fare_kind = 'pickup' then destination_lng else d.fare_new_lng end,
         destination_label = case when d.fare_kind = 'pickup' then destination_label
                                  else coalesce(nullif(d.fare_new_label, ''), d.destination_label) end,
         pickup_lat = case when d.fare_kind = 'pickup' then d.fare_new_lat else pickup_lat end,
         pickup_lng = case when d.fare_kind = 'pickup' then d.fare_new_lng else pickup_lng end,
         pickup_label = case when d.fare_kind = 'pickup' then coalesce(nullif(d.fare_new_label, ''), d.pickup_label) else pickup_label end,
         arrived_drop_at = case when d.fare_kind = 'pickup' then arrived_drop_at else null end,
         near_drop_told_at = case when d.fare_kind = 'pickup' then near_drop_told_at else null end,
         arrived_pickup_at = case when d.fare_kind = 'pickup' then null else arrived_pickup_at end,
         near_pickup_told_at = case when d.fare_kind = 'pickup' then null else near_pickup_told_at end,
         estimated_km = d.fare_new_km, estimated_fee_gmd = d.fare_new_fee,
         fare_status = case when d.fare_new_fee < d.estimated_fee_gmd then 'applied' else 'approved' end,
         updated_at = now()
   where id = d.id;

  if v_paid > d.fare_new_fee then
    -- Paid too much.
    v_diff := v_paid - d.fare_new_fee;
    update public.deliveries set final_paid_gmd = d.fare_new_fee, payment_status = 'paid' where id = d.id;
    if coalesce(d.paid_via, '') like 'modempay%' then
      select * into p from public.payments where delivery_id = d.id and status = 'paid'
       order by paid_at desc nulls last limit 1;
      if found then
        update public.payments set status = 'refund_requested', refund_requested_at = now(),
          refund_amount_gmd = least(v_diff, amount_gmd),
          refund_message = format('Part refund D%s – the drop-off changed and the price went down', v_diff)
         where id = p.id;
        update public.deliveries set refund_status = 'part_requested' where id = d.id;
        perform public.spectrum_request_refund(p.id);
      end if;
      perform public.spectrum_push(d.customer_id, 'Lower price – part refund on its way',
        format('%s · The address changed. New price D%s. D%s goes back to the account you paid from.', d.reference, d.fare_new_fee, v_diff),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    else
      update public.deliveries set change_due_gmd = v_diff where id = d.id;
      perform public.spectrum_push(d.customer_id, 'Lower price',
        format('%s · The address changed. New price D%s. SmileYobu will return the D%s you paid extra.', d.reference, d.fare_new_fee, v_diff),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    end if;
  elsif v_paid > 0 and v_paid < d.fare_new_fee then
    -- Paid before, now there is a balance.
    update public.deliveries set payment_status = 'awaiting', final_paid_gmd = v_paid where id = d.id;
    perform public.spectrum_push(d.customer_id, 'Balance to pay',
      format('%s · New price D%s. Already paid D%s, balance D%s%s.', d.reference, d.fare_new_fee, v_paid,
        d.fare_new_fee - v_paid,
        case when d.payment_method_preference = 'Cash' then ' – pay the rider at drop-off' else ' – tap to pay' end),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  end if;
  perform public.spectrum_log_event(d.id, 'fare_changed', d.status, d.status,
    jsonb_build_object('old_fee', d.estimated_fee_gmd, 'new_fee', d.fare_new_fee, 'new_km', d.fare_new_km,
                       'paid_before', v_paid));
end;
$$;
revoke all on function public.spectrum_apply_new_fare(uuid) from public, anon, authenticated;

-- Rider: the recipient wants it delivered somewhere else.
drop function if exists public.rider_new_dropoff(uuid, double precision, double precision, numeric, text);
drop function if exists public.rider_new_dropoff(uuid, double precision, double precision, numeric, text, text);
-- p_kind: 'drop' (after collection) or 'pickup' (before collection). p_km: road distance pickup → drop-off
-- with the corrected point. p_reason: wrong_address · recipient_request (drop) / sender_request (pickup).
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
begin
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

  if abs(p_km - coalesce(d.estimated_km, p_km)) <= 1.5 or v_fee = d.estimated_fee_gmd then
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
revoke all on function public.rider_change_address(uuid, text, double precision, double precision, numeric, text, text) from public, anon;
grant execute on function public.rider_change_address(uuid, text, double precision, double precision, numeric, text, text) to authenticated;

-- Customer: approve or decline a higher price.
create or replace function public.customer_decide_fare(p_delivery uuid, p_approve boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_rider uuid;
begin
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid() for update;
  if not found then raise exception 'Delivery not found'; end if;
  if d.fare_status is distinct from 'awaiting_customer' then
    return jsonb_build_object('ok', true, 'message', 'Already answered');
  end if;
  select o.rider_id into v_rider from public.delivery_offers o
   where o.delivery_id = d.id and o.status = 'accepted' order by o.offered_at desc limit 1;
  if p_approve then
    perform public.spectrum_apply_new_fare(d.id);
    perform public.spectrum_push(v_rider, 'New price approved',
      format('%s · Go to the corrected %s. New price D%s%s.', d.reference,
        case when d.fare_kind = 'pickup' then 'pickup' else 'drop-off' end, d.fare_new_fee,
        case when d.payment_method_preference = 'Cash' and d.payment_status = 'paid'
             then format(' – collect the balance D%s in cash', d.fare_new_fee - coalesce(d.final_paid_gmd, d.estimated_fee_gmd))
             when d.payment_method_preference = 'Cash' then ' – collect it in cash' else '' end),
      jsonb_build_object('kind', 'rider', 'delivery_id', d.id));
    return jsonb_build_object('ok', true, 'message', format('New price D%s approved.', d.fare_new_fee));
  end if;
  update public.deliveries set fare_status = 'declined' where id = d.id;
  perform public.spectrum_log_event(d.id, 'fare_declined', d.status, d.status,
    jsonb_build_object('new_fee', d.fare_new_fee));
  perform public.spectrum_push(v_rider, 'New price declined',
    format('%s · Use the booked %s at the booked price D%s.', d.reference,
      case when d.fare_kind = 'pickup' then 'pickup' else 'drop-off' end, d.estimated_fee_gmd),
    jsonb_build_object('kind', 'rider', 'delivery_id', d.id));
  return jsonb_build_object('ok', true, 'message', 'Declined. The rider delivers to the booked place at the booked price.');
end;
$$;
revoke all on function public.customer_decide_fare(uuid, boolean) from public, anon;
grant execute on function public.customer_decide_fare(uuid, boolean) to authenticated;

-- No handover while the customer has not answered a new price.
create or replace function public.spectrum_guard_fare_answer()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status in ('delivered', 'collected') and old.status is distinct from new.status and new.fare_status = 'awaiting_customer' then
    raise exception 'Wait for the customer to approve or decline the new price';
  end if;
  return new;
end;
$$;
drop trigger if exists deliveries_guard_fare_answer on public.deliveries;
create trigger deliveries_guard_fare_answer
  before update on public.deliveries
  for each row execute function public.spectrum_guard_fare_answer();

-- Cash: the balance after a price increase can be collected at the drop-off too.
create or replace function public.rider_confirm_cash(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_o public.delivery_offers;
  v_d public.deliveries;
  v_timing text;
  v_balance boolean;
begin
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
revoke all on function public.rider_confirm_cash(uuid) from public, anon;
grant execute on function public.rider_confirm_cash(uuid) to authenticated;

-- Modem Pay: a payment adds to what was paid before (balance after a price increase).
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
    format('%s · D%s paid%s. Thank you!', d.reference, p.amount_gmd, case when p_test then ' (TEST)' else '' end),
    jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  return jsonb_build_object('ok', true, 'message', 'marked paid');
end;
$$;
revoke all on function public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb) from public, anon, authenticated;
grant execute on function public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb) to service_role;

-- Customer card: balance and any price change.
create or replace function public.customer_payment(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries; p public.payments;
begin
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
    'change_due', d.change_due_gmd,
    'fare', case when d.fare_status is null then null else jsonb_build_object(
      'status', d.fare_status, 'old_fee', d.fare_old_fee, 'new_fee', d.fare_new_fee,
      'new_km', d.fare_new_km, 'new_label', d.fare_new_label, 'reason', d.fare_reason,
      'kind', coalesce(d.fare_kind, 'drop'), 'moved_km', d.fare_moved_km) end,
    'attempt', case when p.id is null then null else jsonb_build_object(
      'status', p.status, 'test_mode', p.test_mode, 'paid_with', p.paid_with,
      'refund_message', p.refund_message, 'created_at', p.created_at) end);
end;
$$;
revoke all on function public.customer_payment(uuid) from public, anon;
grant execute on function public.customer_payment(uuid) to authenticated;

-- Rider's view of a delivery: also the balance and any price change.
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
      'rider_earnings_gmd', public.spectrum_rider_share(o.rider_id, d.estimated_fee_gmd),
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
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;
revoke all on function public.spectrum_rider_delivery_json(uuid, uuid) from public, anon, authenticated;

commit;

select 'New drop-off / price change (expect 3)' as item, count(*)::text as result
  from pg_proc where proname in ('rider_change_address', 'customer_decide_fare', 'spectrum_apply_new_fare');
