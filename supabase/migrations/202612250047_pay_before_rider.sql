-- SmileYobu · SQL 047: mobile money and Bank Card are paid BEFORE a rider is asked (owner, 25 Dec 2026).
-- Needs SQL 046 first. Run once in the SQL Editor. Safe to run again. No data is deleted.
--
--  * Mobile money / Bank Card: the booking waits ("awaiting_payment") until Modem Pay confirms the
--    payment. Then the search for a rider starts, with the full 15 minutes.
--  * Cash: as before, riders are asked straight away.
--  * Changed from cash to online payment while a rider is being asked: that offer is withdrawn until it is paid.
--  * Changed from online payment to cash: the search starts straight away.
--  * Scheduled bookings: riders are asked 45 minutes before the pickup, if it is paid.

begin;

do $$
begin
  if to_regprocedure('public.create_trip(jsonb)') is null then
    raise exception 'Please run SQL 046 (several drop-offs) first, then run this file again';
  end if;
end $$;

-- Online payment not confirmed yet? (Something already paid = only a balance is open: the search goes on.)
create or replace function public.spectrum_waits_for_payment(p_method text, p_payment_status text, p_paid numeric)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(p_method, '') in ('Mobile Money', 'Bank Card')
     and coalesce(p_payment_status, '') <> 'paid' and coalesce(p_paid, 0) = 0;
$$;

-- (from SQL 0046)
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

-- (from SQL 0046)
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
    when public.spectrum_waits_for_payment(d.payment_method_preference, d.payment_status, d.final_paid_gmd) then 'awaiting_payment'
    when now() < public.spectrum_search_from(d.dispatch_search_from, d.scheduled_for, d.submitted_at)
      then 'scheduled'
    when now() < public.spectrum_search_from(d.dispatch_search_from, d.scheduled_for, d.submitted_at)
                 + interval '15 minutes' then 'searching'
    else 'no_rider'
  end
  from public.deliveries d
  where d.id = public.spectrum_trip_target(p_delivery);
$$;

-- (from SQL 0046)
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
  if public.spectrum_waits_for_payment(v_d.payment_method_preference, v_d.payment_status, v_d.final_paid_gmd) then
    return jsonb_build_object('ok', false, 'message', 'The customer has not paid yet. Riders are asked as soon as the payment is confirmed');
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

-- (from SQL 0034)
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

-- The search starts when the payment is confirmed (or changed to cash), and stops when it is changed to online.
create or replace function public.spectrum_search_after_payment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_before boolean := public.spectrum_waits_for_payment(old.payment_method_preference, old.payment_status, old.final_paid_gmd);
  v_after boolean := public.spectrum_waits_for_payment(new.payment_method_preference, new.payment_status, new.final_paid_gmd);
begin
  if new.status = 'submitted' and coalesce(new.trip_stop, 1) = 1 and v_before is distinct from v_after then
    if v_after then
      update public.delivery_offers set status = 'withdrawn', decided_at = now()
       where delivery_id = new.id and status = 'pending';
    elsif public.spectrum_search_from(new.dispatch_search_from, new.scheduled_for, new.submitted_at) < now() then
      new.dispatch_search_from := now();
    end if;
  end if;
  return new;
end;
$$;
drop trigger if exists deliveries_search_after_payment on public.deliveries;
create trigger deliveries_search_after_payment
  before update on public.deliveries
  for each row execute function public.spectrum_search_after_payment();

revoke all on function public.spectrum_waits_for_payment(text, text, numeric) from public, anon, authenticated;
revoke all on function public.spectrum_search_after_payment() from public, anon, authenticated;

commit;

-- Check: expect  Rider search waits for payment = OK  and  the trigger = 1.
select 'Rider search waits for payment' as item,
       case when public.spectrum_waits_for_payment('Mobile Money', 'awaiting', null)
             and public.spectrum_waits_for_payment('Bank Card', 'awaiting', 0)
             and not public.spectrum_waits_for_payment('Bank Card', 'paid', 120)
             and not public.spectrum_waits_for_payment('Cash', 'awaiting', null)
             and pg_get_functiondef('public.spectrum_dispatch_tick()'::regprocedure) like '%waits_for_payment%'
            then 'OK' else 'PROBLEM' end as result
union all
select 'Trigger (expect 1)', count(*)::text from pg_trigger where tgname = 'deliveries_search_after_payment';
