-- SmileYobu pilot · Fixes: face photo upload, and ratings shown to the rider and Dispatch.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Supabase may warn about "drop policy": it only replaces a rule this file creates. Nothing is deleted.

begin;

-- Uploading (and replacing) a photo also needs permission to look at it. The face photos
-- folder is public anyway, so signed-in people may read it.
drop policy if exists "rider photos: read" on storage.objects;
create policy "rider photos: read" on storage.objects for select to authenticated
  using (bucket_id = 'rider-photos');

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
      'delivery_photo_path', d.delivery_photo_path, 'customer_rating', d.customer_rating,
      'rating_comment', d.rating_comment)
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;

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
      'missed_30d', count(*) filter (where o.status = 'expired'),
      'avg_rating', (select round(avg(d.customer_rating)::numeric, 1)
                       from public.delivery_offers x join public.deliveries d on d.id = x.delivery_id
                      where x.rider_id = v_uid and x.status = 'completed' and d.customer_rating is not null),
      'ratings', (select count(*)
                    from public.delivery_offers x join public.deliveries d on d.id = x.delivery_id
                   where x.rider_id = v_uid and x.status = 'completed' and d.customer_rating is not null))
    into v_stats
    from public.delivery_offers o
   where o.rider_id = v_uid and o.offered_at > now() - interval '30 days';

  return jsonb_build_object('deliveries', v_list, 'stats', v_stats);
end;
$$;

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
                                   and o.status = 'expired'),
               'avg_rating', (select round(avg(dl.customer_rating)::numeric, 1)
                                from public.delivery_offers o join public.deliveries dl on dl.id = o.delivery_id
                               where o.rider_id = rd.user_id and o.status = 'completed' and dl.customer_rating is not null),
               'ratings', (select count(*)
                             from public.delivery_offers o join public.deliveries dl on dl.id = o.delivery_id
                            where o.rider_id = rd.user_id and o.status = 'completed' and dl.customer_rating is not null)) as j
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
               'collected_at', d.collected_at, 'delivered_at', d.delivered_at, 'cancelled_at', d.cancelled_at,
               'fee_gmd', d.estimated_fee_gmd, 'customer_rating', d.customer_rating,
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

revoke all on function public.spectrum_rider_delivery_json(uuid, uuid) from public, anon, authenticated;
revoke all on function public.rider_overview() from public, anon;
revoke all on function public.dispatch_board() from public, anon;
grant execute on function public.rider_overview() to authenticated;
grant execute on function public.dispatch_board() to authenticated;

commit;

-- Check: expect 1 (the new photo rule).
select 'Face photo read rule' as item, count(*)::text as result
  from pg_policies where schemaname = 'storage' and policyname = 'rider photos: read';
