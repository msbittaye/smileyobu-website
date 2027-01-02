-- SmileYobu pilot · Rider onboarding, motorbike fleet and safety checks.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Nothing is deleted, so no "destructive" warning is expected.
--
-- Adds
--   * rider_applications: people apply to ride from the app (details, documents, payout).
--   * motorbikes: the fleet (SmileYobu's motorbikes, and riders' own motorbikes later).
--   * Storage: private folder "rider-documents" (ID, licence, insurance) - only the applicant,
--     Dispatch and admin can open it; face photos go to the public "rider-photos" folder.
--   * Admin only: approve / ask for changes / reject; add and assign motorbikes.
--     Dispatch can see applications and the fleet, but cannot approve.
--   * A rider cannot go online with an expired licence, without a motorbike, or with
--     expired motorbike insurance / road licence.
--   * Rider share per rider: 30% on a SmileYobu motorbike, 80% on their own motorbike.
--   * Test setup: msbittaye@gmail.com becomes admin (keeps Dispatch); the test rider
--     gets a test motorbike from the details already entered.

begin;

-- 1. Tables -------------------------------------------------------------------
create table if not exists public.motorbikes (
  id uuid primary key default gen_random_uuid(),
  plate text not null unique,
  model text, colour text, photo_path text,
  insurance_expiry date, road_licence_expiry date, last_service date,
  owned_by_rider boolean not null default false,
  active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.motorbikes enable row level security;

alter table public.riders
  add column if not exists motorbike_id uuid references public.motorbikes(id) on delete set null,
  add column if not exists licence_expiry date,
  add column if not exists own_motorbike boolean not null default false,
  add column if not exists rider_share numeric not null default 0.30
    check (rider_share >= 0 and rider_share <= 1);
create unique index if not exists riders_one_per_motorbike on public.riders(motorbike_id) where motorbike_id is not null;

create table if not exists public.rider_applications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  status text not null default 'draft'
    check (status in ('draft', 'submitted', 'changes_requested', 'approved', 'rejected')),
  -- Personal
  first_name text, surname text, date_of_birth date, phone text, address text, face_photo_path text,
  -- Identity
  id_type text, id_type_other text, id_number text, id_expiry date, id_front_path text, id_back_path text,
  -- Driving licence
  licence_number text, licence_category text, licence_expiry date, licence_photo_path text,
  licence_valid_confirmed boolean not null default false,
  -- Emergency contact and (optional) guarantor
  emergency_name text, emergency_relationship text, emergency_phone text,
  guarantor_name text, guarantor_phone text, guarantor_address text,
  -- Where earnings are paid
  payout_method text, payout_name text, payout_number text,
  -- Own motorbike (optional, for later)
  own_motorbike boolean not null default false,
  bike_plate text, bike_model text, bike_colour text, bike_photo_path text,
  bike_insurance_expiry date, bike_insurance_photo_path text, bike_road_licence_expiry date,
  -- Agreement and review
  terms_accepted boolean not null default false,
  submitted_at timestamptz, reviewed_at timestamptz, reviewed_by uuid, review_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.rider_applications enable row level security;
revoke all on table public.rider_applications from anon, authenticated;
revoke all on table public.motorbikes from anon, authenticated;

-- 2. Storage folders and who may use them --------------------------------------
insert into storage.buckets (id, name, public) values ('rider-documents', 'rider-documents', false)
on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('rider-photos', 'rider-photos', true)
on conflict (id) do nothing;

drop policy if exists "rider docs: own folder upload" on storage.objects;
create policy "rider docs: own folder upload" on storage.objects for insert to authenticated
  with check (bucket_id in ('rider-documents', 'rider-photos')
              and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "rider docs: own folder replace" on storage.objects;
create policy "rider docs: own folder replace" on storage.objects for update to authenticated
  using (bucket_id in ('rider-documents', 'rider-photos') and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "rider docs: read own or staff" on storage.objects;
create policy "rider docs: read own or staff" on storage.objects for select to authenticated
  using (bucket_id = 'rider-documents'
         and ((storage.foldername(name))[1] = auth.uid()::text
              or exists (select 1 from public.user_roles ur
                          where ur.user_id = auth.uid() and ur.role in ('dispatcher', 'admin'))));

-- 3. Helpers --------------------------------------------------------------------
create or replace function public.spectrum_require_admin()
returns uuid language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (select 1 from public.user_roles ur
        where ur.user_id = auth.uid() and ur.role = 'admin') then
    raise exception 'Only an admin can do this';
  end if;
  return auth.uid();
end;
$$;

-- The rider's share of a delivery charge (their own rate).
create or replace function public.spectrum_rider_share(p_rider uuid, p_fee numeric)
returns numeric language sql stable security definer set search_path = '' as $$
  select round(coalesce(p_fee, 0) * coalesce((select r.rider_share from public.riders r where r.user_id = p_rider), 0.30), 2);
$$;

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
      'cancelled_at', d.cancelled_at)
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.id = p_offer and d.id = p_delivery;
$$;

create or replace function public.spectrum_rider_state(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.riders;
  v_offer jsonb;
  v_active jsonb;
  v_accepted integer;
  v_answered integer;
begin
  select * into v_r from public.riders where user_id = p_uid;

  select jsonb_build_object(
      'offer_id', o.id,
      'seconds_left', greatest(0, floor(extract(epoch from (o.expires_at - now()))))::integer,
      'reference', d.reference,
      'pickup_label', d.pickup_label, 'pickup_lat', d.pickup_lat, 'pickup_lng', d.pickup_lng,
      'pickup_landmarks', d.pickup_landmarks,
      'destination_label', d.destination_label, 'destination_lat', d.destination_lat,
      'destination_lng', d.destination_lng, 'destination_landmarks', d.destination_landmarks,
      'parcel_size', d.parcel_size, 'fragile', d.fragile,
      'estimated_km', d.estimated_km, 'fee_gmd', d.estimated_fee_gmd,
      'rider_earnings_gmd', public.spectrum_rider_share(o.rider_id, d.estimated_fee_gmd),
      'payment_method', d.payment_method_preference,
      'payment_timing', public.spectrum_timing(d.payment_timing_preference),
      'payment_status', d.payment_status,
      'distance_km', o.distance_km, 'eta_minutes', o.eta_minutes,
      'scheduled_for', d.scheduled_for)
    into v_offer
    from public.delivery_offers o
    join public.deliveries d on d.id = o.delivery_id
   where o.rider_id = p_uid and o.status = 'pending' and o.expires_at > now()
   order by o.offered_at
   limit 1;

  select public.spectrum_rider_delivery_json(o.delivery_id, o.id)
    into v_active
    from public.delivery_offers o
   where o.rider_id = p_uid and o.status = 'accepted'
   order by o.decided_at desc
   limit 1;

  select count(*) filter (where o.status in ('accepted', 'completed', 'released')),
         count(*) filter (where o.status in ('accepted', 'completed', 'released', 'rejected', 'expired'))
    into v_accepted, v_answered
    from public.delivery_offers o
   where o.rider_id = p_uid and o.offered_at > now() - interval '30 days';

  return jsonb_build_object(
    'online', coalesce(v_r.is_online, false),
    'online_since', v_r.online_since,
    'offer', v_offer,
    'active', v_active,
    'accepted_30d', coalesce(v_accepted, 0),
    'answered_30d', coalesce(v_answered, 0));
end;
$$;

create or replace function public.rider_set_online(p_online boolean, p_lat double precision,
                                                   p_lng double precision)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_r record;
begin
  if coalesce(p_online, false) then
    -- Safety checks before going online (pilot onboarding, 26 Nov 2026).
    select r.*, m.plate as bike_plate, m.insurance_expiry as bike_insurance, m.road_licence_expiry as bike_road_licence
      into v_r
      from public.riders r
      left join public.motorbikes m on m.id = r.motorbike_id and m.active
     where r.user_id = v_uid;
    if v_r.licence_expiry is not null and v_r.licence_expiry < current_date then
      raise exception 'Your driving licence has expired. Please contact SmileYobu';
    end if;
    if v_r.bike_plate is null then
      raise exception 'No motorbike is assigned to you yet. Please contact SmileYobu';
    end if;
    if v_r.bike_insurance is not null and v_r.bike_insurance < current_date then
      raise exception 'The insurance of motorbike % has expired. Please contact SmileYobu', v_r.bike_plate;
    end if;
    if v_r.bike_road_licence is not null and v_r.bike_road_licence < current_date then
      raise exception 'The road licence of motorbike % has expired. Please contact SmileYobu', v_r.bike_plate;
    end if;
    if p_lat is null or p_lng is null
       or not (p_lat between 12.9 and 14.0 and p_lng between -17.0 and -13.5) then
      raise exception 'Your position must be inside The Gambia to go online';
    end if;
    update public.riders
       set online_since = case when is_online then online_since else now() end,
           is_online = true, last_lat = p_lat, last_lng = p_lng, last_seen_at = now()
     where user_id = v_uid;
  else
    -- An unanswered offer counts as declined, so the next rider is tried at once.
    update public.delivery_offers
       set status = 'rejected', decided_at = now(), rejection_reason = 'Went offline'
     where rider_id = v_uid and status = 'pending';
    update public.riders
       set is_online = false, online_since = null
     where user_id = v_uid;
  end if;
  perform public.spectrum_dispatch_tick();
  return public.spectrum_rider_state(v_uid);
end;
$$;

-- 4. Applicant functions ----------------------------------------------------------
create or replace function public.my_rider_application()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  return (select to_jsonb(a) from public.rider_applications a where a.user_id = auth.uid());
end;
$$;

-- Saves the form (draft). Only while it is a draft or changes were requested.
create or replace function public.save_rider_application(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_status text;
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  insert into public.rider_applications (user_id) values (auth.uid()) on conflict (user_id) do nothing;
  select status into v_status from public.rider_applications where user_id = auth.uid();
  if v_status not in ('draft', 'changes_requested') then
    raise exception 'This application can no longer be changed';
  end if;
  update public.rider_applications set
    first_name = nullif(btrim(p->>'first_name'), ''), surname = nullif(btrim(p->>'surname'), ''),
    date_of_birth = nullif(p->>'date_of_birth', '')::date, phone = nullif(btrim(p->>'phone'), ''),
    address = nullif(btrim(p->>'address'), ''), face_photo_path = nullif(p->>'face_photo_path', ''),
    id_type = nullif(p->>'id_type', ''), id_type_other = nullif(btrim(p->>'id_type_other'), ''),
    id_number = nullif(btrim(p->>'id_number'), ''), id_expiry = nullif(p->>'id_expiry', '')::date,
    id_front_path = nullif(p->>'id_front_path', ''), id_back_path = nullif(p->>'id_back_path', ''),
    licence_number = nullif(btrim(p->>'licence_number'), ''), licence_category = nullif(btrim(p->>'licence_category'), ''),
    licence_expiry = nullif(p->>'licence_expiry', '')::date, licence_photo_path = nullif(p->>'licence_photo_path', ''),
    licence_valid_confirmed = coalesce((p->>'licence_valid_confirmed')::boolean, false),
    emergency_name = nullif(btrim(p->>'emergency_name'), ''), emergency_relationship = nullif(btrim(p->>'emergency_relationship'), ''),
    emergency_phone = nullif(btrim(p->>'emergency_phone'), ''),
    guarantor_name = nullif(btrim(p->>'guarantor_name'), ''), guarantor_phone = nullif(btrim(p->>'guarantor_phone'), ''),
    guarantor_address = nullif(btrim(p->>'guarantor_address'), ''),
    payout_method = nullif(p->>'payout_method', ''), payout_name = nullif(btrim(p->>'payout_name'), ''),
    payout_number = nullif(btrim(p->>'payout_number'), ''),
    own_motorbike = coalesce((p->>'own_motorbike')::boolean, false),
    bike_plate = nullif(upper(btrim(p->>'bike_plate')), ''), bike_model = nullif(btrim(p->>'bike_model'), ''),
    bike_colour = nullif(btrim(p->>'bike_colour'), ''), bike_photo_path = nullif(p->>'bike_photo_path', ''),
    bike_insurance_expiry = nullif(p->>'bike_insurance_expiry', '')::date,
    bike_insurance_photo_path = nullif(p->>'bike_insurance_photo_path', ''),
    bike_road_licence_expiry = nullif(p->>'bike_road_licence_expiry', '')::date,
    terms_accepted = coalesce((p->>'terms_accepted')::boolean, false),
    updated_at = now()
  where user_id = auth.uid();
  return public.my_rider_application();
end;
$$;

-- Sends the application for review once everything required is there.
create or replace function public.submit_rider_application()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  a public.rider_applications;
  v_missing text[] := '{}';
begin
  select * into a from public.rider_applications where user_id = auth.uid();
  if not found then raise exception 'Please fill in the form first'; end if;
  if a.status not in ('draft', 'changes_requested') then raise exception 'This application has already been sent'; end if;
  if a.first_name is null or a.surname is null then v_missing := v_missing || 'name'::text; end if;
  if a.date_of_birth is null then v_missing := v_missing || 'date of birth'::text;
  elsif a.date_of_birth > current_date - interval '18 years' then raise exception 'Riders must be at least 18 years old'; end if;
  if a.phone is null or a.address is null then v_missing := v_missing || 'phone and address'::text; end if;
  if a.face_photo_path is null then v_missing := v_missing || 'photo of yourself'::text; end if;
  if a.id_type is null or a.id_number is null or a.id_front_path is null then v_missing := v_missing || 'identity document'::text; end if;
  if a.id_type = 'Other' and a.id_type_other is null then v_missing := v_missing || 'name of the identity document'::text; end if;
  if a.licence_number is null or a.licence_expiry is null or a.licence_photo_path is null then v_missing := v_missing || 'driving licence'::text; end if;
  if a.licence_expiry is not null and a.licence_expiry < current_date then raise exception 'Your driving licence has expired'; end if;
  if not a.licence_valid_confirmed then v_missing := v_missing || 'confirmation that your licence is valid'::text; end if;
  if a.emergency_name is null or a.emergency_phone is null then v_missing := v_missing || 'emergency contact'::text; end if;
  if a.payout_method is null or a.payout_number is null then v_missing := v_missing || 'where to pay your earnings'::text; end if;
  if a.own_motorbike and (a.bike_plate is null or a.bike_photo_path is null or a.bike_insurance_expiry is null) then
    v_missing := v_missing || 'motorbike details'::text;
  end if;
  if not a.terms_accepted then v_missing := v_missing || 'agreement to the rider terms'::text; end if;
  if array_length(v_missing, 1) > 0 then
    raise exception 'Still missing: %', array_to_string(v_missing, ', ');
  end if;
  update public.rider_applications
     set status = 'submitted', submitted_at = now(), review_note = null, updated_at = now()
   where id = a.id;
  return public.my_rider_application();
end;
$$;

-- 5. Staff: applications and fleet (Dispatch can view; admin decides) -------------
create or replace function public.rider_applications_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
begin
  return coalesce((select jsonb_agg(to_jsonb(a) || jsonb_build_object('email', u.email)
                     order by case a.status when 'submitted' then 0 when 'changes_requested' then 1 else 2 end,
                              coalesce(a.submitted_at, a.updated_at) desc)
                     from public.rider_applications a
                     join auth.users u on u.id = a.user_id
                    where a.status <> 'draft'), '[]'::jsonb);
end;
$$;

create or replace function public.fleet_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
begin
  return jsonb_build_object(
    'motorbikes', coalesce((select jsonb_agg(to_jsonb(m) || jsonb_build_object(
        'rider_id', r.user_id,
        'rider_name', coalesce(nullif(btrim(r.display_name), ''), p.full_name))
        order by m.active desc, m.plate)
      from public.motorbikes m
      left join public.riders r on r.motorbike_id = m.id
      left join public.profiles p on p.id = r.user_id), '[]'::jsonb),
    'riders', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', r.user_id, 'name', coalesce(nullif(btrim(r.display_name), ''), p.full_name),
        'motorbike_id', r.motorbike_id) order by p.full_name)
      from public.riders r
      join public.profiles p on p.id = r.user_id
     where r.approved_at is not null and r.suspended_at is null), '[]'::jsonb),
    'is_admin', exists (select 1 from public.user_roles ur where ur.user_id = auth.uid() and ur.role = 'admin'));
end;
$$;

-- Admin: add or change a motorbike (p.id empty = new).
create or replace function public.admin_save_motorbike(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  v_id uuid := nullif(p->>'id', '')::uuid;
begin
  if coalesce(btrim(p->>'plate'), '') = '' then raise exception 'The number plate is required'; end if;
  if v_id is null then
    insert into public.motorbikes (plate, model, colour, photo_path, insurance_expiry, road_licence_expiry, last_service, owned_by_rider, notes)
    values (upper(btrim(p->>'plate')), nullif(btrim(p->>'model'), ''), nullif(btrim(p->>'colour'), ''), nullif(p->>'photo_path', ''),
            nullif(p->>'insurance_expiry', '')::date, nullif(p->>'road_licence_expiry', '')::date,
            nullif(p->>'last_service', '')::date, coalesce((p->>'owned_by_rider')::boolean, false), nullif(btrim(p->>'notes'), ''))
    returning id into v_id;
  else
    update public.motorbikes set
      plate = upper(btrim(p->>'plate')), model = nullif(btrim(p->>'model'), ''), colour = nullif(btrim(p->>'colour'), ''),
      photo_path = coalesce(nullif(p->>'photo_path', ''), photo_path),
      insurance_expiry = nullif(p->>'insurance_expiry', '')::date, road_licence_expiry = nullif(p->>'road_licence_expiry', '')::date,
      last_service = nullif(p->>'last_service', '')::date, active = coalesce((p->>'active')::boolean, active),
      notes = nullif(btrim(p->>'notes'), ''), updated_at = now()
    where id = v_id;
  end if;
  -- Keep what customers see on the rider up to date.
  update public.riders r set vehicle_plate = m.plate, vehicle_model = m.model, vehicle_colour = m.colour
    from public.motorbikes m where m.id = v_id and r.motorbike_id = v_id;
  return jsonb_build_object('ok', true, 'message', 'Motorbike saved', 'id', v_id);
end;
$$;

-- Admin: give a motorbike to a rider (p_rider null = take it back).
create or replace function public.admin_assign_motorbike(p_motorbike uuid, p_rider uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  m public.motorbikes;
begin
  select * into m from public.motorbikes where id = p_motorbike;
  if not found then raise exception 'Motorbike not found'; end if;
  update public.riders set motorbike_id = null, vehicle_plate = null, vehicle_model = null, vehicle_colour = null
   where motorbike_id = p_motorbike;
  if p_rider is not null then
    update public.riders set motorbike_id = m.id, vehicle_plate = m.plate, vehicle_model = m.model, vehicle_colour = m.colour,
           own_motorbike = m.owned_by_rider, rider_share = case when m.owned_by_rider then 0.80 else 0.30 end
     where user_id = p_rider;
  end if;
  return jsonb_build_object('ok', true, 'message', case when p_rider is null then 'Motorbike taken back' else 'Motorbike assigned' end);
end;
$$;

-- Admin: decide on an application. p_decision: approve | changes | reject.
-- Approve: the account becomes a rider (approved), with the motorbike given (or their own).
create or replace function public.admin_review_application(p_application uuid, p_decision text, p_note text,
                                                           p_motorbike uuid, p_photo_url text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  a public.rider_applications;
  v_bike uuid := p_motorbike;
begin
  select * into a from public.rider_applications where id = p_application for update;
  if not found then raise exception 'Application not found'; end if;
  if p_decision in ('changes', 'reject') then
    if coalesce(btrim(p_note), '') = '' then raise exception 'Please write a short note for the applicant'; end if;
    update public.rider_applications
       set status = case p_decision when 'changes' then 'changes_requested' else 'rejected' end,
           review_note = left(btrim(p_note), 500), reviewed_at = now(), reviewed_by = v_uid, updated_at = now()
     where id = a.id;
    return jsonb_build_object('ok', true, 'message', case p_decision when 'changes' then 'Changes requested' else 'Application rejected' end);
  end if;
  if p_decision <> 'approve' then raise exception 'Unknown decision'; end if;
  if a.status not in ('submitted', 'changes_requested') then raise exception 'Only a sent application can be approved'; end if;

  -- Their own motorbike becomes part of the fleet list, marked as the rider's.
  if a.own_motorbike then
    insert into public.motorbikes (plate, model, colour, photo_path, insurance_expiry, road_licence_expiry, owned_by_rider)
    values (a.bike_plate, a.bike_model, a.bike_colour, a.bike_photo_path, a.bike_insurance_expiry, a.bike_road_licence_expiry, true)
    on conflict (plate) do update set owned_by_rider = true, updated_at = now()
    returning id into v_bike;
  end if;

  insert into public.user_roles (user_id, role, granted_at) values (a.user_id, 'rider', now()) on conflict do nothing;
  insert into public.riders (user_id, approved_at, created_at) values (a.user_id, now(), now())
  on conflict (user_id) do update set approved_at = coalesce(public.riders.approved_at, now()), suspended_at = null;
  update public.riders
     set display_name = a.first_name || ' ' || a.surname,
         photo_url = coalesce(nullif(p_photo_url, ''), photo_url),
         licence_expiry = a.licence_expiry
   where user_id = a.user_id;
  if v_bike is not null then
    perform public.admin_assign_motorbike(v_bike, a.user_id);
  end if;
  update public.rider_applications
     set status = 'approved', review_note = nullif(btrim(p_note), ''), reviewed_at = now(), reviewed_by = v_uid, updated_at = now()
   where id = a.id;
  return jsonb_build_object('ok', true, 'message',
    case when v_bike is null then 'Approved. Assign a motorbike before they can go online' else 'Approved and motorbike assigned' end);
end;
$$;

-- 6. Who may call what -------------------------------------------------------------
revoke all on function public.spectrum_require_admin() from public, anon, authenticated;
revoke all on function public.spectrum_rider_share(uuid, numeric) from public, anon, authenticated;
revoke all on function public.spectrum_rider_delivery_json(uuid, uuid) from public, anon, authenticated;
revoke all on function public.spectrum_rider_state(uuid) from public, anon, authenticated;
revoke all on function public.rider_set_online(boolean, double precision, double precision) from public, anon;
revoke all on function public.my_rider_application() from public, anon;
revoke all on function public.save_rider_application(jsonb) from public, anon;
revoke all on function public.submit_rider_application() from public, anon;
revoke all on function public.rider_applications_list() from public, anon;
revoke all on function public.fleet_list() from public, anon;
revoke all on function public.admin_save_motorbike(jsonb) from public, anon;
revoke all on function public.admin_assign_motorbike(uuid, uuid) from public, anon;
revoke all on function public.admin_review_application(uuid, text, text, uuid, text) from public, anon;
grant execute on function public.rider_set_online(boolean, double precision, double precision) to authenticated;
grant execute on function public.my_rider_application() to authenticated;
grant execute on function public.save_rider_application(jsonb) to authenticated;
grant execute on function public.submit_rider_application() to authenticated;
grant execute on function public.rider_applications_list() to authenticated;
grant execute on function public.fleet_list() to authenticated;
grant execute on function public.admin_save_motorbike(jsonb) to authenticated;
grant execute on function public.admin_assign_motorbike(uuid, uuid) to authenticated;
grant execute on function public.admin_review_application(uuid, text, text, uuid, text) to authenticated;

-- 7. Test setup -----------------------------------------------------------------------
-- msbittaye@gmail.com: admin (keeps Dispatch and customer).
insert into public.user_roles (user_id, role, granted_at)
select u.id, 'admin'::public.app_role, now() from auth.users u where lower(u.email) = 'msbittaye@gmail.com'
on conflict do nothing;

-- The test rider gets a SmileYobu test motorbike from the details already entered.
insert into public.motorbikes (plate, model, colour)
select coalesce(r.vehicle_plate, 'TEST 0001'), r.vehicle_model, r.vehicle_colour
  from public.riders r join auth.users u on u.id = r.user_id
 where lower(u.email) = 'msbittaye@live.com' and r.motorbike_id is null
on conflict (plate) do nothing;
update public.riders r
   set motorbike_id = m.id
  from public.motorbikes m, auth.users u
 where u.id = r.user_id and lower(u.email) = 'msbittaye@live.com' and r.motorbike_id is null
   and m.plate = coalesce(r.vehicle_plate, 'TEST 0001');

commit;

-- Check. Expected: 2 tables, motorbike assigned to the test rider, admin role.
select 'Tables rider_applications + motorbikes (expect 2)' as item, count(*)::text as result
  from information_schema.tables where table_schema = 'public' and table_name in ('rider_applications', 'motorbikes')
union all
select 'Test rider motorbike', coalesce((select m.plate from public.riders r join auth.users u on u.id = r.user_id
   join public.motorbikes m on m.id = r.motorbike_id where lower(u.email) = 'msbittaye@live.com'), 'none')
union all
select 'Admin accounts', coalesce((select string_agg(u.email, ', ') from public.user_roles ur join auth.users u on u.id = ur.user_id
   where ur.role = 'admin'), 'none');
