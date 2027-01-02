-- SmileYobu · SQL 050: Statistics for Dispatch, including returns (owner, 25 Dec 2026).
-- Needs SQL 049 first. Run once in the SQL Editor. Safe to run again.
-- It only reads: no booking, payment or setting is changed.

begin;

do $$
begin
  if to_regprocedure('public.spectrum_unpaid_tick()') is null then
    raise exception 'Please run SQL 049 first, then run this file again';
  end if;
end $$;

-- The main numbers between two moments. A trip is one booking; every drop-off is one parcel.
create or replace function public.spectrum_stats(p_from timestamptz, p_to timestamptz)
returns jsonb language sql stable security definer set search_path = '' as $$
  with booked as (
    select d.* from public.deliveries d
     where coalesce(d.trip_stop, 1) = 1 and d.submitted_at >= p_from and d.submitted_at < p_to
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
  ), offers as (
    select o.status::text as status from public.delivery_offers o
      join public.deliveries d on d.id = o.delivery_id
     where coalesce(d.trip_stop, 1) = 1 and o.offered_at >= p_from and o.offered_at < p_to and o.status::text not in ('pending', 'withdrawn')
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

-- Dispatch: statistics from one day to another (both included, days in The Gambia).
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
    'riders', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'delivered', delivered, 'returned', returned,
          'earned', earned, 'rating', rating, 'offers', offers, 'accepted', accepted) order by delivered desc, name) from (
        select coalesce(nullif(btrim(r.display_name), ''), p.full_name) as name,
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

revoke all on function public.spectrum_stats(timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function public.dispatch_statistics(date, date) from public, anon;
grant execute on function public.dispatch_statistics(date, date) to authenticated;

commit;

-- Check: your numbers of the last 30 days.
select key as item, value as result from jsonb_each_text(public.spectrum_stats(now() - interval '30 days', now()))
 where key in ('bookings', 'delivered', 'returned', 'return_cost', 'second_tries', 'cancelled', 'income', 'rider_pay') order by 1;
