-- SmileYobu · SQL 052: messages about a parcel that goes back name the right person (owner, 25 Dec 2026).
-- "back to you" when the customer is the sender, otherwise "back to (name of the sender)".
-- Needs SQL 051 first. Run once in the SQL Editor. Safe to run again. Only wording: no booking, price or payment changes.

begin;

do $$
begin
  if to_regprocedure('public.dispatch_statistics_list(text, date, date, uuid)') is null then
    raise exception 'Please run SQL 051 first, then run this file again';
  end if;
end $$;

-- "you" when the person who booked is also the sender (same rule as spectrum_is_me), otherwise the sender's name.
create or replace function public.spectrum_back_to(p_delivery uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce((select case
      when public.spectrum_phone7(p.phone) is not null and cardinality(public.spectrum_phones7(d.sender_phones)) > 0
        then case when public.spectrum_phone7(p.phone) = any(public.spectrum_phones7(d.sender_phones)) then 'you' end
      when lower(btrim(p.full_name)) = lower(btrim(d.sender_name)) then 'you' end
    from public.deliveries d join public.profiles p on p.id = d.customer_id where d.id = p_delivery),
    (select nullif(btrim(d.sender_name), '') from public.deliveries d where d.id = p_delivery), 'the sender');
$$;
revoke all on function public.spectrum_back_to(uuid) from public, anon, authenticated;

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
      when 'returned' then case when public.spectrum_back_to(new.id) = 'you' then 'You have your parcel for ' || coalesce(new.recipient_name, 'the recipient') || ' back.'
             else 'The parcel for ' || coalesce(new.recipient_name, 'the recipient') || ' is back with ' || public.spectrum_back_to(new.id) || '.' end
      when 'not_available' then coalesce(new.recipient_name, 'The recipient') || ' could not be reached. '
        || case when new.retry_failed_at is not null then 'The parcel is going back to ' || public.spectrum_back_to(new.id) || '. Returning it is free.'
                when exists (select 1 from public.deliveries t where t.trip_id = new.trip_id and t.id <> new.id and t.status = 'collected')
                  then v_rider || ' goes on to the next drop-off. After the last one you choose: return this parcel or try again.'
                else 'The parcel is going back to ' || public.spectrum_back_to(new.id) || ' for free. Tap to try again instead.' end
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
    perform public.spectrum_push(x.customer_id, 'What should we do with the parcel?',
      format('%s · %s could not be reached. Tap to choose: return it for free, or try again for an extra charge. Without an answer in 5 minutes it goes back to %s.',
             x.reference, x.recipient_name, public.spectrum_back_to(x.id)),
      jsonb_build_object('kind', 'delivery', 'delivery_id', x.id));
  end loop;
end;
$$;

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
      perform public.spectrum_push(x.customer_id, 'The parcel is on its way back',
        format('%s · There was no answer, so the parcel for %s is on its way back to %s. Returning it is free.', x.reference, x.recipient_name, public.spectrum_back_to(x.id)),
        jsonb_build_object('kind', 'delivery', 'delivery_id', x.id));
      perform public.spectrum_tell_rider(x.id, 'Take the parcel back',
        format('%s · The sender did not answer. Take the parcel for %s back to the sender.', x.reference, x.recipient_name));
    end if;
  end loop;
  -- Same moment: bookings that were never paid.
  perform public.spectrum_unpaid_tick();
end;
$$;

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
  perform public.spectrum_push(d.customer_id, case when public.spectrum_back_to(d.id) = 'you' then 'Do you have your parcel back?' else 'Is the parcel back?' end,
    format('%s · The rider says the parcel for %s is back with %s. Please confirm.', d.reference, d.recipient_name, public.spectrum_back_to(d.id)),
    jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message', 'Thank you. The sender is asked to confirm.'
      || coalesce(' Next: ' || public.spectrum_trip_next_text(d.id) || '.', ''),
    'next', public.spectrum_trip_next(d.id), 'delivery', public.spectrum_rider_delivery_json(d.id, v_o.id));
end;
$$;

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
    raise exception 'The parcel is already back with %. To send it again, please book a new delivery', public.spectrum_back_to(d.id);
  end if;
  if d.retry_started_at is not null then raise exception 'There is only one second try. The parcel is going back to %', public.spectrum_back_to(d.id); end if;
  if d.status <> 'not_available' then raise exception 'This is not possible now'; end if;
  if d.retry_ready_at is not null then raise exception 'You have already chosen to try again'; end if;
  if exists (select 1 from public.deliveries t where t.trip_id = d.trip_id
              and (t.status = 'collected' or (t.status = 'on_the_way' and t.retry_started_at is null))) then
    raise exception 'The rider first finishes the other drop-offs. Then you can choose';
  end if;
  return d;
end;
$$;

create or replace function public.customer_choose_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries := public.spectrum_my_undelivered(p_delivery);
begin
  update public.deliveries set retry_method = null, retry_fee_gmd = null where id = d.id;
  if public.spectrum_start_return(d.id) then
    perform public.spectrum_tell_rider(d.id, 'Take the parcel back',
      format('%s · The sender wants the parcel for %s back.', d.reference, d.recipient_name));
  end if;
  return jsonb_build_object('ok', true, 'message', format('The parcel is going back to %s, free of charge', public.spectrum_back_to(d.id)));
end;
$$;

commit;

select 'SQL 052 messages' as "check", case when to_regprocedure('public.spectrum_back_to(uuid)') is not null
  and pg_get_functiondef('public.spectrum_push_delivery()'::regprocedure) like '%spectrum_back_to%'
  and pg_get_functiondef('public.rider_handed_back'::regproc) like '%spectrum_back_to%' then 'OK' else 'PROBLEM' end as result;
