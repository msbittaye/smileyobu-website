-- SmileYobu SQL 71 (29 Dec 2026). Needs SQL 70. Safe to run again.
-- 1. The share of a delivery is the one the rider had when he got it.  2. Offers: the nearest riders first, among them
-- the best acceptance score.  3. Bicycles.  4. Change of vehicle with approval.  5. Suspend or remove a rider.
-- 6. Live map for Dispatch.
begin;

-- Changes a part of an existing function; stops with a clear message when the part is not there.
create or replace function pg_temp.patch(p_function regprocedure, p_from text, p_to text, p_from2 text default null, p_to2 text default null)
returns void language plpgsql as $$
declare v text := replace(pg_get_functiondef(p_function), chr(13), '');
begin
  -- Files copied on Windows have other line ends; without this step the same text is not found.
  p_from := replace(p_from, chr(13), ''); p_to := replace(p_to, chr(13), '');
  p_from2 := replace(p_from2, chr(13), ''); p_to2 := replace(p_to2, chr(13), '');
  if position(p_to in v) > 0 then return; end if;              -- already done
  if position(p_from in v) = 0 then raise exception 'SQL 71: part not found in %: %', p_function, p_from; end if;
  v := replace(v, p_from, p_to);
  if p_from2 is not null then                                  -- two parts that only work together
    if position(p_from2 in v) = 0 then raise exception 'SQL 71: part not found in %: %', p_function, p_from2; end if;
    v := replace(v, p_from2, p_to2);
  end if;
  execute v;
end;
$$;

-- 1. Tables ----------------------------------------------------------------------------------------------------------
alter table public.riders
  add column if not exists vehicle text not null default 'motorbike' check (vehicle in ('motorbike', 'bicycle')),
  add column if not exists suspend_reason text,
  add column if not exists left_at timestamptz,
  add column if not exists still_lat double precision,
  add column if not exists still_lng double precision,
  add column if not exists still_since timestamptz;
alter table public.rider_applications
  add column if not exists vehicle text not null default 'motorbike' check (vehicle in ('motorbike', 'bicycle'));
alter table public.delivery_offers
  add column if not exists rider_share numeric,
  add column if not exists counts boolean not null default true;   -- false: missed without internet, not in the acceptance rate

create table if not exists public.rider_vehicle_requests (
  id uuid primary key default gen_random_uuid(),
  rider_id uuid not null references public.riders(user_id) on delete cascade,
  kind text not null check (kind in ('bicycle', 'own_motorbike', 'smileyobu_motorbike')),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'cancelled')),
  colour text, model text, plate text, photo_path text,
  insurance_expiry date, insurance_photo_path text, road_licence_expiry date,
  licence_number text, licence_expiry date, licence_photo_path text,
  checks_confirmed boolean not null default false,
  note text, created_at timestamptz not null default now(), decided_at timestamptz, decided_by uuid
);
alter table public.rider_vehicle_requests enable row level security;   -- no policies: only through the functions below
revoke all on table public.rider_vehicle_requests from public, anon, authenticated;
create unique index if not exists rider_vehicle_one_pending on public.rider_vehicle_requests(rider_id) where status = 'pending';

insert into public.app_settings (key, value)
values ('offer_rules', '{"near_km": 1, "bicycle_pickup_km": 2, "bicycle_trip_km": 3}'::jsonb)
on conflict (key) do nothing;
create or replace function public.spectrum_offer_rule(p_key text, p_else numeric)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce((select (a.value->>p_key)::numeric from public.app_settings a where a.key = 'offer_rules'), p_else);
$$;

-- 2. The share belongs to the delivery -------------------------------------------------------------------------------
-- Before, a change of the rider's share would also have changed the earnings of old deliveries.
create or replace function public.spectrum_offer_keep_share()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  new.rider_share := coalesce((select r.rider_share from public.riders r where r.user_id = new.rider_id), 0.30);
  return new;
end;
$$;
drop trigger if exists delivery_offers_share on public.delivery_offers;
create trigger delivery_offers_share before insert on public.delivery_offers
  for each row execute function public.spectrum_offer_keep_share();
update public.delivery_offers o set rider_share = r.rider_share
  from public.riders r where r.user_id = o.rider_id and o.rider_share is null;

create or replace function public.spectrum_offer_share(p_offer uuid, p_fee numeric)
returns numeric language sql stable security definer set search_path = '' as $$
  select round(coalesce(p_fee, 0) * coalesce((select coalesce(o.rider_share, r.rider_share) from public.delivery_offers o
                                               join public.riders r on r.user_id = o.rider_id where o.id = p_offer), 0.30), 2);
$$;

select pg_temp.patch('public.dispatch_statistics(date, date)', 'spectrum_rider_share(r.user_id, ', 'spectrum_offer_share(o.id, ');
select pg_temp.patch('public.rider_statistics_lists()', 'spectrum_rider_share(v_uid, ', 'spectrum_offer_share(o.id, ');
select pg_temp.patch('public.spectrum_booking_json(public.deliveries)', 'spectrum_rider_share(o.rider_id, ', 'spectrum_offer_share(o.id, ');
select pg_temp.patch('public.spectrum_push_offer()', 'spectrum_rider_share(new.rider_id, ', 'spectrum_offer_share(new.id, ');
select pg_temp.patch('public.spectrum_rider_delivery_json(uuid, uuid)', 'spectrum_rider_share(o.rider_id, ', 'spectrum_offer_share(o.id, ');
select pg_temp.patch('public.spectrum_rider_state(uuid)', 'spectrum_rider_share(o.rider_id, ', 'spectrum_offer_share(o.id, ');
select pg_temp.patch('public.spectrum_stats(timestamptz, timestamptz)', '(select x.rider_id from public.delivery_offers x', '(select x.id, x.rider_id from public.delivery_offers x');
select pg_temp.patch('public.spectrum_stats(timestamptz, timestamptz)', 'spectrum_rider_share(o.rider_id, ', 'spectrum_offer_share(o.id, ');
select pg_temp.patch('public.spectrum_rider_money(uuid)', 'select d.*, o.rider_id', 'select d.*, o.rider_id, o.id as offer_id');
select pg_temp.patch('public.spectrum_rider_money(uuid)', 'spectrum_rider_share(p_rider, ', 'spectrum_offer_share(x.offer_id, ');

-- The notification of an offer also says both distances.
select pg_temp.patch('public.spectrum_push_offer()',
  E'|| '' · answer within 2 minutes''',
  E'|| coalesce('' · '' || to_char(new.distance_km, ''FM990.0'') || '' km to the pickup'', '''')\n'
  || E'        || coalesce('' · '' || to_char((select sum(t.estimated_km) from public.deliveries t where t.id = d.id or t.trip_id = d.trip_id), ''FM990.0'') || '' km from pickup to drop-off'', '''')\n'
  || E'        || '' · answer within 2 minutes''');

-- 3. Acceptance score ------------------------------------------------------------------------------------------------
-- Everybody starts with 8 of 10, so one lucky request does not beat many good ones and a new rider has a fair chance.
create or replace function public.spectrum_rider_score(p_rider uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select round((count(*) filter (where o.status in ('accepted', 'completed', 'released')) + 8)::numeric / (count(*) + 10), 4)
    from public.delivery_offers o
   where o.rider_id = p_rider and o.offered_at > now() - interval '30 days' and coalesce(o.trip_stop, 1) = 1 and o.counts
     and o.status in ('accepted', 'completed', 'released', 'rejected', 'expired');
$$;
select pg_temp.patch('public.spectrum_rider_state(uuid)',
  E'interval ''30 days'' and coalesce(o.trip_stop, 1) = 1;', E'interval ''30 days'' and coalesce(o.trip_stop, 1) = 1 and o.counts;');
select pg_temp.patch('public.rider_overview()',
  E'count(*) filter (where o.status in (''accepted'', ''completed'', ''released'', ''rejected'', ''expired''))',
  E'count(*) filter (where o.counts and o.status in (''accepted'', ''completed'', ''released'', ''rejected'', ''expired''))');

-- 4. Who gets the next offer -----------------------------------------------------------------------------------------
select pg_temp.patch('public.spectrum_dispatch_tick()',
$a$     set status = 'expired', decided_at = now()
   where status = 'pending'$a$,
$b$     set status = 'expired', decided_at = now(),
         -- The phone had no contact with the server while the offer was open: not the rider's fault.
         counts = coalesce((select r1.last_seen_at >= delivery_offers.offered_at + interval '10 seconds'
                              from public.riders r1 where r1.user_id = delivery_offers.rider_id), false)
   where status = 'pending'$b$);
select pg_temp.patch('public.spectrum_dispatch_tick()',
$a$    select q.user_id, q.km
      into r
      from (
        select rd.user_id,$a$,
$b$    select z.user_id, z.km, z.vehicle
      into r
      from (
      select q.*, min(q.km) over () as nearest
      from (
        select rd.user_id, rd.vehicle,$b$,
$a$     where q.km is null or q.km * 2.7 <= 30
     order by q.km nulls last
     limit 1;$a$,
$b$     where (q.km is null or q.km * 2.7 <= 30)
       -- Bicycle: only short ways, one drop-off, small and medium parcels.
       and (q.vehicle <> 'bicycle' or (d.trip_id is null and d.parcel_size in ('Small', 'Medium')
            and q.km * 1.35 <= public.spectrum_offer_rule('bicycle_pickup_km', 2)
            and d.estimated_km <= public.spectrum_offer_rule('bicycle_trip_km', 3)))
      ) z
     -- Riders up to 1 km further away than the nearest one count as equally near: the best acceptance score first.
     order by (z.km * 1.35 <= z.nearest * 1.35 + public.spectrum_offer_rule('near_km', 1)) desc nulls last,
              case when z.km * 1.35 <= z.nearest * 1.35 + public.spectrum_offer_rule('near_km', 1)
                   then public.spectrum_rider_score(z.user_id) end desc nulls last,
              z.km nulls last
     limit 1;$b$);
select pg_temp.patch('public.spectrum_dispatch_tick()',
  'round((r.km * 2.7)::numeric, 1)', E'round((r.km * case when r.vehicle = ''bicycle'' then 5.4 else 2.7 end)::numeric, 1)');

-- 5. Bicycles: application, going online, fleet ----------------------------------------------------------------------
select pg_temp.patch('public.save_rider_application(jsonb)',
  E'own_motorbike = coalesce((p->>''own_motorbike'')::boolean, false),',
  E'vehicle = case when p->>''vehicle'' = ''bicycle'' then ''bicycle'' else ''motorbike'' end,\n    own_motorbike = coalesce((p->>''own_motorbike'')::boolean, false) and p->>''vehicle'' is distinct from ''bicycle'',');
select pg_temp.patch('public.submit_rider_application()',
  'if a.licence_number is null or a.licence_expiry is null or a.licence_photo_path is null then',
  E'if a.vehicle <> ''bicycle'' and (a.licence_number is null or a.licence_expiry is null or a.licence_photo_path is null) then');
select pg_temp.patch('public.submit_rider_application()',
  'if a.licence_expiry is not null and a.licence_expiry < current_date then',
  E'if a.vehicle <> ''bicycle'' and a.licence_expiry is not null and a.licence_expiry < current_date then');
select pg_temp.patch('public.submit_rider_application()',
  'if not a.licence_valid_confirmed then',
  E'if a.vehicle = ''bicycle'' and (a.bike_photo_path is null or a.bike_colour is null) then v_missing := v_missing || ''colour and photo of the bicycle''::text; end if;\n'
  || E'  if a.vehicle = ''bicycle'' and not a.bike_checks_confirmed then v_missing := v_missing || ''confirmation that the bicycle is safe''::text; end if;\n'
  || E'  if a.vehicle <> ''bicycle'' and not a.licence_valid_confirmed then');

select pg_temp.patch('public.admin_review_application(uuid, text, text, uuid, text)',
  'suspended_at = null;', 'suspended_at = null, suspend_reason = null, left_at = null;');
select pg_temp.patch('public.admin_review_application(uuid, text, text, uuid, text)',
$a$  if v_bike is not null then
    perform$a$,
$b$  if a.vehicle = 'bicycle' then
    v_bike := null;
    perform public.spectrum_set_bicycle(a.user_id, a.bike_colour);
  else
    update public.riders set vehicle = 'motorbike' where user_id = a.user_id;
  end if;
  if v_bike is not null then
    perform$b$);
select pg_temp.patch('public.admin_review_application(uuid, text, text, uuid, text)',
  'case when v_bike is null then', E'case when a.vehicle = ''bicycle'' then ''Approved with a bicycle'' when v_bike is null then');

-- The rider uses his own bicycle from now on (85%, like an own motorbike).
create or replace function public.spectrum_set_bicycle(p_rider uuid, p_colour text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.motorbikes m set active = false, updated_at = now()
    from public.riders r where r.user_id = p_rider and m.id = r.motorbike_id and m.owned_by_rider;
  update public.riders set vehicle = 'bicycle', motorbike_id = null, own_motorbike = false, rider_share = 0.85,
         vehicle_plate = null, vehicle_model = 'Bicycle', vehicle_colour = nullif(btrim(p_colour), '')
   where user_id = p_rider;
end;
$$;

select pg_temp.patch('public.rider_set_online(boolean, double precision, double precision)',
  'if v_r.licence_expiry is not null and', E'if v_r.vehicle <> ''bicycle'' and v_r.licence_expiry is not null and');
select pg_temp.patch('public.rider_set_online(boolean, double precision, double precision)',
  'if v_r.bike_plate is null then', E'if v_r.vehicle <> ''bicycle'' and v_r.bike_plate is null then');
select pg_temp.patch('public.fleet_list()',
  'where r.approved_at is not null and r.suspended_at is null)', E'where r.approved_at is not null and r.suspended_at is null and r.vehicle = ''motorbike'')');
select pg_temp.patch('public.admin_assign_motorbike(uuid, uuid)',
$a$  if not found then raise exception 'Motorbike not found'; end if;$a$,
$b$  if not found then raise exception 'Motorbike not found'; end if;
  if exists (select 1 from public.riders r where r.user_id = p_rider and r.vehicle = 'bicycle') then
    raise exception 'This rider uses a bicycle. The rider must first ask for a change of vehicle in Profile';
  end if;$b$);

-- The website form: "Yes, my own bicycle".
select pg_temp.patch('public.public_rider_interest(jsonb)', '(''own'', ''access'', ''need'')', '(''own'', ''access'', ''need'', ''bicycle'')');

-- 6. Change of vehicle -----------------------------------------------------------------------------------------------
create or replace function public.spectrum_vehicle_kind(r public.riders)
returns text language sql immutable set search_path = '' as $$
  select case when r.vehicle = 'bicycle' then 'bicycle' when r.own_motorbike then 'own_motorbike' else 'smileyobu_motorbike' end;
$$;

create or replace function public.rider_vehicle()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := public.spectrum_require_rider();
begin
  return (select jsonb_build_object('kind', public.spectrum_vehicle_kind(r), 'plate', r.vehicle_plate, 'colour', r.vehicle_colour,
      'model', r.vehicle_model, 'share', r.rider_share,
      'needs_licence', r.licence_expiry is null or r.licence_expiry < current_date,
      'request', (select to_jsonb(q) from public.rider_vehicle_requests q where q.rider_id = v_uid order by q.created_at desc limit 1))
    from public.riders r where r.user_id = v_uid);
end;
$$;

create or replace function public.rider_request_vehicle(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  r public.riders;
  v_kind text := p->>'kind';
  v_missing text[] := '{}';
  v_licence date := nullif(p->>'licence_expiry', '')::date;
  v_insurance date := nullif(p->>'insurance_expiry', '')::date;
begin
  select * into r from public.riders where user_id = v_uid;
  if v_kind is null or v_kind not in ('bicycle', 'own_motorbike', 'smileyobu_motorbike') then raise exception 'Please choose the new vehicle'; end if;
  if v_kind = public.spectrum_vehicle_kind(r) then raise exception 'You already use this vehicle'; end if;
  if exists (select 1 from public.rider_vehicle_requests q where q.rider_id = v_uid and q.status = 'pending') then
    raise exception 'Your last request is still being checked';
  end if;
  if v_kind <> 'smileyobu_motorbike' then
    if coalesce(btrim(p->>'colour'), '') = '' then v_missing := v_missing || 'colour'::text; end if;
    if coalesce(p->>'photo_path', '') = '' then v_missing := v_missing || 'photo of the vehicle'::text; end if;
    if coalesce((p->>'checks_confirmed')::boolean, false) is not true then v_missing := v_missing || 'confirmation that the vehicle is safe'::text; end if;
  end if;
  if v_kind = 'own_motorbike' then
    if coalesce(btrim(p->>'plate'), '') = '' then v_missing := v_missing || 'number plate'::text; end if;
    if coalesce(btrim(p->>'model'), '') = '' then v_missing := v_missing || 'make and model'::text; end if;
    if v_insurance is null or coalesce(p->>'insurance_photo_path', '') = '' then v_missing := v_missing || 'insurance'::text; end if;
  end if;
  if v_kind <> 'bicycle' and (r.licence_expiry is null or r.licence_expiry < current_date)
     and (coalesce(btrim(p->>'licence_number'), '') = '' or v_licence is null or coalesce(p->>'licence_photo_path', '') = '') then
    v_missing := v_missing || 'driving licence'::text;
  end if;
  if array_length(v_missing, 1) > 0 then raise exception 'Still missing: %', array_to_string(v_missing, ', '); end if;
  if v_kind = 'own_motorbike' and v_insurance < current_date then raise exception 'The motorbike insurance has expired'; end if;
  if v_kind <> 'bicycle' and v_licence < current_date then raise exception 'Your driving licence has expired'; end if;

  insert into public.rider_vehicle_requests (rider_id, kind, colour, model, plate, photo_path, insurance_expiry, insurance_photo_path,
      road_licence_expiry, licence_number, licence_expiry, licence_photo_path, checks_confirmed)
  values (v_uid, v_kind, nullif(btrim(p->>'colour'), ''), nullif(btrim(p->>'model'), ''), nullif(upper(btrim(p->>'plate')), ''),
      nullif(p->>'photo_path', ''), v_insurance, nullif(p->>'insurance_photo_path', ''), nullif(p->>'road_licence_expiry', '')::date,
      nullif(btrim(p->>'licence_number'), ''), v_licence, nullif(p->>'licence_photo_path', ''), coalesce((p->>'checks_confirmed')::boolean, false));
  perform public.spectrum_tell_staff('vehicle_request', 'A rider wants to change the vehicle',
    format('%s asks for: %s.', coalesce(nullif(btrim(r.display_name), ''), 'A rider'),
      case v_kind when 'bicycle' then 'own bicycle' when 'own_motorbike' then 'own motorbike' else 'SmileYobu motorbike' end));
  return public.rider_vehicle();
end;
$$;

create or replace function public.rider_cancel_vehicle_request()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := public.spectrum_require_rider();
begin
  update public.rider_vehicle_requests set status = 'cancelled', decided_at = now() where rider_id = v_uid and status = 'pending';
  return public.rider_vehicle();
end;
$$;

create or replace function public.dispatch_vehicle_requests()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return coalesce((select jsonb_agg(x.j) from (
    select to_jsonb(q) || jsonb_build_object('name', coalesce(nullif(btrim(r.display_name), ''), p.full_name), 'phone', p.phone,
             'now_kind', public.spectrum_vehicle_kind(r), 'now_plate', r.vehicle_plate) as j
      from public.rider_vehicle_requests q
      join public.riders r on r.user_id = q.rider_id
      join public.profiles p on p.id = q.rider_id
     where q.status <> 'cancelled'
     order by (q.status = 'pending') desc, q.created_at desc limit 50) x), '[]'::jsonb);
end;
$$;

-- Something the rider works on now (an accepted delivery).
create or replace function public.spectrum_rider_busy(p_rider uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.delivery_offers o where o.rider_id = p_rider and o.status = 'accepted');
$$;
-- Offline, and an open offer goes to the next rider at once (it does not count for the acceptance rate).
create or replace function public.spectrum_rider_off(p_rider uuid, p_why text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.delivery_offers set status = 'rejected', decided_at = now(), rejection_reason = p_why, counts = false
   where rider_id = p_rider and status = 'pending';
  update public.riders set is_online = false, online_since = null where user_id = p_rider;
end;
$$;

create or replace function public.admin_decide_vehicle(p_request uuid, p_approve boolean, p_note text, p_motorbike uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  q public.rider_vehicle_requests;
  r public.riders;
  m public.motorbikes;
  v_bike uuid;
begin
  select * into q from public.rider_vehicle_requests where id = p_request for update;
  if not found or q.status <> 'pending' then raise exception 'This request is already closed'; end if;
  if not coalesce(p_approve, false) then
    if coalesce(btrim(p_note), '') = '' then raise exception 'Please write a short note for the rider'; end if;
    update public.rider_vehicle_requests set status = 'rejected', note = left(btrim(p_note), 500), decided_at = now(), decided_by = v_uid where id = q.id;
    perform public.spectrum_push(q.rider_id, 'Your change of vehicle', 'Your request was not accepted. Tap to see why.', jsonb_build_object('kind', 'vehicle'));
    return jsonb_build_object('ok', true, 'message', 'Request rejected');
  end if;
  select * into r from public.riders where user_id = q.rider_id for update;
  if r.left_at is not null or r.suspended_at is not null then raise exception 'This rider is suspended or has stopped'; end if;
  if public.spectrum_rider_busy(q.rider_id) then
    raise exception 'The rider has a delivery now. Please approve when it is finished';
  end if;

  if q.kind = 'bicycle' then
    perform public.spectrum_set_bicycle(q.rider_id, q.colour);
  else
    if q.kind = 'own_motorbike' then
      select * into m from public.motorbikes where plate = q.plate;
      if found and (not m.owned_by_rider or exists (select 1 from public.riders o where o.motorbike_id = m.id and o.user_id <> q.rider_id)) then
        raise exception 'The number plate % already belongs to another motorbike in Fleet', q.plate;
      end if;
      insert into public.motorbikes (plate, model, colour, photo_path, insurance_expiry, road_licence_expiry, owned_by_rider)
      values (q.plate, q.model, q.colour, q.photo_path, q.insurance_expiry, q.road_licence_expiry, true)
      on conflict (plate) do update set model = excluded.model, colour = excluded.colour, photo_path = excluded.photo_path,
        insurance_expiry = excluded.insurance_expiry, road_licence_expiry = excluded.road_licence_expiry, active = true, updated_at = now()
      returning id into v_bike;
    else
      if p_motorbike is null then raise exception 'Please choose a SmileYobu motorbike for this rider'; end if;
      select * into m from public.motorbikes where id = p_motorbike;
      if not found or not m.active or m.owned_by_rider or exists (select 1 from public.riders o where o.motorbike_id = m.id) then
        raise exception 'This motorbike is not free';
      end if;
      v_bike := p_motorbike;
    end if;
    -- The old own motorbike is no longer in use.
    update public.motorbikes x set active = false, updated_at = now() where x.id = r.motorbike_id and x.owned_by_rider and x.id <> v_bike;
    update public.riders set vehicle = 'motorbike', motorbike_id = null, licence_expiry = coalesce(q.licence_expiry, licence_expiry)
     where user_id = q.rider_id;
    perform public.admin_assign_motorbike(v_bike, q.rider_id);
  end if;
  perform public.spectrum_rider_off(q.rider_id, 'Change of vehicle');   -- goes online again with the new vehicle
  update public.rider_vehicle_requests set status = 'approved', note = nullif(btrim(p_note), ''), decided_at = now(), decided_by = v_uid where id = q.id;
  perform public.spectrum_push(q.rider_id, 'Your change of vehicle', 'Your request was approved. Go online again to receive offers.', jsonb_build_object('kind', 'vehicle'));
  return jsonb_build_object('ok', true, 'message', 'Vehicle changed');
end;
$$;

-- 7. Suspend, remove, bring back -------------------------------------------------------------------------------------
create or replace function public.admin_suspend_rider(p_rider uuid, p_suspend boolean, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  r public.riders;
begin
  select * into r from public.riders where user_id = p_rider for update;
  if not found or r.approved_at is null then raise exception 'Rider not found'; end if;
  if p_suspend then
    if coalesce(btrim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
    if public.spectrum_rider_busy(p_rider) then
      raise exception 'This rider still has a delivery. Wait until it is finished, or take it back before the pickup';
    end if;
    perform public.spectrum_rider_off(p_rider, 'Suspended');
    update public.riders set suspended_at = coalesce(suspended_at, now()), suspend_reason = left(btrim(p_reason), 300) where user_id = p_rider;
    perform public.spectrum_push(p_rider, 'Your rider account', 'Your rider account is suspended. Please contact SmileYobu.', jsonb_build_object('kind', 'rider_account'));
    return jsonb_build_object('ok', true, 'message', 'Rider suspended. No more offers');
  end if;
  insert into public.user_roles (user_id, role, granted_at) values (p_rider, 'rider', now()) on conflict do nothing;
  update public.riders set suspended_at = null, suspend_reason = null, left_at = null where user_id = p_rider;
  -- Bringing back a removed rider also switches the own motorbike on again.
  update public.motorbikes m set active = true, updated_at = now() where m.id = r.motorbike_id and m.owned_by_rider and r.left_at is not null;
  perform public.spectrum_push(p_rider, 'Your rider account', 'Your rider account is active again. You can go online.', jsonb_build_object('kind', 'rider_account'));
  return jsonb_build_object('ok', true, 'message', case when r.vehicle = 'motorbike' and r.motorbike_id is null
    then 'Active again. Give this rider a motorbike in Fleet' else 'Rider is active again' end);
end;
$$;

create or replace function public.admin_remove_rider(p_rider uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_admin();
  r public.riders;
  v_money jsonb;
begin
  select * into r from public.riders where user_id = p_rider for update;
  if not found or r.approved_at is null then raise exception 'Rider not found'; end if;
  if r.left_at is not null then raise exception 'This rider was already removed'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'Please give a reason'; end if;
  if public.spectrum_rider_busy(p_rider) then raise exception 'This rider still has a delivery. Finish it first'; end if;
  v_money := public.spectrum_rider_money(p_rider);
  if (v_money->>'cash_to_hand_in')::numeric > 0 then
    raise exception 'The rider still has to hand in D% in cash. Record it in Money first', v_money->>'cash_to_hand_in';
  end if;
  if (v_money->>'owed')::numeric > 0 then
    raise exception 'SmileYobu still owes this rider D%. Pay it in Money first', v_money->>'owed';
  end if;
  perform public.spectrum_rider_off(p_rider, 'Removed');
  update public.rider_vehicle_requests set status = 'cancelled', decided_at = now() where rider_id = p_rider and status = 'pending';
  update public.motorbikes m set active = false, updated_at = now() where m.id = r.motorbike_id and m.owned_by_rider;
  update public.riders set suspended_at = coalesce(suspended_at, now()), suspend_reason = left(btrim(p_reason), 300), left_at = now(),
         motorbike_id = case when r.own_motorbike then motorbike_id end,
         vehicle_plate = case when r.own_motorbike then vehicle_plate end, vehicle_model = case when r.motorbike_id is null or r.own_motorbike then vehicle_model end,
         vehicle_colour = case when r.motorbike_id is null or r.own_motorbike then vehicle_colour end
   where user_id = p_rider;
  delete from public.user_roles where user_id = p_rider and role = 'rider';
  perform public.spectrum_push(p_rider, 'Your rider account', 'Your work as a rider for SmileYobu has ended. You can still use the app as a customer.', jsonb_build_object('kind', 'rider_account'));
  return jsonb_build_object('ok', true, 'message', 'Rider removed. The documents are kept for 12 months');
end;
$$;

create or replace function public.dispatch_former_riders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return coalesce((select jsonb_agg(jsonb_build_object('user_id', r.user_id, 'name', coalesce(nullif(btrim(r.display_name), ''), p.full_name),
      'phone', p.phone, 'reason', r.suspend_reason, 'left_at', r.left_at, 'keep_until', r.left_at + interval '12 months') order by r.left_at desc)
    from public.riders r join public.profiles p on p.id = r.user_id where r.left_at is not null), '[]'::jsonb);
end;
$$;
select pg_temp.patch('public.staff_money()', 'where r.approved_at is not null)', 'where r.approved_at is not null and r.left_at is null)');

-- 8. Live map --------------------------------------------------------------------------------------------------------
-- Since when the rider has been at the same place (within 60 m).
create or replace function public.spectrum_rider_still()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.last_lat is not null and (new.still_lat is null or new.still_since is null
       or public.spectrum_km(new.last_lat, new.last_lng, new.still_lat, new.still_lng) > 0.06) then
    new.still_lat := new.last_lat; new.still_lng := new.last_lng; new.still_since := now();
  end if;
  return new;
exception when others then
  return new;      -- never stops the position
end;
$$;
drop trigger if exists riders_still on public.riders;
create trigger riders_still before update of last_lat, last_lng on public.riders for each row execute function public.spectrum_rider_still();

create or replace function public.dispatch_live_map()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'user_id', r.user_id, 'name', coalesce(nullif(btrim(r.display_name), ''), p.full_name), 'phone', p.phone, 'vehicle', r.vehicle,
      'plate', r.vehicle_plate, 'online', r.is_online, 'lat', r.last_lat, 'lng', r.last_lng,
      'seconds_since_seen', floor(extract(epoch from (now() - r.last_seen_at)))::int,
      'still_minutes', case when a.id is not null then floor(extract(epoch from (now() - greatest(r.still_since, a.decided_at))) / 60)::int end,
      'delivery', case when a.id is not null then (select jsonb_build_object(
          'id', d.id, 'reference', d.reference, 'status', d.status, 'returning', d.return_started_at is not null,
          'sender_name', d.sender_name, 'sender_phone', d.sender_phones[1], 'recipient_name', d.recipient_name, 'recipient_phone', d.recipient_phones[1],
          'pickup_label', d.pickup_label, 'pickup_lat', d.pickup_lat, 'pickup_lng', d.pickup_lng,
          'drop_label', d.destination_label, 'drop_lat', d.destination_lat, 'drop_lng', d.destination_lng,
          'arrived_pickup', d.arrived_pickup_at is not null, 'arrived_drop', d.arrived_drop_at is not null,
          'accepted_at', a.decided_at, 'collected_at', d.collected_at,
          'stop', d.trip_stop, 'stops', (select count(*) from public.deliveries t where t.trip_id = d.trip_id),
          'all_stops', (select jsonb_agg(jsonb_build_object('lat', t.destination_lat, 'lng', t.destination_lng, 'stop', t.trip_stop,
                            'done', t.status in ('delivered', 'cancelled', 'returned')) order by t.trip_stop) from public.deliveries t where t.trip_id = d.trip_id))
        from public.deliveries d where d.id = a.delivery_id) end) order by (a.id is null), p.full_name)
    from public.riders r
    join public.profiles p on p.id = r.user_id
    left join lateral (select o.id, o.delivery_id, o.decided_at from public.delivery_offers o join public.deliveries d on d.id = o.delivery_id
                        where o.rider_id = r.user_id and o.status = 'accepted'
                        order by public.spectrum_work_order(d), coalesce(d.trip_stop, 1), o.decided_at desc limit 1) a on true
   where r.approved_at is not null and r.left_at is null and (r.is_online or a.id is not null)), '[]'::jsonb);
end;
$$;

select pg_temp.patch('public.dispatch_board()', E'''user_id'', rd.user_id,',
  E'''user_id'', rd.user_id, ''vehicle'', rd.vehicle, ''plate'', rd.vehicle_plate, ''suspend_reason'', rd.suspend_reason, ''score'', public.spectrum_rider_score(rd.user_id),');
select pg_temp.patch('public.dispatch_inbox_counts()', E'''reports'', (select',
  E'''vehicle_requests'', (select count(*) from public.rider_vehicle_requests where status = ''pending''),\n    ''reports'', (select');

-- 9. French and Arabic for the new notifications ---------------------------------------------------------------------
insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('{} km to the pickup', '{} km jusqu''à la collecte', '{} كم إلى مكان الاستلام', '^(.+?) km to the pickup$'),
  ('{} km from pickup to drop-off', '{} km de la collecte à la livraison', '{} كم من الاستلام إلى التسليم', '^(.+?) km from pickup to drop-off$'),
  ('Your change of vehicle', 'Votre changement de véhicule', 'تغيير مركبتك', null),
  ('Your request was approved.', 'Votre demande est approuvée.', 'تمت الموافقة على طلبك.', null),
  ('Go online again to receive offers.', 'Remettez-vous en ligne pour recevoir des offres.', 'اتصل من جديد لتلقي العروض.', null),
  ('Your request was not accepted.', 'Votre demande n''a pas été acceptée.', 'لم يُقبل طلبك.', null),
  ('Tap to see why.', 'Touchez pour voir pourquoi.', 'اضغط لمعرفة السبب.', null),
  ('Your rider account', 'Votre compte livreur', 'حسابك كسائق', null),
  ('Your rider account is suspended.', 'Votre compte livreur est suspendu.', 'تم إيقاف حسابك كسائق مؤقتًا.', null),
  ('Please contact SmileYobu.', 'Contactez SmileYobu.', 'يرجى التواصل مع SmileYobu.', null),
  ('Your rider account is active again.', 'Votre compte livreur est de nouveau actif.', 'حسابك كسائق نشط من جديد.', null),
  ('You can go online.', 'Vous pouvez vous mettre en ligne.', 'يمكنك الاتصال الآن.', null),
  ('Your work as a rider for SmileYobu has ended.', 'Votre travail de livreur pour SmileYobu est terminé.', 'انتهى عملك كسائق لدى SmileYobu.', null),
  ('You can still use the app as a customer.', 'Vous pouvez toujours utiliser l''application comme client.', 'لا يزال بإمكانك استخدام التطبيق كعميل.', null)
on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;

-- 10. Who may call what ----------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['spectrum_offer_rule(text, numeric)', 'spectrum_offer_keep_share()', 'spectrum_offer_share(uuid, numeric)',
      'spectrum_rider_score(uuid)', 'spectrum_set_bicycle(uuid, text)', 'spectrum_vehicle_kind(public.riders)', 'spectrum_rider_busy(uuid)',
      'spectrum_rider_off(uuid, text)', 'spectrum_rider_still()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  foreach f in array array['rider_vehicle()', 'rider_request_vehicle(jsonb)', 'rider_cancel_vehicle_request()', 'dispatch_vehicle_requests()',
      'admin_decide_vehicle(uuid, boolean, text, uuid)', 'admin_suspend_rider(uuid, boolean, text)', 'admin_remove_rider(uuid, text)',
      'dispatch_former_riders()', 'dispatch_live_map()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

commit;

notify pgrst, 'reload schema';

-- Check: expect 3 x OK.
select 'Offers: nearest group, score, bicycles' as "check", case when pg_get_functiondef('public.spectrum_dispatch_tick()'::regprocedure) like '%spectrum_rider_score%'
  and pg_get_functiondef('public.spectrum_dispatch_tick()'::regprocedure) like '%bicycle_trip_km%' then 'OK' else 'PROBLEM' end as result
union all select 'Shares kept with every delivery', case when not exists (select 1 from public.delivery_offers where rider_share is null)
  and pg_get_functiondef('public.spectrum_rider_money(uuid)'::regprocedure) like '%spectrum_offer_share%' then 'OK' else 'PROBLEM' end
union all select 'Vehicles, suspend, remove, live map', case when (select count(*) from pg_proc where pronamespace = 'public'::regnamespace and proname in
  ('admin_decide_vehicle', 'admin_suspend_rider', 'admin_remove_rider', 'dispatch_live_map', 'rider_request_vehicle')) = 5 then 'OK' else 'PROBLEM' end;
