-- SmileYobu · SQL 022: "Share delivery" – a private tracking link the customer can send
-- to the recipient or a trusted person (safety). The link holds a long random code;
-- whoever has it sees only: stage, rider first name + photo + motorbike, the rider's
-- position while under way, and the pickup/destination points. No phone numbers,
-- no names of sender/recipient, no prices. The link stops working 2 hours after the
-- delivery ends. Safe to run again. Nothing is deleted.

begin;

alter table public.deliveries add column if not exists share_token text;
create unique index if not exists deliveries_share_token_key on public.deliveries (share_token)
  where share_token is not null;

-- Customer: get (or make) the tracking code for one of their own deliveries.
create or replace function public.customer_share_link(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid() for update;
  if not found then raise exception 'Delivery not found'; end if;
  if d.status in ('delivered', 'cancelled') then raise exception 'This delivery has ended'; end if;
  if d.share_token is null then
    update public.deliveries
       set share_token = replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')
     where id = p_delivery
     returning * into d;
  end if;
  return jsonb_build_object('token', d.share_token, 'reference', d.reference);
end;
$$;
grant execute on function public.customer_share_link(uuid) to authenticated;

-- Anyone with the code (the tracking web page): limited, read-only information.
create or replace function public.public_track(p_token text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  d public.deliveries;
  v jsonb;
begin
  if p_token is null or length(p_token) < 40 then return null; end if;
  select * into d from public.deliveries where share_token = p_token;
  if not found then return null; end if;
  if d.status in ('delivered', 'cancelled')
     and coalesce(d.updated_at, now()) < now() - interval '2 hours' then
    return jsonb_build_object('ended', true, 'status', d.status);
  end if;
  select jsonb_build_object(
      'reference', d.reference,
      'status', d.status,
      'arrived_pickup_at', d.arrived_pickup_at,
      'pickup', jsonb_build_object('lat', d.pickup_lat, 'lng', d.pickup_lng),
      'destination', jsonb_build_object('lat', d.destination_lat, 'lng', d.destination_lng),
      'rider', (select jsonb_build_object(
                  'name', coalesce(nullif(btrim(rd.display_name), ''), split_part(btrim(p.full_name), ' ', 1)),
                  'photo_url', rd.photo_url, 'plate', rd.vehicle_plate,
                  'colour', rd.vehicle_colour, 'model', rd.vehicle_model)
                  from public.delivery_offers o
                  join public.riders rd on rd.user_id = o.rider_id
                  join public.profiles p on p.id = o.rider_id
                 where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                 order by o.offered_at desc limit 1),
      'rider_position', (select jsonb_build_object('lat', rd.last_lat, 'lng', rd.last_lng,
                                  'seconds_ago', floor(extract(epoch from (now() - rd.last_seen_at)))::integer)
                           from public.delivery_offers o
                           join public.riders rd on rd.user_id = o.rider_id
                          where o.delivery_id = d.id and o.status = 'accepted'
                            and d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way')
                            and rd.last_lat is not null
                          limit 1),
      'now', now())
    into v;
  return v;
end;
$$;
revoke all on function public.public_track(text) from public;
grant execute on function public.public_track(text) to anon, authenticated;

commit;

-- Check: expect 1 column and 2 functions.
select 'share_token column (expect 1)' as item, count(*)::text as result from information_schema.columns
 where table_schema = 'public' and table_name = 'deliveries' and column_name = 'share_token'
union all
select 'Share functions (expect 2)', count(*)::text from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname in ('customer_share_link', 'public_track');
