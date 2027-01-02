-- SmileYobu pilot · Step 1: bookings saved online.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- Adds a few booking details the app collects, plus three secure functions:
--   create_delivery     a signed-in customer saves a booking (they can only create their own)
--   my_deliveries       a customer reads their own bookings
--   dispatch_deliveries a dispatcher reads all bookings
-- Phones still cannot write to tables directly; all changes go through these functions.

begin;

alter table public.deliveries
  add column if not exists pickup_landmarks text,
  add column if not exists destination_landmarks text,
  add column if not exists tip_gmd numeric not null default 0,
  add column if not exists scheduled_for timestamptz,
  add column if not exists no_prohibited_items_confirmed boolean not null default false;

create or replace function public.create_delivery(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_ref text;
  v_fee numeric := (p->>'fee_gmd')::numeric;
  v_tip numeric := coalesce((p->>'tip_gmd')::numeric, 0);
  v_timing public.spectrum_payment_timing;
begin
  if auth.uid() is null then
    raise exception 'Please sign in to send a delivery';
  end if;
  if coalesce(btrim(p->>'sender_name'), '') = '' or coalesce(btrim(p->>'recipient_name'), '') = '' then
    raise exception 'Sender and recipient names are required';
  end if;
  if coalesce(btrim(p->>'pickup_label'), '') = '' or coalesce(btrim(p->>'destination_label'), '') = '' then
    raise exception 'Pickup and destination are required';
  end if;
  if v_fee is null or v_fee <= 0 or v_fee > 100000 then
    raise exception 'Invalid delivery fee';
  end if;
  if v_tip < 0 or v_tip > 5000 then
    raise exception 'Invalid tip';
  end if;
  -- Coordinates, when given, must be in The Gambia.
  if (p->>'pickup_lat') is not null and not ((p->>'pickup_lat')::float8 between 13.0 and 13.9
      and (p->>'pickup_lng')::float8 between -16.9 and -13.7) then
    raise exception 'Pickup is outside The Gambia';
  end if;
  if (p->>'destination_lat') is not null and not ((p->>'destination_lat')::float8 between 13.0 and 13.9
      and (p->>'destination_lng')::float8 between -16.9 and -13.7) then
    raise exception 'Destination is outside The Gambia';
  end if;

  v_timing := case p->>'payment_timing'
    when 'Pay now' then 'immediately'::public.spectrum_payment_timing
    when 'Pay at pickup' then 'upon_pickup'::public.spectrum_payment_timing
    else 'at_delivery'::public.spectrum_payment_timing
  end;

  insert into public.deliveries (
    reference, customer_id,
    sender_name, recipient_name, sender_phones, recipient_phones,
    pickup_label, pickup_lat, pickup_lng, pickup_landmarks,
    destination_label, destination_lat, destination_lng, destination_landmarks,
    parcel_size, fragile, no_prohibited_items_confirmed,
    estimated_km, estimated_fee_gmd, quoted_fee_gmd, tip_gmd,
    payment_timing_preference, payment_method_preference, payment_timing, payer,
    scheduled_for
  ) values (
    coalesce(nullif(btrim(p->>'reference'), ''),
      'SD-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 16))),
    auth.uid(),
    btrim(p->>'sender_name'), btrim(p->>'recipient_name'),
    array(select jsonb_array_elements_text(coalesce(p->'sender_phones', '[]'::jsonb))),
    array(select jsonb_array_elements_text(coalesce(p->'recipient_phones', '[]'::jsonb))),
    btrim(p->>'pickup_label'), (p->>'pickup_lat')::float8, (p->>'pickup_lng')::float8, nullif(btrim(p->>'pickup_landmarks'), ''),
    btrim(p->>'destination_label'), (p->>'destination_lat')::float8, (p->>'destination_lng')::float8, nullif(btrim(p->>'destination_landmarks'), ''),
    nullif(p->>'parcel_size', ''), coalesce((p->>'fragile')::boolean, false), coalesce((p->>'no_prohibited_items')::boolean, false),
    (p->>'estimated_km')::numeric, v_fee, v_fee, v_tip,
    p->>'payment_timing', p->>'payment_method', v_timing, 'customer'::public.spectrum_payer,
    (p->>'scheduled_for')::timestamptz
  )
  returning public.deliveries.id, public.deliveries.reference into v_id, v_ref;

  -- History entry, when the events table numbers its rows automatically.
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'delivery_events' and column_name = 'id'
               and (is_identity = 'YES' or column_default is not null)) then
    insert into public.delivery_events (delivery_id, actor_id, event_type, to_status, details)
    values (v_id, auth.uid(), 'created', 'submitted'::public.delivery_status, jsonb_build_object('source', 'app'));
  end if;

  return jsonb_build_object('id', v_id, 'reference', v_ref);
end;
$$;

create or replace function public.my_deliveries()
returns setof public.deliveries
language sql
stable
security definer
set search_path = ''
as $$
  select * from public.deliveries
  where customer_id = auth.uid()
  order by submitted_at desc
  limit 200;
$$;

create or replace function public.dispatch_deliveries()
returns setof public.deliveries
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.user_roles
                 where user_id = auth.uid() and role in ('dispatcher'::public.app_role, 'admin'::public.app_role)) then
    raise exception 'Only Dispatch can see all deliveries';
  end if;
  return query
    select * from public.deliveries order by submitted_at desc limit 300;
end;
$$;

revoke all on function public.create_delivery(jsonb) from public, anon;
revoke all on function public.my_deliveries() from public, anon;
revoke all on function public.dispatch_deliveries() from public, anon;
grant execute on function public.create_delivery(jsonb) to authenticated;
grant execute on function public.my_deliveries() to authenticated;
grant execute on function public.dispatch_deliveries() to authenticated;

commit;

-- Check: should list the five new columns.
select column_name from information_schema.columns
 where table_schema = 'public' and table_name = 'deliveries'
   and column_name in ('pickup_landmarks', 'destination_landmarks', 'tip_gmd', 'scheduled_for', 'no_prohibited_items_confirmed');
