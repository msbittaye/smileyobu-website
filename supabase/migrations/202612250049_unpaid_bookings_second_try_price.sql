-- SmileYobu · SQL 049: unpaid bookings end by themselves; price of a second try (owner, 25 Dec 2026).
-- Needs SQL 048 first. Run once in the SQL Editor. Safe to run again. No data is deleted.
--
--  * Mobile money / Bank Card not paid: a reminder after 15 minutes, cancelled after 1 hour.
--    Scheduled bookings: the same reminder, cancelled at the pickup time.
--    Somebody who opened the payment page in the last 10 minutes is not cancelled yet.
--  * A second try costs the normal price: D120 for the first 4 km, then D20 per km.
--  NOTE: old test bookings that were never paid are cancelled within a minute after this.

begin;

do $$
begin
  if to_regprocedure('public.spectrum_undelivered_tick()') is null then
    raise exception 'Please run SQL 048 first, then run this file again';
  end if;
end $$;

alter table public.deliveries
  add column if not exists unpaid_since timestamptz,
  add column if not exists unpaid_reminded_at timestamptz,
  add column if not exists cancel_note text;

-- Second try = a normal delivery from where the rider is to the recipient.
create or replace function public.spectrum_second_try_price(p_km numeric)
returns numeric language sql immutable set search_path = '' as $$
  select public.spectrum_fare(greatest(coalesce(p_km, 0), 0));
$$;

-- Until when an unpaid online booking is kept (null = nothing to pay now).
create or replace function public.spectrum_pay_by(d public.deliveries)
returns timestamptz language sql stable set search_path = '' as $$
  select case when d.status = 'submitted' and public.spectrum_waits_for_payment(d.payment_method_preference, d.payment_status, d.final_paid_gmd)
    then greatest(coalesce(d.unpaid_since, d.submitted_at) + interval '1 hour', d.scheduled_for) end;
$$;

create or replace function public.spectrum_unpaid_tick()
returns void language plpgsql security definer set search_path = '' as $$
declare d public.deliveries;
begin
  for d in select x.* from public.deliveries x
            where x.status = 'submitted' and coalesce(x.trip_stop, 1) = 1
              and coalesce(x.unpaid_since, x.submitted_at) < now() - interval '15 minutes'
              and public.spectrum_waits_for_payment(x.payment_method_preference, x.payment_status, x.final_paid_gmd)
              and (x.unpaid_reminded_at is null or public.spectrum_pay_by(x) <= now())
            order by x.submitted_at limit 50 for update skip locked
  loop
    if public.spectrum_pay_by(d) <= now() then
      -- Busy paying right now: wait for the answer of the payment page.
      if exists (select 1 from public.payments p where p.delivery_id = d.id and p.status = 'pending'
                   and p.created_at > now() - interval '10 minutes') then continue; end if;
      update public.deliveries
         set status = 'cancelled', cancelled_at = now(), updated_at = now(),
             cancel_note = case when d.scheduled_for is null then 'Not paid within 1 hour' else 'Not paid before the pickup time' end
       where id = d.id;
      perform public.spectrum_log_event(d.id, 'cancelled_unpaid', 'submitted', 'cancelled', jsonb_build_object('reason', 'Not paid in time'));
    elsif d.unpaid_reminded_at is null then
      update public.deliveries set unpaid_reminded_at = now() where id = d.id;
      perform public.spectrum_push(d.customer_id, 'Your booking is waiting for payment',
        format('%s · Pay D%s so that we can find your rider. Without payment %s the booking is cancelled.', d.reference, public.spectrum_balance(d),
               case when d.scheduled_for is null then 'within 45 minutes' else 'before the pickup time' end),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    end if;
  end loop;
end;
$$;

-- (from SQL 0047)
create or replace function public.spectrum_search_after_payment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_before boolean := public.spectrum_waits_for_payment(old.payment_method_preference, old.payment_status, old.final_paid_gmd);
  v_after boolean := public.spectrum_waits_for_payment(new.payment_method_preference, new.payment_status, new.final_paid_gmd);
begin
  if new.status = 'submitted' and coalesce(new.trip_stop, 1) = 1 and v_before is distinct from v_after then
    if v_after then
      -- Changed from cash to online payment: the hour to pay starts now.
      new.unpaid_since := now(); new.unpaid_reminded_at := null;
      update public.delivery_offers set status = 'withdrawn', decided_at = now()
       where delivery_id = new.id and status = 'pending';
    elsif public.spectrum_search_from(new.dispatch_search_from, new.scheduled_for, new.submitted_at) < now() then
      new.dispatch_search_from := now();
    end if;
  end if;
  return new;
end;
$$;

-- (from SQL 0048)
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
      when 'cancelled' then case when new.cancel_note is not null then 'Your booking was cancelled because it was not paid. You can book again at any time.'
                                 when auth.uid() is distinct from new.customer_id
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

-- (from SQL 0048)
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
  -- Same moment: bookings that were never paid.
  perform public.spectrum_unpaid_tick();
end;
$$;

-- (from SQL 0048)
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
      'cancel_note', (select l.cancel_note from public.deliveries l where l.id = public.spectrum_trip_lead(d.id)),
      'pay_by', (select public.spectrum_pay_by(l) from public.deliveries l where l.id = public.spectrum_trip_lead(d.id)),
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

-- (from SQL 0048)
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
    if d.status = 'cancelled' then
      perform public.spectrum_push(d.customer_id, 'Refund on its way',
        format('%s · This booking was already cancelled. Your D%s goes back to the account you paid from.', d.reference, p.amount_gmd),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    else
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

revoke all on function public.spectrum_second_try_price(numeric) from public, anon, authenticated;
revoke all on function public.spectrum_pay_by(public.deliveries) from public, anon, authenticated;
revoke all on function public.spectrum_unpaid_tick() from public, anon, authenticated;

commit;

-- Check: expect 3 × OK.
select 'Second try 3 km = D120, 6 km = D160' as item,
       case when public.spectrum_second_try_price(3) = 120 and public.spectrum_second_try_price(6) = 160 then 'OK' else 'PROBLEM' end as result
union all
select 'Unpaid bookings are checked', case when pg_get_functiondef('public.spectrum_undelivered_tick()'::regprocedure) like '%unpaid_tick%' then 'OK' else 'PROBLEM' end
union all
select 'The check runs every minute', case when exists (select 1 from cron.job where jobname = 'smileyobu_undelivered') then 'OK' else 'PROBLEM' end;
