-- SmileYobu SQL 062 (27 Dec 2026). Needs SQL 048. Safe to run again. Changes no booking.
-- Tells the rider's app who made the booking (sender, recipient or somebody else), so that the message button
-- opens the chat in the app for this person and an SMS for a person who may not have the app.
begin;

create or replace function public.spectrum_booked_by(d public.deliveries)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce((select case
      when public.spectrum_phone7(p.phone) = any(public.spectrum_phones7(d.sender_phones))
        or lower(btrim(p.full_name)) = lower(btrim(d.sender_name)) then 'sender'
      when public.spectrum_phone7(p.phone) = any(public.spectrum_phones7(d.recipient_phones))
        or lower(btrim(p.full_name)) = lower(btrim(d.recipient_name)) then 'recipient' end
    from public.profiles p where p.id = d.customer_id), 'other');
$$;
revoke all on function public.spectrum_booked_by(public.deliveries) from public, anon, authenticated;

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
      -- Only the person who booked reads the chat in the app; the others get an SMS.
      'booked_by', public.spectrum_booked_by(d),
      'customer_name', (select nullif(btrim(c.full_name), '') from public.profiles c where c.id = d.customer_id),
      'rider_name', (select coalesce(nullif(btrim(y.display_name), ''), split_part(btrim(z.full_name), ' ', 1))
                       from public.riders y join public.profiles z on z.id = y.user_id where y.user_id = o.rider_id),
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
revoke all on function public.spectrum_rider_delivery_json(uuid, uuid) from public, anon, authenticated;

commit;

notify pgrst, 'reload schema';

select 'SQL 062' as item, case when to_regprocedure('public.spectrum_booked_by(public.deliveries)') is not null then 'OK' else 'PROBLEM' end as result;
