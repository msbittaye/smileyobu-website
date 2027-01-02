-- SmileYobu SQL 059 (27 Dec 2026). Needs SQL 058. Safe to run again.
-- Google's test robots also make bookings. Their bookings are now marked "Google test" for Dispatch, are not in the
-- statistics, and no rider is asked. If it was a real customer after all: Dispatch gets a notification and taps
-- "Search again", then riders are asked as usual. Nothing is deleted.
begin;

-- A Google test account: the email Google gives its robots, Google sign-in, no rider, and no parcel ever paid or collected.
create or replace function public.spectrum_google_test_ids()
returns setof uuid language sql stable security definer set search_path = '' as $$
  select u.id from auth.users u
   where (lower(u.email) ~ '^[a-z]+[.][0-9]{5}@gmail[.]com$' or lower(u.email) like '%@cloudtestlabaccounts.com')
     and u.raw_app_meta_data->>'provider' = 'google'
     and not exists (select 1 from public.riders r where r.user_id = u.id)
     and not exists (select 1 from public.deliveries d where d.customer_id = u.id
           and (d.payment_status = 'paid' or d.collected_at is not null));
$$;
create or replace function public.spectrum_google_test(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from auth.users u where u.id = p_user
      and (lower(u.email) ~ '^[a-z]+[.][0-9]{5}@gmail[.]com$' or lower(u.email) like '%@cloudtestlabaccounts.com')
      and u.raw_app_meta_data->>'provider' = 'google')
    and not exists (select 1 from public.riders r where r.user_id = p_user)
    and not exists (select 1 from public.deliveries d where d.customer_id = p_user
          and (d.payment_status = 'paid' or d.collected_at is not null));
$$;

-- Tell Dispatch about such a booking, so that a real customer is never forgotten.
create or replace function public.spectrum_tell_google_test()
returns trigger language plpgsql security definer set search_path = '' as $$
declare s record;
begin
  if new.status = 'submitted' and coalesce(new.trip_stop, 1) = 1 and new.dispatch_round = 1
     and not public.spectrum_waits_for_payment(new.payment_method_preference, new.payment_status, new.final_paid_gmd)
     and new.payment_status is distinct from 'paid' and public.spectrum_google_test(new.customer_id) then
    for s in select distinct r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin') loop
      perform public.spectrum_push(s.user_id, 'Probably a Google test · ' || coalesce(new.reference, ''),
        'No rider was asked. Is it a real customer? Open the booking and tap "Search again".',
        jsonb_build_object('kind', 'google_test', 'delivery_id', new.id));
    end loop;
  end if;
  return new;
exception when others then
  return new;      -- a notification never stops a booking
end;
$$;
drop trigger if exists deliveries_tell_google_test on public.deliveries;
create trigger deliveries_tell_google_test after insert or update of payment_method_preference on public.deliveries
  for each row execute function public.spectrum_tell_google_test();

revoke all on function public.spectrum_google_test_ids() from public, anon, authenticated;
revoke all on function public.spectrum_google_test(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_tell_google_test() from public, anon, authenticated;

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

  -- Parcels not delivered: no answer from the sender in time = the parcel goes back.
  perform public.spectrum_undelivered_tick();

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
       -- Google's test robots: no rider is asked, unless Dispatch taps "Search again" (then the round is 2) or it is paid.
       and not (x.dispatch_round = 1 and x.payment_status is distinct from 'paid' and public.spectrum_google_test(x.customer_id))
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

create or replace function public.spectrum_stats(p_from timestamptz, p_to timestamptz)
returns jsonb language sql stable security definer set search_path = '' as $$
  with booked as (
    select d.* from public.deliveries d
     where coalesce(d.trip_stop, 1) = 1 and d.submitted_at >= p_from and d.submitted_at < p_to
       and d.customer_id not in (select public.spectrum_google_test_ids())
  ), ended as (
    -- Delivered or brought back in this period, with the rider who did it.
    select d.id, d.status, d.trip_id, d.customer_id, d.collected_at, d.delivered_at, d.retry_started_at, d.payment_method_preference as method,
           coalesce(d.estimated_km, 0) + coalesce(case when d.retry_started_at is not null then d.retry_km end, 0) as km,
           coalesce(d.trip_leg_fee_gmd, d.estimated_fee_gmd, 0)
             + case when d.retry_started_at is not null then coalesce(d.retry_fee_gmd, 0) else 0 end
             + coalesce(d.return_fee_gmd, 0) - public.spectrum_sender_owes(d) as income,
           public.spectrum_rider_share(o.rider_id, public.spectrum_rider_base(d)) as rider_pay,
           public.spectrum_rider_share(o.rider_id, d.return_pay_gmd) as return_cost
      from public.deliveries d
      left join lateral (select x.rider_id from public.delivery_offers x
                          where x.delivery_id = d.id and x.status in ('accepted', 'completed')
                          order by x.offered_at desc limit 1) o on true
     where (d.status = 'delivered' and d.delivered_at >= p_from and d.delivered_at < p_to)
        or (d.status = 'returned' and d.returned_at >= p_from and d.returned_at < p_to)
  ), cancelled as (
    select d.id, (select e.event_type from public.delivery_events e
                   where e.delivery_id = d.id and e.event_type in ('cancelled_by_customer', 'cancelled_by_dispatch', 'cancelled_unpaid', 'pickup_no_show')
                   order by e.created_at desc limit 1) as how
      from public.deliveries d
     where d.status = 'cancelled' and d.cancelled_at >= p_from and d.cancelled_at < p_to
       and (coalesce(d.trip_stop, 1) = 1 or d.collected_at is not null)
       and d.customer_id not in (select public.spectrum_google_test_ids())
  ), offers as (
    select o.status::text as status from public.delivery_offers o
      join public.deliveries d on d.id = o.delivery_id
     where coalesce(d.trip_stop, 1) = 1 and o.offered_at >= p_from and o.offered_at < p_to and o.status::text not in ('pending', 'withdrawn')
       and d.customer_id not in (select public.spectrum_google_test_ids())
  ), found as (
    select extract(epoch from (o.decided_at - coalesce(d.dispatch_search_from, d.submitted_at))) / 60 as minutes
      from booked d join public.delivery_offers o on o.delivery_id = d.id
     where o.status in ('accepted', 'completed') and d.scheduled_for is null
       and o.decided_at >= coalesce(d.dispatch_search_from, d.submitted_at)
  )
  select jsonb_build_object(
    'bookings', (select count(*) from booked),
    'trips', (select count(*) from booked where trip_id is not null),
    'scheduled', (select count(*) from booked where scheduled_for is not null),
    'customers', (select count(distinct customer_id) from booked),
    'new_customers', (select count(*) from (select distinct b.customer_id from booked b
        where not exists (select 1 from public.deliveries e where e.customer_id = b.customer_id and e.submitted_at < p_from)) n),
    'delivered', (select count(*) from ended where status = 'delivered'),
    'returned', (select count(*) from ended where status = 'returned'),
    'return_cost', (select coalesce(sum(return_cost), 0) from ended where status = 'returned'),
    'not_available', (select count(*) from public.delivery_events e
        where e.event_type in ('recipient_not_available', 'recipient_absent') and coalesce(e.details->>'second_try', 'false') = 'false'
          and e.created_at >= p_from and e.created_at < p_to),
    'second_tries', (select count(*) from public.delivery_events e
        where e.event_type = 'second_try_started' and e.created_at >= p_from and e.created_at < p_to),
    'second_delivered', (select count(*) from ended where status = 'delivered' and retry_started_at is not null),
    'second_failed', (select count(*) from public.deliveries d where d.retry_failed_at >= p_from and d.retry_failed_at < p_to),
    'cancelled', (select count(*) from cancelled),
    'cancelled_customer', (select count(*) from cancelled where how = 'cancelled_by_customer'),
    'cancelled_dispatch', (select count(*) from cancelled where how = 'cancelled_by_dispatch'),
    'cancelled_unpaid', (select count(*) from cancelled where how = 'cancelled_unpaid'),
    'cancelled_no_show', (select count(*) from cancelled where how = 'pickup_no_show'),
    'income', (select coalesce(sum(income), 0) from ended),
    'rider_pay', (select coalesce(sum(rider_pay), 0) from ended),
    'km', (select coalesce(round(sum(km)), 0) from ended),
    'cash_income', (select coalesce(sum(income), 0) from ended where method = 'Cash'),
    'mobile_income', (select coalesce(sum(income), 0) from ended where method = 'Mobile Money'),
    'card_income', (select coalesce(sum(income), 0) from ended where method = 'Bank Card'),
    'offers', (select count(*) from offers),
    'offers_accepted', (select count(*) from offers where status in ('accepted', 'completed', 'released')),
    'find_minutes', (select round(percentile_cont(0.5) within group (order by minutes)::numeric) from found),
    'delivery_minutes', (select round((percentile_cont(0.5) within group (order by extract(epoch from (delivered_at - collected_at)) / 60))::numeric)
        from ended where status = 'delivered' and trip_id is null and retry_started_at is null and collected_at is not null),
    'ratings', (select count(*) from public.deliveries d where d.rated_at >= p_from and d.rated_at < p_to and d.customer_rating is not null),
    'rating', (select round(avg(d.customer_rating), 1) from public.deliveries d where d.rated_at >= p_from and d.rated_at < p_to),
    'low_ratings', (select count(*) from public.deliveries d where d.rated_at >= p_from and d.rated_at < p_to and d.customer_rating <= 3));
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
           and not exists (select 1 from public.deliveries d where d.id = e.delivery_id and d.customer_id in (select public.spectrum_google_test_ids()))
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
         where coalesce(d.trip_stop, 1) = 1 and d.submitted_at >= v_from and d.submitted_at < v_to
           and d.customer_id not in (select public.spectrum_google_test_ids()) group by 1 order by 2 desc, 1 limit 5) z), '[]'::jsonb),
    'drop_areas', coalesce((select jsonb_agg(jsonb_build_object('name', a, 'count', n) order by n desc, a) from (
        select coalesce(public.spectrum_area(d.destination_label), 'Not given') a, count(*) n from public.deliveries d
         where d.submitted_at >= v_from and d.submitted_at < v_to
           and d.customer_id not in (select public.spectrum_google_test_ids()) group by 1 order by 2 desc, 1 limit 5) z), '[]'::jsonb),
    'hours', coalesce((select jsonb_agg(jsonb_build_object('name', to_char(h, 'FM00') || ':00–' || to_char((h + 1) % 24, 'FM00') || ':00', 'count', n) order by n desc, h) from (
        select extract(hour from d.submitted_at at time zone 'Africa/Banjul')::int h, count(*) n from public.deliveries d
         where coalesce(d.trip_stop, 1) = 1 and d.submitted_at >= v_from and d.submitted_at < v_to
           and d.customer_id not in (select public.spectrum_google_test_ids()) group by 1 order by 2 desc, 1 limit 5) z), '[]'::jsonb));
end;
$$;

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
     where x.at is not null and d.customer_id not in (select public.spectrum_google_test_ids())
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
             public.spectrum_booking_json(d)
               || case when d.customer_id in (select public.spectrum_google_test_ids())
                       then jsonb_build_object('sender_name', 'Google test · ' || coalesce(d.sender_name, '')) else '{}'::jsonb end as j
        from public.deliveries d
       order by d.submitted_at desc
       limit 100
    ) y;

  return jsonb_build_object('riders', v_riders, 'deliveries', v_deliveries);
end;
$$;

commit;

notify pgrst, 'reload schema';

-- The result: expect about 19 and 6, and 0 in the last line.
select 'Google test accounts' as item, count(*) as number from public.spectrum_google_test_ids()
union all
select 'Their bookings (marked, not counted)', count(*) from public.deliveries d where d.customer_id in (select public.spectrum_google_test_ids())
union all
select 'Such an email, but a real customer or rider (look at them)', count(*) from auth.users u
 where lower(u.email) ~ '^[a-z]+[.][0-9]{5}@gmail[.]com$' and not public.spectrum_google_test(u.id);
