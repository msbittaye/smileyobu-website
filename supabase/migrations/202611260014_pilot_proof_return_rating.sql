-- SmileYobu pilot · Proof of delivery, recipient not available, and the customer's rating.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Nothing is deleted, so no "destructive" warning is expected.
--
-- Agreed rules (handover document):
--   * Proof-of-delivery photo is required (parcel + place).
--   * Recipient not available: the rider calls and waits 10 minutes. The parcel may go to
--     someone else only if the recipient agrees by phone or chat (name, relationship and
--     phone recorded). Otherwise it is returned to the sender, and the customer pays half
--     the delivery charge as a return charge (recorded here; collecting it comes with the
--     cash and payouts step).
--   * The customer rates the rider 1-5 stars after delivery.

begin;

alter table public.deliveries
  add column if not exists delivery_photo_path text,
  add column if not exists handover_type text check (handover_type in ('recipient', 'someone_else', 'returned')),
  add column if not exists handover_name text,
  add column if not exists handover_relationship text,
  add column if not exists handover_phone text,
  add column if not exists handover_how text,
  add column if not exists recipient_absent_at timestamptz,
  add column if not exists return_started_at timestamptz,
  add column if not exists returned_at timestamptz,
  add column if not exists return_fee_gmd numeric,
  add column if not exists customer_rating integer check (customer_rating between 1 and 5),
  add column if not exists rating_comment text,
  add column if not exists rated_at timestamptz;

-- Private folder for proof-of-delivery photos: <delivery id>/<file>.
insert into storage.buckets (id, name, public) values ('delivery-photos', 'delivery-photos', false)
on conflict (id) do nothing;
drop policy if exists "delivery photos: rider uploads" on storage.objects;
create policy "delivery photos: rider uploads" on storage.objects for insert to authenticated
  with check (bucket_id = 'delivery-photos' and exists (
    select 1 from public.delivery_offers o
     where o.delivery_id::text = (storage.foldername(name))[1] and o.rider_id = auth.uid() and o.status = 'accepted'));
drop policy if exists "delivery photos: who may see" on storage.objects;
create policy "delivery photos: who may see" on storage.objects for select to authenticated
  using (bucket_id = 'delivery-photos' and (
    exists (select 1 from public.deliveries d
             where d.id::text = (storage.foldername(name))[1] and d.customer_id = auth.uid())
    or exists (select 1 from public.delivery_offers o
                where o.delivery_id::text = (storage.foldername(name))[1] and o.rider_id = auth.uid()
                  and o.status in ('accepted', 'completed'))
    or exists (select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role in ('dispatcher', 'admin'))));

-- Our handover rule: paid before handover, except a parcel returned to the sender.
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
  return new;
end;
$$;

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
      'rider_earnings_gmd', public.spectrum_rider_share(o.rider_id, d.estimated_fee_gmd),
      'payment_method', d.payment_method_preference,
      'payment_timing', public.spectrum_timing(d.payment_timing_preference),
      'payment_status', d.payment_status, 'paid_at', d.paid_at, 'paid_via', d.paid_via,
      'scheduled_for', d.scheduled_for, 'submitted_at', d.submitted_at,
      'heading_at', d.heading_at, 'collected_at', d.collected_at,
      'delivery_started_at', d.delivery_started_at, 'delivered_at', d.delivered_at,
      'cancelled_at', d.cancelled_at,
      'recipient_absent_at', d.recipient_absent_at, 'return_started_at', d.return_started_at,
      'return_fee_gmd', d.return_fee_gmd, 'handover_type', d.handover_type, 'handover_name', d.handover_name,
      'delivery_photo_path', d.delivery_photo_path, 'customer_rating', d.customer_rating)
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;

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

  -- Handing over needs the proof-of-delivery photo: use rider_complete.
  if p_to = 'delivered' then
    return jsonb_build_object('ok', false, 'message', 'Take the proof-of-delivery photo to finish',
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

-- Shared checks: the rider's accepted offer on this delivery (locked).
create or replace function public.spectrum_rider_offer(p_delivery uuid)
returns public.delivery_offers language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_o public.delivery_offers;
begin
  select * into v_o from public.delivery_offers
   where delivery_id = p_delivery and rider_id = v_uid and status = 'accepted' for update;
  if not found then raise exception 'This delivery is no longer yours. Please contact Dispatch'; end if;
  return v_o;
end;
$$;

-- Rider at the destination: the recipient cannot be reached. Starts the 10-minute wait.
create or replace function public.rider_recipient_absent(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
begin
  update public.deliveries set recipient_absent_at = coalesce(recipient_absent_at, now()), updated_at = now()
   where id = p_delivery and status = 'on_the_way';
  if not found then raise exception 'This is only possible on the way to the recipient'; end if;
  perform public.spectrum_log_event(p_delivery, 'recipient_absent', null, null, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'message', 'Call the recipient. You can return the parcel after 10 minutes',
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- After 10 minutes: take the parcel back to the sender (half the delivery charge as return charge).
create or replace function public.rider_start_return(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  v_d public.deliveries;
begin
  select * into v_d from public.deliveries where id = p_delivery for update;
  if v_d.status <> 'on_the_way' or v_d.recipient_absent_at is null then
    raise exception 'First tap "Recipient not available" and try to reach them';
  end if;
  if v_d.recipient_absent_at > now() - interval '10 minutes' then
    raise exception 'Please wait the full 10 minutes and keep trying to reach the recipient';
  end if;
  update public.deliveries
     set return_started_at = coalesce(return_started_at, now()),
         return_fee_gmd = coalesce(return_fee_gmd, round(coalesce(estimated_fee_gmd, 0) / 2)),
         updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'return_started', null, null, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'message', 'Take the parcel back to the sender',
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- Finish: handed to the recipient, to someone else (agreed by the recipient), or returned.
-- p: {type: recipient|someone_else|returned, name, relationship, phone, how}
create or replace function public.rider_complete(p_delivery uuid, p_photo text, p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_o public.delivery_offers := public.spectrum_rider_offer(p_delivery);
  v_d public.deliveries;
  v_type text := coalesce(p->>'type', 'recipient');
begin
  select * into v_d from public.deliveries where id = p_delivery for update;
  if v_d.status <> 'on_the_way' then raise exception 'Start the delivery to the recipient first'; end if;
  if coalesce(btrim(p_photo), '') = '' or p_photo not like p_delivery::text || '/%' then
    raise exception 'Please take the proof-of-delivery photo';
  end if;
  if v_type = 'returned' then
    if v_d.return_started_at is null then raise exception 'The return has not been started'; end if;
  elsif v_d.return_started_at is not null then
    raise exception 'This parcel is being returned to the sender';
  elsif v_type = 'someone_else' then
    if coalesce(btrim(p->>'name'), '') = '' or coalesce(btrim(p->>'relationship'), '') = ''
       or coalesce(btrim(p->>'phone'), '') = '' or coalesce(btrim(p->>'how'), '') = '' then
      raise exception 'Enter the name, relationship and phone of the person, and how the recipient agreed';
    end if;
  elsif v_type <> 'recipient' then
    raise exception 'Unknown handover';
  end if;
  if v_type <> 'returned' and v_d.payment_status <> 'paid' then
    raise exception 'The delivery must be paid before the parcel is handed over';
  end if;

  update public.deliveries
     set status = 'delivered', delivered_at = now(), delivery_photo_path = p_photo,
         handover_type = v_type,
         handover_name = case when v_type = 'someone_else' then left(btrim(p->>'name'), 120) end,
         handover_relationship = case when v_type = 'someone_else' then left(btrim(p->>'relationship'), 80) end,
         handover_phone = case when v_type = 'someone_else' then left(btrim(p->>'phone'), 40) end,
         handover_how = case when v_type = 'someone_else' then left(btrim(p->>'how'), 40) end,
         returned_at = case when v_type = 'returned' then now() end,
         updated_at = now()
   where id = p_delivery;
  update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  perform public.spectrum_log_event(p_delivery, case when v_type = 'returned' then 'returned' else 'delivered' end,
    'on_the_way', 'delivered', jsonb_build_object('handover', v_type));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true,
    'message', case when v_type = 'returned' then 'Parcel returned to the sender' else 'Delivered. Well done!' end,
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

-- Customer: 1-5 stars after delivery (can be changed).
create or replace function public.customer_rate(p_delivery uuid, p_stars integer, p_comment text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_stars is null or p_stars not between 1 and 5 then raise exception 'Choose 1 to 5 stars'; end if;
  update public.deliveries
     set customer_rating = p_stars, rating_comment = nullif(left(btrim(coalesce(p_comment, '')), 500), ''),
         rated_at = now(), updated_at = now()
   where id = p_delivery and customer_id = auth.uid() and status = 'delivered';
  if not found then raise exception 'You can rate a delivery once it is delivered'; end if;
  return jsonb_build_object('ok', true, 'message', 'Thank you for your rating');
end;
$$;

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
                            and d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way')
                            and rd.last_lat is not null
                          limit 1))
    into v_result
    from public.deliveries d
   where d.id = p_delivery;
  return v_result;
end;
$$;

revoke all on function public.spectrum_rider_delivery_json(uuid, uuid) from public, anon, authenticated;
revoke all on function public.spectrum_rider_offer(uuid) from public, anon, authenticated;
revoke all on function public.rider_advance(uuid, text) from public, anon;
revoke all on function public.rider_recipient_absent(uuid) from public, anon;
revoke all on function public.rider_start_return(uuid) from public, anon;
revoke all on function public.rider_complete(uuid, text, jsonb) from public, anon;
revoke all on function public.customer_rate(uuid, integer, text) from public, anon;
revoke all on function public.my_delivery_status(uuid) from public, anon;
grant execute on function public.rider_advance(uuid, text) to authenticated;
grant execute on function public.rider_recipient_absent(uuid) to authenticated;
grant execute on function public.rider_start_return(uuid) to authenticated;
grant execute on function public.rider_complete(uuid, text, jsonb) to authenticated;
grant execute on function public.customer_rate(uuid, integer, text) to authenticated;
grant execute on function public.my_delivery_status(uuid) to authenticated;

commit;

-- Check: expect 13 new columns and the photo folder.
select 'New delivery columns (expect 13)' as item, count(*)::text as result
  from information_schema.columns
 where table_schema = 'public' and table_name = 'deliveries'
   and column_name in ('delivery_photo_path', 'handover_type', 'handover_name', 'handover_relationship', 'handover_phone',
     'handover_how', 'recipient_absent_at', 'return_started_at', 'returned_at', 'return_fee_gmd',
     'customer_rating', 'rating_comment', 'rated_at')
union all
select 'Photo folder delivery-photos', count(*)::text from storage.buckets where id = 'delivery-photos';
