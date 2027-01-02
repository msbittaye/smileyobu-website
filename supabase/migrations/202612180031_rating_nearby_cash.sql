-- SmileYobu · SQL 031: rating reminder + quick tags, "rider nearby" and "prepare cash" notifications.
--  1. About 10 minutes after delivery, if not rated yet: "How was your delivery with Hamza? Tap to rate." (once)
--  2. Rating tags (On time, Friendly … / Late, Rude …), saved as a list and shown to the rider and Dispatch.
--  3. Rider within ~500 m of the pickup or the drop-off: the customer is told (once per stop);
--     if cash is due there: "Please have D640 ready – the exact amount if you can."
-- Safe to run again.

begin;

alter table public.deliveries add column if not exists rating_tags text[];
alter table public.deliveries add column if not exists rating_reminded_at timestamptz;
alter table public.deliveries add column if not exists near_pickup_told_at timestamptz;
alter table public.deliveries add column if not exists near_drop_told_at timestamptz;

-- Rating with tags. The tags are also put in front of the comment, so the rider and
-- Dispatch see them where they already see the comment.
create or replace function public.customer_rate_tags(p_delivery uuid, p_stars integer, p_comment text, p_tags text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_tags text[];
  v_text text;
begin
  if p_stars is null or p_stars not between 1 and 5 then raise exception 'Choose 1 to 5 stars'; end if;
  select coalesce(array_agg(distinct left(btrim(t), 40)), '{}') into v_tags
    from unnest(coalesce(p_tags, '{}')) t where btrim(t) <> '';
  v_text := concat_ws(' — ', nullif(array_to_string(v_tags, ' · '), ''), nullif(left(btrim(coalesce(p_comment, '')), 500), ''));
  update public.deliveries
     set customer_rating = p_stars, rating_tags = v_tags, rating_comment = nullif(v_text, ''),
         rated_at = now(), updated_at = now()
   where id = p_delivery and customer_id = auth.uid() and status = 'delivered';
  if not found then raise exception 'You can rate a delivery once it is delivered'; end if;
  return jsonb_build_object('ok', true, 'message', 'Thank you for your rating');
end;
$$;
revoke all on function public.customer_rate_tags(uuid, integer, text, text[]) from public, anon;
grant execute on function public.customer_rate_tags(uuid, integer, text, text[]) to authenticated;

-- Rider's first name for messages to the customer.
create or replace function public.spectrum_rider_first_name(p_rider uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(nullif(btrim(rd.display_name), ''), nullif(split_part(btrim(p.full_name), ' ', 1), ''), 'Your rider')
    from public.riders rd join public.profiles p on p.id = rd.user_id where rd.user_id = p_rider;
$$;

-- Rating reminders (run about once a minute).
create or replace function public.spectrum_rating_reminders()
returns void language plpgsql security definer set search_path = '' as $$
declare d record;
begin
  for d in
    select x.id, x.customer_id, x.reference,
           (select public.spectrum_rider_first_name(o.rider_id) from public.delivery_offers o
             where o.delivery_id = x.id and o.status in ('accepted', 'completed')
             order by o.offered_at desc limit 1) as rider
      from public.deliveries x
     where x.status = 'delivered' and x.customer_rating is null and x.rating_reminded_at is null
       and x.delivered_at between now() - interval '6 hours' and now() - interval '10 minutes'
     limit 50
  loop
    update public.deliveries set rating_reminded_at = now() where id = d.id;
    perform public.spectrum_push(d.customer_id, 'How was your delivery?',
      format('%s · How was your delivery with %s? Tap to rate.', d.reference, coalesce(d.rider, 'your rider')),
      jsonb_build_object('kind', 'delivery', 'delivery_id', d.id, 'action', 'rate'));
  end loop;
end;
$$;
revoke all on function public.spectrum_rating_reminders() from public, anon, authenticated;

-- Rider position changed: tell the customer when the rider is close (once per stop),
-- and run the rating reminders at most once a minute.
create or replace function public.spectrum_rider_moved()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_name text;
  v_cash boolean;
  v_timing text;
  v_last timestamptz;
begin
  if new.last_lat is null or new.last_lng is null then return null; end if;
  select x.* into d from public.deliveries x
    join public.delivery_offers o on o.delivery_id = x.id and o.rider_id = new.user_id and o.status = 'accepted'
   where x.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way')
   order by o.offered_at desc limit 1;
  if found then
    v_name := public.spectrum_rider_first_name(new.user_id);
    v_cash := d.payment_method_preference = 'Cash' and d.payment_status is distinct from 'paid';
    v_timing := public.spectrum_timing(d.payment_timing_preference);
    if d.status in ('assigned', 'heading_to_pickup') and d.near_pickup_told_at is null and d.arrived_pickup_at is null
       and public.spectrum_km(new.last_lat, new.last_lng, d.pickup_lat, d.pickup_lng) <= 0.5 then
      update public.deliveries set near_pickup_told_at = now() where id = d.id;
      perform public.spectrum_push(d.customer_id, 'Arriving soon',
        format('%s · %s is nearby and will be at the pickup in a moment.%s', d.reference, v_name,
          case when v_cash and v_timing = 'Pay at pickup'
               then format(' Cash payment: please have D%s ready – the exact amount if you can.', d.estimated_fee_gmd) else '' end),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    elsif d.status in ('collected', 'on_the_way') and d.near_drop_told_at is null and d.arrived_drop_at is null
       and d.return_started_at is null
       and public.spectrum_km(new.last_lat, new.last_lng, d.destination_lat, d.destination_lng) <= 0.5 then
      update public.deliveries set near_drop_told_at = now() where id = d.id;
      perform public.spectrum_push(d.customer_id, 'Arriving soon',
        format('%s · %s is nearby with the parcel. Please let the recipient know.%s', d.reference, v_name,
          case when v_cash and v_timing = 'Pay at delivery'
               then format(' Cash payment at drop-off: D%s – the exact amount if possible.', d.estimated_fee_gmd) else '' end),
        jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
    end if;
  end if;

  select (value #>> '{}')::timestamptz into v_last from public.app_settings where key = 'rating_sweep_at';
  if v_last is null or v_last < now() - interval '1 minute' then
    insert into public.app_settings (key, value) values ('rating_sweep_at', to_jsonb(now()))
      on conflict (key) do update set value = excluded.value, updated_at = now();
    perform public.spectrum_rating_reminders();
  end if;
  return null;
exception when others then
  return null; -- never block a rider's location update
end;
$$;
drop trigger if exists riders_moved on public.riders;
create trigger riders_moved
  after update of last_lat, last_lng on public.riders
  for each row execute function public.spectrum_rider_moved();

commit;

-- Also run the rating reminders every minute with pg_cron, if it can be switched on here
-- (otherwise they run whenever a rider's phone reports its position).
do $$
begin
  create extension if not exists pg_cron;
  perform cron.unschedule(jobid) from cron.job where jobname = 'smileyobu_rating_reminders';
  perform cron.schedule('smileyobu_rating_reminders', '* * * * *', 'select public.spectrum_rating_reminders()');
exception when others then
  raise notice 'pg_cron not available – rating reminders run with rider location updates instead';
end $$;

select 'Rating / nearby rules (expect 1)' as item, count(*)::text as result
  from pg_trigger where tgname = 'riders_moved';
