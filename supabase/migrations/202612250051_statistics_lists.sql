-- SmileYobu · SQL 051: the lists behind the statistics, for riders and Dispatch (owner, 25 Dec 2026).
-- Needs SQL 050 first. Run once in the SQL Editor. Safe to run again. It only reads: nothing is changed.

begin;

do $$
begin
  if to_regprocedure('public.dispatch_statistics(date, date)') is null then
    raise exception 'Please run SQL 050 first, then run this file again';
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- Rider: every request of the last 30 days, and the ratings. Of requests the rider did not take,
-- only the areas are shown (no names, phone numbers or exact places).
create or replace function public.rider_statistics_lists()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := public.spectrum_require_rider();
begin
  return jsonb_build_object(
    'offers', coalesce((select jsonb_agg(jsonb_build_object(
          'offered_at', o.offered_at, 'today', o.offered_at >= date_trunc('day', now()), 'status', o.status, 'reason', o.rejection_reason,
          'reference', d.reference, 'pickup_area', public.spectrum_area(d.pickup_label),
          'drop_areas', (select jsonb_agg(public.spectrum_area(t.destination_label) order by coalesce(t.trip_stop, 1))
                           from public.deliveries t where t.id = d.id or t.trip_id = d.trip_id),
          'km', (select sum(t.estimated_km) from public.deliveries t where t.id = d.id or t.trip_id = d.trip_id),
          'earnings_gmd', public.spectrum_rider_share(v_uid, d.estimated_fee_gmd),
          'delivery_id', case when o.status in ('accepted', 'completed', 'released') then d.id end) order by o.offered_at desc)
        from (select * from public.delivery_offers x where x.rider_id = v_uid and coalesce(x.trip_stop, 1) = 1
                 and x.offered_at > now() - interval '30 days' order by x.offered_at desc limit 1000) o
        join public.deliveries d on d.id = o.delivery_id), '[]'::jsonb),
    'ratings', coalesce((select jsonb_agg(y.j order by y.at desc) from (
        select d.rated_at as at, jsonb_build_object('delivery_id', d.id, 'reference', d.reference, 'stars', d.customer_rating,
            'comment', d.rating_comment, 'rated_at', d.rated_at, 'drop_area', public.spectrum_area(d.destination_label)) as j
          from public.delivery_offers o join public.deliveries d on d.id = o.delivery_id
         where o.rider_id = v_uid and o.status = 'completed' and d.customer_rating is not null
         order by d.rated_at desc limit 300) y), '[]'::jsonb));
end;
$$;

-- ---------------------------------------------------------------------------------------------
-- Dispatch: one booking with everything the booking card and its details page need.
create or replace function public.spectrum_booking_json(d public.deliveries)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
               'id', d.id, 'reference', d.reference, 'status', d.status,
               'sender_name', d.sender_name, 'recipient_name', d.recipient_name,
               'pickup_label', d.pickup_label, 'destination_label', d.destination_label,
               'submitted_at', d.submitted_at, 'scheduled_for', d.scheduled_for,
               'collected_at', d.collected_at, 'delivered_at', d.delivered_at, 'cancelled_at', d.cancelled_at,
               'trip', public.spectrum_trip_json(d.id, true),
               'parcel', public.spectrum_stop_json(d, true),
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
                               limit 1))
    || jsonb_build_object(
      'sender_phones', to_jsonb(d.sender_phones), 'pickup_landmarks', d.pickup_landmarks,
      'heading_at', d.heading_at, 'arrived_pickup_at', d.arrived_pickup_at, 'paid_at', d.paid_at,
      'rating_comment', d.rating_comment, 'rated_at', d.rated_at,
      'rider_phone', (select p.phone from public.delivery_offers o join public.profiles p on p.id = o.rider_id
                       where o.delivery_id = d.id and o.status in ('accepted', 'completed') order by o.offered_at desc limit 1),
      'accepted_at', (select o.decided_at from public.delivery_offers o
                       where o.delivery_id = d.id and o.status in ('accepted', 'completed') order by o.offered_at desc limit 1),
      'earned_gmd', (select public.spectrum_rider_share(o.rider_id, public.spectrum_rider_base(d)) from public.delivery_offers o
                      where o.delivery_id = d.id and o.status in ('accepted', 'completed') and d.status in ('delivered', 'returned')
                      order by o.offered_at desc limit 1),
      -- Why it was cancelled, and by whom (a trip cancelled as a whole: noted on drop-off 1).
      'cancelled', case when d.status = 'cancelled' then (
          select jsonb_build_object('by', e.event_type, 'reason', coalesce(d.cancel_note, nullif(btrim(e.details->>'reason'), '')))
            from public.delivery_events e
           where e.delivery_id in (d.id, public.spectrum_trip_lead(d.id)) and e.event_type in ('cancelled_by_customer', 'cancelled_by_dispatch', 'cancelled_unpaid', 'pickup_no_show')
           order by (e.delivery_id = d.id) desc, e.created_at desc limit 1) end);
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
                                      order by o.offered_at desc, public.spectrum_work_order(dl), coalesce(dl.trip_stop, 1)
                                      limit 1),
               'offered_today', (select count(*) from public.delivery_offers o
                                  where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1),
               'accepted_today', (select count(*) from public.delivery_offers o
                                   where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1
                                     and o.status in ('accepted', 'completed', 'released')),
               'declined_today', (select count(*) from public.delivery_offers o
                                   where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1
                                     and o.status = 'rejected'),
               'missed_today', (select count(*) from public.delivery_offers o
                                 where o.rider_id = rd.user_id and o.offered_at >= date_trunc('day', now()) and coalesce(o.trip_stop, 1) = 1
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
             public.spectrum_booking_json(d) as j
        from public.deliveries d
       order by d.submitted_at desc
       limit 100
    ) y;

  return jsonb_build_object('riders', v_riders, 'deliveries', v_deliveries);
end;
$$;

create or replace function public.dispatch_statistics(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_from timestamptz := p_from::timestamp at time zone 'Africa/Banjul';
  v_to timestamptz := (p_to + 1)::timestamp at time zone 'Africa/Banjul';
begin
  if p_from is null or p_to is null or p_to < p_from then raise exception 'Please choose the dates again'; end if;
  if p_to - p_from > 400 then raise exception 'Please choose at most one year'; end if;
  return jsonb_build_object(
    'now', public.spectrum_stats(v_from, v_to),
    -- The same number of days just before, to compare.
    'before', public.spectrum_stats((p_from - (p_to - p_from + 1))::timestamp at time zone 'Africa/Banjul', v_from),
    'open', jsonb_build_object(
      'returning', (select count(*) from public.deliveries d where d.status = 'not_available' and d.return_started_at is not null and d.return_handed_at is null),
      'to_confirm', (select count(*) from public.deliveries d where d.status = 'not_available' and d.return_handed_at is not null),
      'owed', (select coalesce(sum(public.spectrum_sender_owes(d)), 0) from public.deliveries d where d.status = 'returned' or d.return_handed_at is not null)),
    'reasons', coalesce((select jsonb_agg(jsonb_build_object('name', reason, 'count', n) order by n desc, reason) from (
        select x.reason, count(*) n from public.delivery_events e
          cross join lateral (select distinct case when btrim(t) like 'Other:%' then 'Other' else btrim(t) end as reason
                                from regexp_split_to_table(e.details->>'reason', ' · ') t where btrim(t) <> '') x
         where e.event_type in ('cancelled_by_customer', 'cancelled_by_dispatch') and e.created_at >= v_from and e.created_at < v_to
         group by 1 order by 2 desc limit 10) r), '[]'::jsonb),
    'riders', coalesce((select jsonb_agg(jsonb_build_object('rider_id', rider_id, 'name', name, 'delivered', delivered, 'returned', returned,
          'earned', earned, 'rating', rating, 'offers', offers, 'accepted', accepted) order by delivered desc, name) from (
        select r.user_id as rider_id, coalesce(nullif(btrim(r.display_name), ''), p.full_name) as name,
               count(*) filter (where d.status = 'delivered' and d.delivered_at >= v_from and d.delivered_at < v_to and o.status in ('accepted', 'completed')) as delivered,
               count(*) filter (where d.status = 'returned' and d.returned_at >= v_from and d.returned_at < v_to and o.status in ('accepted', 'completed')) as returned,
               coalesce(sum(public.spectrum_rider_share(r.user_id, public.spectrum_rider_base(d)))
                 filter (where o.status in ('accepted', 'completed') and ((d.status = 'delivered' and d.delivered_at >= v_from and d.delivered_at < v_to)
                                                                       or (d.status = 'returned' and d.returned_at >= v_from and d.returned_at < v_to))), 0) as earned,
               round(avg(d.customer_rating) filter (where o.status in ('accepted', 'completed') and d.rated_at >= v_from and d.rated_at < v_to), 1) as rating,
               count(*) filter (where coalesce(d.trip_stop, 1) = 1 and o.offered_at >= v_from and o.offered_at < v_to and o.status::text not in ('pending', 'withdrawn')) as offers,
               count(*) filter (where coalesce(d.trip_stop, 1) = 1 and o.offered_at >= v_from and o.offered_at < v_to and o.status in ('accepted', 'completed', 'released')) as accepted
          from public.riders r
          join public.profiles p on p.id = r.user_id
          join public.delivery_offers o on o.rider_id = r.user_id
          join public.deliveries d on d.id = o.delivery_id
         group by r.user_id, r.display_name, p.full_name) y where delivered + returned + offers > 0), '[]'::jsonb),
    'pickup_areas', coalesce((select jsonb_agg(jsonb_build_object('name', a, 'count', n) order by n desc, a) from (
        select coalesce(public.spectrum_area(d.pickup_label), 'Not given') a, count(*) n from public.deliveries d
         where coalesce(d.trip_stop, 1) = 1 and d.submitted_at >= v_from and d.submitted_at < v_to group by 1 order by 2 desc, 1 limit 5) z), '[]'::jsonb),
    'drop_areas', coalesce((select jsonb_agg(jsonb_build_object('name', a, 'count', n) order by n desc, a) from (
        select coalesce(public.spectrum_area(d.destination_label), 'Not given') a, count(*) n from public.deliveries d
         where d.submitted_at >= v_from and d.submitted_at < v_to group by 1 order by 2 desc, 1 limit 5) z), '[]'::jsonb),
    'hours', coalesce((select jsonb_agg(jsonb_build_object('name', to_char(h, 'FM00') || ':00–' || to_char((h + 1) % 24, 'FM00') || ':00', 'count', n) order by n desc, h) from (
        select extract(hour from d.submitted_at at time zone 'Africa/Banjul')::int h, count(*) n from public.deliveries d
         where coalesce(d.trip_stop, 1) = 1 and d.submitted_at >= v_from and d.submitted_at < v_to group by 1 order by 2 desc, 1 limit 5) z), '[]'::jsonb));
end;
$$;

-- Dispatch: the bookings behind one number of the statistics (the newest 300).
create or replace function public.dispatch_statistics_list(p_kind text, p_from date, p_to date, p_rider uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
  v_from timestamptz := p_from::timestamp at time zone 'Africa/Banjul';
  v_to timestamptz := (p_to + 1)::timestamp at time zone 'Africa/Banjul';
begin
  if p_kind not in ('bookings', 'trips', 'scheduled', 'delivered', 'returned', 'finished', 'cancelled', 'cancelled_customer', 'cancelled_dispatch',
      'cancelled_unpaid', 'cancelled_no_show', 'not_available', 'second_tries', 'second_delivered', 'second_failed',
      'returning', 'to_confirm', 'owed', 'ratings', 'low_ratings', 'rider') then
    raise exception 'Unknown list';
  end if;
  return coalesce((select jsonb_agg(public.spectrum_booking_json(z.d) order by z.at desc) from (
    select d, x.at from public.deliveries d
      cross join lateral (select case
          when p_kind in ('bookings', 'trips', 'scheduled') then d.submitted_at
          when p_kind = 'delivered' or p_kind = 'second_delivered' then d.delivered_at
          when p_kind in ('returned', 'owed') then coalesce(d.returned_at, d.return_handed_at)
          when p_kind in ('finished', 'rider') then case when d.status = 'delivered' then d.delivered_at when d.status = 'returned' then d.returned_at end
          when p_kind like 'cancelled%' then d.cancelled_at
          when p_kind = 'not_available' then (select max(e.created_at) from public.delivery_events e where e.delivery_id = d.id
               and e.event_type in ('recipient_not_available', 'recipient_absent') and coalesce(e.details->>'second_try', 'false') = 'false'
               and e.created_at >= v_from and e.created_at < v_to)
          when p_kind = 'second_tries' then (select max(e.created_at) from public.delivery_events e where e.delivery_id = d.id
               and e.event_type = 'second_try_started' and e.created_at >= v_from and e.created_at < v_to)
          when p_kind = 'second_failed' then d.retry_failed_at
          when p_kind = 'returning' then d.return_started_at
          when p_kind = 'to_confirm' then d.return_handed_at
          else d.rated_at end as at) x
     where x.at is not null
       -- These three are about now, not about the chosen dates.
       and (p_kind in ('returning', 'to_confirm', 'owed') or (x.at >= v_from and x.at < v_to))
       and case p_kind
          when 'bookings' then coalesce(d.trip_stop, 1) = 1
          when 'trips' then d.trip_stop = 1
          when 'scheduled' then coalesce(d.trip_stop, 1) = 1 and d.scheduled_for is not null
          when 'delivered' then d.status = 'delivered'
          when 'returned' then d.status = 'returned'
          when 'second_delivered' then d.status = 'delivered' and d.retry_started_at is not null
          when 'returning' then d.status = 'not_available' and d.return_handed_at is null
          when 'to_confirm' then d.status = 'not_available'
          when 'owed' then public.spectrum_sender_owes(d) > 0
          when 'ratings' then d.customer_rating is not null
          when 'low_ratings' then d.customer_rating <= 3
          when 'rider' then exists (select 1 from public.delivery_offers o where o.delivery_id = d.id and o.rider_id = p_rider and o.status in ('accepted', 'completed'))
          else true end
       and (p_kind not like 'cancelled%' or (d.status = 'cancelled' and (coalesce(d.trip_stop, 1) = 1 or d.collected_at is not null)
            and (p_kind = 'cancelled' or case p_kind when 'cancelled_customer' then 'cancelled_by_customer' when 'cancelled_dispatch' then 'cancelled_by_dispatch'
                   when 'cancelled_unpaid' then 'cancelled_unpaid' else 'pickup_no_show' end
                 = (select e.event_type from public.delivery_events e where e.delivery_id = d.id and e.event_type in ('cancelled_by_customer', 'cancelled_by_dispatch', 'cancelled_unpaid', 'pickup_no_show') order by e.created_at desc limit 1))))
     order by x.at desc limit 300) z), '[]'::jsonb);
end;
$$;

revoke all on function public.spectrum_booking_json(public.deliveries) from public, anon, authenticated;
revoke all on function public.rider_statistics_lists() from public, anon;
revoke all on function public.dispatch_statistics_list(text, date, date, uuid) from public, anon;
grant execute on function public.rider_statistics_lists() to authenticated;
grant execute on function public.dispatch_statistics_list(text, date, date, uuid) to authenticated;

commit;

-- Check: expect 2 × OK.
select 'Lists for riders' as item, case when to_regprocedure('public.rider_statistics_lists()') is not null then 'OK' else 'PROBLEM' end as result
union all
select 'Lists for Dispatch', case when (select count(*) from (select public.spectrum_booking_json(d) from public.deliveries d limit 50) x) >= 0 then 'OK' else 'PROBLEM' end;
