-- SmileYobu pilot · CHECK ONLY (changes nothing). Run in the Supabase SQL Editor
-- right after a test booking, while the rider phone shows "You are online".
-- Send a screenshot of the result.

select *
from (
  -- 1. The rider: online? position? last contact?
  select 1 as n, 'Rider' as what, u.email as who,
         case when rd.is_online then 'ONLINE' else 'offline' end as state,
         'last contact ' || coalesce(round(extract(epoch from (now() - rd.last_seen_at)))::text || ' s ago', 'never')
           || ' · position ' || coalesce(round(rd.last_lat::numeric, 4)::text || ', ' || round(rd.last_lng::numeric, 4)::text, 'none')
           as details
    from public.riders rd
    join auth.users u on u.id = rd.user_id
  union all
  -- 2. The 5 latest bookings: status, age, pickup position.
  select 2, 'Booking ' || d.reference, u.email,
         public.spectrum_search_state(d.id),
         'made ' || round(extract(epoch from (now() - d.submitted_at)) / 60)::text || ' min ago · pickup '
           || coalesce(round(d.pickup_lat::numeric, 4)::text || ', ' || round(d.pickup_lng::numeric, 4)::text, 'NO PIN')
           || coalesce(' · scheduled ' || d.scheduled_for::text, '')
    from (select * from public.deliveries order by submitted_at desc limit 5) d
    left join auth.users u on u.id = d.customer_id
  union all
  -- 3. The 5 latest offers.
  select 3, 'Offer ' || dl.reference, u.email, o.status::text,
         'sent ' || round(extract(epoch from (now() - o.offered_at)))::text || ' s ago · '
           || coalesce(o.distance_km::text || ' km away', '') || coalesce(' · ' || o.rejection_reason, '')
    from (select * from public.delivery_offers order by offered_at desc limit 5) o
    join public.deliveries dl on dl.id = o.delivery_id
    join auth.users u on u.id = o.rider_id
) x
order by n;
