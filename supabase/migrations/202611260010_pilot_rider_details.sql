-- SmileYobu pilot · Rider details for customers (name, photo, motorbike), like a ride app.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Nothing is deleted, so no "destructive" warning is expected.
--
-- Adds to each rider: display name, photo link, number plate, colour and model of the motorbike.
-- Creates a public photo folder "rider-photos" in Supabase Storage for rider pictures.
-- Fill in the details with 202611260011_pilot_rider_details_fill_in.sql.

begin;

alter table public.riders
  add column if not exists display_name text,
  add column if not exists photo_url text,
  add column if not exists vehicle_plate text,
  add column if not exists vehicle_colour text,
  add column if not exists vehicle_model text;

-- Public folder for rider photos (anyone with the link can see a photo; only the
-- Supabase dashboard can upload).
insert into storage.buckets (id, name, public)
values ('rider-photos', 'rider-photos', true)
on conflict (id) do nothing;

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

revoke all on function public.my_delivery_status(uuid) from public, anon;
grant execute on function public.my_delivery_status(uuid) to authenticated;

commit;

-- Check: expect 5 new rider columns and the photo folder.
select 'Rider detail columns (expect 5)' as item, count(*)::text as result
  from information_schema.columns
 where table_schema = 'public' and table_name = 'riders'
   and column_name in ('display_name', 'photo_url', 'vehicle_plate', 'vehicle_colour', 'vehicle_model')
union all
select 'Photo folder rider-photos', count(*)::text from storage.buckets where id = 'rider-photos';
