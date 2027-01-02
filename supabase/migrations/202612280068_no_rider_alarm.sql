-- SmileYobu · SQL 068 (28 Dec 2026): Dispatch is told when no rider takes a booking.
--  After 5 minutes:  "No rider yet"   – the search goes on.
--  After 15 minutes: "No rider found" – the search has stopped, Dispatch can tap "Search again".
--  Each alarm comes once; after "Search again" the time starts again.
--  The search itself now also runs every minute when no phone has the app open.
-- Safe to run again.
begin;

create table if not exists public.no_rider_alarms (
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  round integer not null,
  minutes integer not null,
  sent_at timestamptz not null default now(),
  primary key (delivery_id, round, minutes)
);
alter table public.no_rider_alarms enable row level security;
revoke all on public.no_rider_alarms from public, anon, authenticated;

create or replace function public.spectrum_no_rider_tick()
returns void language plpgsql security definer set search_path = '' as $$
declare d record; s record; v_min int; v_asked int; v_text text;
begin
  for d in
    select x.*, now() - public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at) as since
      from public.deliveries x
     where x.status = 'submitted' and coalesce(x.trip_stop, 1) = 1
       and not public.spectrum_waits_for_payment(x.payment_method_preference, x.payment_status, x.final_paid_gmd)
       and not (x.dispatch_round = 1 and x.payment_status is distinct from 'paid' and public.spectrum_google_test(x.customer_id))
       and now() >= public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at) + interval '5 minutes'
       -- Not for old bookings that nobody works on any more.
       and now() <  public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at) + interval '60 minutes'
       and not exists (select 1 from public.delivery_offers o where o.delivery_id = x.id and o.status = 'accepted')
     limit 50
  loop
    v_min := case when d.since >= interval '15 minutes' then 15 else 5 end;
    insert into public.no_rider_alarms (delivery_id, round, minutes) values (d.id, d.dispatch_round, v_min) on conflict do nothing;
    continue when not found;
    select count(distinct o.rider_id) into v_asked from public.delivery_offers o
     where o.delivery_id = d.id and o.dispatch_round = d.dispatch_round;
    v_text := format('%s · ', d.reference) -- spectrum_push adds the name and the places
      || case v_asked when 0 then 'No rider was free nearby.' when 1 then '1 rider was asked, but did not accept.'
              else format('%s riders were asked, but nobody accepted.', v_asked) end
      || case v_min when 5 then ' The search goes on for 10 more minutes.'
              else ' The search has stopped. Tap to open it, then "Search again" or call a rider.' end;
    for s in select distinct r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin') loop
      perform public.spectrum_push(s.user_id, case v_min when 5 then 'No rider yet' else 'No rider found' end, v_text,
        jsonb_build_object('kind', 'dispatch_booking', 'delivery_id', d.id));
    end loop;
  end loop;
exception when others then
  raise warning 'no rider alarm: %', sqlerrm; -- an alarm that fails must never stop the search
end;
$$;
revoke all on function public.spectrum_no_rider_tick() from public, anon, authenticated;

-- The same job as before, every minute: the search (with the parcels that were not delivered) and the alarm.
select cron.schedule('smileyobu_undelivered', '* * * * *',
  'select public.spectrum_dispatch_tick(), public.spectrum_no_rider_tick()');

commit;

select 'SQL 068' as item, case when exists (select 1 from cron.job where jobname = 'smileyobu_undelivered'
    and command like '%no_rider_tick%') then 'OK' else 'PROBLEM' end as result;
