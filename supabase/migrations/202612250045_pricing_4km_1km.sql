-- SmileYobu · SQL 045: new pricing rules (owner, 25 Dec 2026).
-- (1) D120 now includes the first 4 km (was 5 km), then D20 per km, rounded to D5.
-- (2) Address corrections: the price stays the same within 1 km of the booked distance (was 1.5 km).
-- Existing bookings keep the price they were booked with. Run once in the SQL Editor. Safe to run again.

begin;

create or replace function public.spectrum_fare(p_km numeric)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select round((120 + greatest(p_km - 4, 0) * 20) / 5) * 5;
$$;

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
grant execute on function public.rider_change_address(uuid, text, double precision, double precision, numeric, text, text) to authenticated;

commit;

notify pgrst, 'reload schema';

-- Check: 3 km = 120, 4 km = 120, 5 km = 140, 6 km = 160, 10 km = 240.
select km, public.spectrum_fare(km) as price from (values (3::numeric), (4), (5), (6), (10)) v(km);
