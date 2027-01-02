-- SmileYobu SQL 79 (1 Jan 2027). Needs SQL 78. Safe to run again.
-- Ordering food from restaurants. Hidden: only SmileYobu's team and the restaurants see it until Dispatch switches it on.
begin;

-- ---------- 1. Tables ----------
create table if not exists public.restaurants (
  id uuid primary key default gen_random_uuid(),
  name text not null, area text not null default '', phone text,
  lat double precision, lng double precision, landmarks text,
  photo_path text,
  opens time not null default '13:00', closes time not null default '22:00',
  cook_minutes integer not null default 30 check (cook_minutes between 5 and 180),
  commission numeric not null default 0.05 check (commission between 0 and 0.5),
  active boolean not null default true,
  paused boolean not null default false,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now());

create table if not exists public.restaurant_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  category text not null, name text not null,
  price_gmd integer not null check (price_gmd between 1 and 20000),
  photo_path text, available boolean not null default true, sort integer not null default 0,
  deleted boolean not null default false);
create index if not exists restaurant_items_place on public.restaurant_items (restaurant_id, sort);

create table if not exists public.restaurant_staff (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  added_at timestamptz not null default now(), primary key (restaurant_id, user_id));
create index if not exists restaurant_staff_user on public.restaurant_staff (user_id);

create table if not exists public.food_orders (
  delivery_id uuid primary key references public.deliveries(id) on delete cascade,
  restaurant_id uuid not null references public.restaurants(id),
  items jsonb not null, food_gmd numeric not null, commission numeric not null,
  created_at timestamptz not null default now(), paid_at timestamptz,
  accepted_at timestamptz, minutes integer, ready_at timestamptz,
  rejected_at timestamptz, reason text, decided_by uuid,
  reminded integer not null default 0);
create index if not exists food_orders_place on public.food_orders (restaurant_id, created_at desc);
create index if not exists food_orders_waiting on public.food_orders (paid_at) where accepted_at is null and rejected_at is null;

create table if not exists public.restaurant_payouts (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id),
  amount_gmd numeric not null check (amount_gmd > 0), method text, reference text,
  paid_by uuid, paid_at timestamptz not null default now());

alter table public.deliveries add column if not exists food_gmd numeric;
alter table public.restaurants enable row level security;
alter table public.restaurant_items enable row level security;
alter table public.restaurant_staff enable row level security;
alter table public.food_orders enable row level security;
alter table public.restaurant_payouts enable row level security;
revoke all on public.restaurants, public.restaurant_items, public.restaurant_staff, public.food_orders, public.restaurant_payouts from public, anon, authenticated;

-- Pictures of food: everybody may see them, only SmileYobu's team may add them.
insert into storage.buckets (id, name, public) values ('food-photos', 'food-photos', true) on conflict (id) do nothing;
drop policy if exists "food photos: team adds" on storage.objects;
create policy "food photos: team adds" on storage.objects for insert to authenticated with check (bucket_id = 'food-photos'
  and exists (select 1 from public.user_roles r where r.user_id = auth.uid() and r.role in ('dispatcher', 'admin')));

-- ---------- 2. Rules ----------
insert into public.app_settings (key, value) values
  ('food', '{"everyone": false, "near_km": 2, "near_gmd": 80, "mid_km": 4, "mid_gmd": 100, "extra_km_gmd": 20, "max_km": 15}'::jsonb)
  on conflict (key) do nothing;

-- Delivery price for food: D80 up to 2 km, D100 up to 4 km, then D20 for every extra kilometre.
create or replace function public.spectrum_food_price(p_km numeric)
returns numeric language sql stable security definer set search_path = '' as $$
  select case when p_km <= (v->>'near_km')::numeric then (v->>'near_gmd')::numeric
              when p_km <= (v->>'mid_km')::numeric then (v->>'mid_gmd')::numeric
              else (v->>'mid_gmd')::numeric + ceil(p_km - (v->>'mid_km')::numeric) * (v->>'extra_km_gmd')::numeric end
    from (select value as v from public.app_settings where key = 'food') s;
$$;

create or replace function public.spectrum_restaurant_open(r public.restaurants, p_at timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select r.active and not r.paused and r.lat is not null and public.spectrum_is_open(p_at)
     and case when r.opens = r.closes then true
              when r.opens < r.closes then t.t >= r.opens and t.t < r.closes
              else t.t >= r.opens or t.t < r.closes end
    from (select (p_at at time zone 'Africa/Banjul')::time as t) t;
$$;

create or replace function public.spectrum_is_team(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.user_roles r where r.user_id = p_user and r.role in ('dispatcher', 'admin'));
$$;

create or replace function public.spectrum_sees_food(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_user is not null and (coalesce((select (value->>'everyone')::boolean from public.app_settings where key = 'food'), false)
    or public.spectrum_is_team(p_user) or exists (select 1 from public.restaurant_staff s where s.user_id = p_user));
$$;

-- The person works for this restaurant, or for SmileYobu.
create or replace function public.spectrum_require_restaurant(p_restaurant uuid)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v uuid := auth.uid();
begin
  if v is null or not (public.spectrum_is_team(v)
      or exists (select 1 from public.restaurant_staff s where s.restaurant_id = p_restaurant and s.user_id = v)) then
    raise exception 'This is only for the restaurant';
  end if;
  return v;
end;
$$;

create or replace function public.spectrum_restaurant_json(r public.restaurants)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'name', r.name, 'area', r.area, 'lat', r.lat, 'lng', r.lng, 'photo', r.photo_path,
    'opens', to_char(r.opens, 'HH24:MI'), 'closes', to_char(r.closes, 'HH24:MI'), 'minutes', r.cook_minutes,
    'paused', r.paused, 'active', r.active, 'open_now', public.spectrum_restaurant_open(r, now()));
$$;

-- ---------- 3. Customer ----------
create or replace function public.food_home()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v uuid := auth.uid();
begin
  return jsonb_build_object(
    'show', public.spectrum_sees_food(v),
    'prices', (select value - 'everyone' from public.app_settings where key = 'food'),
    'mine', (select coalesce(jsonb_agg(public.spectrum_restaurant_json(r) order by r.name), '[]'::jsonb)
               from public.restaurants r join public.restaurant_staff s on s.restaurant_id = r.id where s.user_id = v),
    'restaurants', case when not public.spectrum_sees_food(v) then '[]'::jsonb else
      (select coalesce(jsonb_agg(public.spectrum_restaurant_json(r) order by r.name), '[]'::jsonb)
         from public.restaurants r where r.active and r.lat is not null
          and exists (select 1 from public.restaurant_items i where i.restaurant_id = r.id and not i.deleted)) end);
end;
$$;

create or replace function public.food_menu(p_restaurant uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.spectrum_sees_food(auth.uid()) then raise exception 'Not available yet'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'category', i.category, 'name', i.name, 'price', i.price_gmd,
      'photo', i.photo_path, 'available', i.available) order by i.sort, i.name), '[]'::jsonb)
    from public.restaurant_items i where i.restaurant_id = p_restaurant and not i.deleted);
end;
$$;

-- p: restaurant_id, items [{id, n}], lat, lng, label, landmarks, km, name, phones, total (what the customer saw).
create or replace function public.food_order(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v uuid := auth.uid(); r public.restaurants; v_items jsonb; v_food numeric; v_count int; v_asked int; v_fee numeric;
  v_km numeric := (p->>'km')::numeric; v_lat float8 := (p->>'lat')::float8; v_lng float8 := (p->>'lng')::float8;
  v_line float8; v_id uuid; v_ref text; v_phone text;
begin
  if v is null then raise exception 'Please sign in'; end if;
  if not public.spectrum_sees_food(v) then raise exception 'Not available yet'; end if;
  select * into r from public.restaurants where id = (p->>'restaurant_id')::uuid;
  if not found or not public.spectrum_restaurant_open(r, now()) then raise exception 'The restaurant is closed now.'; end if;
  if coalesce(btrim(p->>'name'), '') = '' or jsonb_typeof(p->'phones') is distinct from 'array' or jsonb_array_length(p->'phones') = 0 then
    raise exception 'Your name and phone number are needed. Please complete your profile.';
  end if;
  if v_lat is null or v_lng is null or not (v_lat between 13.0 and 13.9 and v_lng between -16.9 and -13.7) then
    raise exception 'Please choose your place on the map';
  end if;
  -- Distance and price are checked here; the phone only shows them.
  v_line := public.spectrum_km(r.lat, r.lng, v_lat, v_lng);
  if v_km is null or v_km < v_line * 0.9 - 0.2 or v_km > v_line * 3 + 2 then
    raise exception 'The distance could not be confirmed. Please try again.';
  end if;
  if v_km > (select (value->>'max_km')::numeric from public.app_settings where key = 'food') then
    raise exception 'This place is too far from the restaurant';
  end if;
  v_fee := public.spectrum_food_price(v_km);

  select count(*) into v_asked from jsonb_array_elements(p->'items') x where (x->>'n')::int > 0;
  select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'name', i.name, 'n', x.n, 'price', i.price_gmd) order by i.sort, i.name), '[]'::jsonb),
         sum(i.price_gmd * x.n), count(*)
    into v_items, v_food, v_count
    from (select (e->>'id')::uuid as id, sum((e->>'n')::int)::int as n from jsonb_array_elements(p->'items') e where (e->>'n')::int between 1 and 50 group by 1) x
    join public.restaurant_items i on i.id = x.id and i.restaurant_id = r.id and i.available and not i.deleted;
  if v_count = 0 then raise exception 'Please choose something to eat or drink'; end if;
  if v_count <> v_asked then raise exception 'Something you chose is sold out. Please look at the menu again.'; end if;
  if v_food > 20000 then raise exception 'This order is too big. Please call us.'; end if;
  if (p->>'total')::numeric is distinct from v_food + v_fee then
    raise exception 'The price has changed: it is now D%. Please look again.', (v_food + v_fee)::int;
  end if;
  if (select count(*) from public.deliveries d where d.customer_id = v and d.food_gmd is not null and d.status = 'submitted'
        and public.spectrum_waits_for_payment(d.payment_method_preference, d.payment_status, d.final_paid_gmd)) >= 3 then
    raise exception 'You have orders that are not paid yet. Please pay or cancel them first.';
  end if;

  v_phone := coalesce(nullif(btrim(r.phone), ''), (select value #>> '{}' from public.app_settings where key = 'support_phone'));
  insert into public.deliveries (reference, customer_id, sender_name, recipient_name, sender_phones, recipient_phones,
      pickup_label, pickup_lat, pickup_lng, pickup_landmarks, destination_label, destination_lat, destination_lng, destination_landmarks,
      parcel_size, fragile, no_prohibited_items_confirmed, estimated_km, estimated_fee_gmd, quoted_fee_gmd, tip_gmd,
      payment_timing_preference, payment_method_preference, payment_timing, payer, food_gmd, dispatch_search_from)
    values ('SD-FOOD', v, r.name, btrim(p->>'name'), array[v_phone], array(select jsonb_array_elements_text(p->'phones')),
      r.name || case when r.area <> '' then ', ' || r.area else '' end, r.lat, r.lng, nullif(btrim(r.landmarks), ''),
      coalesce(nullif(btrim(p->>'label'), ''), 'My place'), v_lat, v_lng, nullif(btrim(p->>'landmarks'), ''),
      'Medium', false, true, v_km, v_fee, v_fee, 0,
      'Pay now', 'Mobile Money', 'immediately', 'customer', v_food,
      'infinity')                     -- no rider before the restaurant has said yes
    returning id, reference into v_id, v_ref;
  insert into public.food_orders (delivery_id, restaurant_id, items, food_gmd, commission) values (v_id, r.id, v_items, v_food, r.commission);
  perform public.spectrum_log_event(v_id, 'created', null, 'submitted', jsonb_build_object('source', 'food'));
  return jsonb_build_object('id', v_id, 'reference', v_ref, 'total', v_food + v_fee);
end;
$$;

-- What was ordered and how far it is: for customer, rider, restaurant and Dispatch.
create or replace function public.spectrum_food_json(p_delivery uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('restaurant_id', f.restaurant_id, 'restaurant', r.name, 'items', f.items, 'food_gmd', f.food_gmd,
      'state', case when f.rejected_at is not null then 'rejected' when f.ready_at is not null then 'ready'
                    when f.accepted_at is not null then 'cooking' when f.paid_at is not null then 'waiting' else 'unpaid' end,
      'accepted_at', f.accepted_at, 'minutes', f.minutes, 'ready_by', f.accepted_at + make_interval(mins => f.minutes),
      'ready_at', f.ready_at, 'reason', f.reason)
    from public.food_orders f join public.restaurants r on r.id = f.restaurant_id where f.delivery_id = p_delivery;
$$;

-- ---------- 4. Restaurant ----------
create or replace function public.spectrum_tell_restaurant(p_delivery uuid, p_title text, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
declare s record;
begin
  for s in select rs.user_id from public.restaurant_staff rs join public.food_orders f on f.restaurant_id = rs.restaurant_id where f.delivery_id = p_delivery
           union select r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin')
             and not exists (select 1 from public.restaurant_staff rs join public.food_orders f on f.restaurant_id = rs.restaurant_id where f.delivery_id = p_delivery)
  loop
    perform public.spectrum_push(s.user_id, p_title, p_body, jsonb_build_object('kind', 'food_order', 'delivery_id', p_delivery));
  end loop;
end;
$$;

-- The money has come: the restaurant is asked.
create or replace function public.spectrum_food_paid(p_delivery uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare f public.food_orders;
begin
  update public.food_orders set paid_at = now() where delivery_id = p_delivery and paid_at is null returning * into f;
  if not found then return; end if;
  perform public.spectrum_tell_restaurant(p_delivery, 'New food order',
    format('%s · D%s. Please accept or reject it.', (select string_agg((i->>'n') || ' × ' || (i->>'name'), ', ') from jsonb_array_elements(f.items) i), f.food_gmd::int));
end;
$$;

create or replace function public.restaurant_orders(p_restaurant uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.restaurants; v_day timestamptz := date_trunc('day', now() at time zone 'Africa/Banjul') at time zone 'Africa/Banjul';
begin
  perform public.spectrum_require_restaurant(p_restaurant);
  perform public.spectrum_food_tick();
  select * into r from public.restaurants where id = p_restaurant;
  return public.spectrum_restaurant_json(r) || jsonb_build_object(
    'owed', public.spectrum_restaurant_owed(r.id),
    'today', (select jsonb_build_object('orders', count(*), 'food', coalesce(sum(f.food_gmd), 0), 'yours', coalesce(sum(round(f.food_gmd * (1 - f.commission), 2)), 0))
                from public.food_orders f join public.deliveries d on d.id = f.delivery_id
               where f.restaurant_id = r.id and f.accepted_at >= v_day and d.status <> 'cancelled'),
    'orders', (select coalesce(jsonb_agg(x.j order by x.paid_at desc), '[]'::jsonb) from (
        select f.paid_at, public.spectrum_food_json(d.id) || jsonb_build_object('delivery_id', d.id, 'reference', d.reference,
            'customer', split_part(btrim(d.recipient_name), ' ', 1), 'paid_at', f.paid_at, 'status', d.status, 'search_state', public.spectrum_search_state(d.id),
            'seconds_waiting', floor(extract(epoch from now() - f.paid_at))::int,
            'rider', (select jsonb_build_object('name', coalesce(nullif(btrim(rd.display_name), ''), 'Rider'), 'phone', pr.phone, 'photo', rd.photo_url, 'at_restaurant', d.arrived_pickup_at is not null)
                        from public.delivery_offers o join public.riders rd on rd.user_id = o.rider_id join public.profiles pr on pr.id = o.rider_id
                       where o.delivery_id = d.id and o.status in ('accepted', 'completed') order by o.offered_at desc limit 1)) as j
          from public.food_orders f join public.deliveries d on d.id = f.delivery_id
         where f.restaurant_id = r.id and f.paid_at > now() - interval '2 days' order by f.paid_at desc limit 60) x));
end;
$$;

create or replace function public.restaurant_accept(p_delivery uuid, p_minutes integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.food_orders; d public.deliveries; v uuid;
begin
  select * into f from public.food_orders where delivery_id = p_delivery for update;
  if not found then raise exception 'Order not found'; end if;
  v := public.spectrum_require_restaurant(f.restaurant_id);
  select * into d from public.deliveries where id = p_delivery for update;
  if d.status = 'cancelled' then raise exception 'This order was cancelled'; end if;
  if f.accepted_at is not null then return jsonb_build_object('ok', true, 'message', 'Already accepted'); end if;
  if f.paid_at is null or f.rejected_at is not null then raise exception 'This order is not waiting for an answer'; end if;
  if p_minutes is null or p_minutes not between 5 and 180 then raise exception 'Choose how long it takes'; end if;
  update public.food_orders set accepted_at = now(), minutes = p_minutes, decided_by = v where delivery_id = p_delivery;
  -- The rider is asked so that he comes when the food is nearly ready.
  update public.deliveries set dispatch_search_from = now() + make_interval(mins => greatest(p_minutes - 15, 0)), updated_at = now() where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'restaurant_accepted', d.status, d.status, jsonb_build_object('minutes', p_minutes));
  perform public.spectrum_push(d.customer_id, 'Your food is being cooked',
    format('%s accepted your order. Ready in about %s minutes.', d.sender_name, p_minutes), jsonb_build_object('kind', 'delivery', 'delivery_id', d.id));
  begin perform public.spectrum_dispatch_tick(); exception when others then null; end;
  return jsonb_build_object('ok', true, 'message', 'Accepted');
end;
$$;

-- Not possible: the customer gets everything back (trigger deliveries_refund_on_cancel).
create or replace function public.spectrum_food_reject(p_delivery uuid, p_reason text, p_by uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.food_orders set rejected_at = now(), reason = left(p_reason, 200), decided_by = p_by where delivery_id = p_delivery;
  update public.deliveries set status = 'cancelled', cancelled_at = now(), updated_at = now(),
      cancel_note = 'The restaurant cannot make this order: ' || left(p_reason, 200) where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'restaurant_rejected', 'submitted', 'cancelled', jsonb_build_object('reason', left(p_reason, 200)));
end;
$$;

create or replace function public.restaurant_reject(p_delivery uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.food_orders; v uuid;
begin
  select * into f from public.food_orders where delivery_id = p_delivery for update;
  if not found then raise exception 'Order not found'; end if;
  v := public.spectrum_require_restaurant(f.restaurant_id);
  if f.paid_at is null or f.accepted_at is not null or f.rejected_at is not null then raise exception 'This order is not waiting for an answer'; end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'Please choose a reason'; end if;
  perform public.spectrum_food_reject(p_delivery, btrim(p_reason), v);
  return jsonb_build_object('ok', true, 'message', 'Rejected. The customer gets the money back');
end;
$$;

create or replace function public.restaurant_ready(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.food_orders; d public.deliveries; v_rider uuid;
begin
  select * into f from public.food_orders where delivery_id = p_delivery for update;
  if not found then raise exception 'Order not found'; end if;
  perform public.spectrum_require_restaurant(f.restaurant_id);
  if f.accepted_at is null then raise exception 'Please accept the order first'; end if;
  if f.ready_at is not null then return jsonb_build_object('ok', true, 'message', 'Saved'); end if;
  update public.food_orders set ready_at = now() where delivery_id = p_delivery;
  select * into d from public.deliveries where id = p_delivery for update;
  if d.status = 'submitted' and d.dispatch_search_from > now() then
    update public.deliveries set dispatch_search_from = now(), updated_at = now() where id = p_delivery;
    begin perform public.spectrum_dispatch_tick(); exception when others then null; end;
  end if;
  if d.status in ('assigned', 'heading_to_pickup') then
    select o.rider_id into v_rider from public.delivery_offers o where o.delivery_id = p_delivery and o.status = 'accepted' limit 1;
    if v_rider is not null then
      perform public.spectrum_push(v_rider, 'The food is ready', format('%s · %s is waiting for you.', d.reference, d.sender_name),
        jsonb_build_object('kind', 'rider_delivery', 'delivery_id', d.id));
    end if;
  end if;
  return jsonb_build_object('ok', true, 'message', 'Saved');
end;
$$;

-- Restaurant: no new orders for a while (p_item null), or one dish sold out / back again.
create or replace function public.restaurant_switch(p_restaurant uuid, p_item uuid, p_on boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_require_restaurant(p_restaurant);
  if p_item is null then update public.restaurants set paused = not p_on, updated_at = now() where id = p_restaurant;
  else update public.restaurant_items set available = p_on where id = p_item and restaurant_id = p_restaurant; end if;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.spectrum_restaurant_owed(p_restaurant uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  select coalesce((select sum(round(f.food_gmd * (1 - f.commission), 2)) from public.food_orders f join public.deliveries d on d.id = f.delivery_id
                    where f.restaurant_id = p_restaurant and f.accepted_at is not null and d.status <> 'cancelled'), 0)
       - coalesce((select sum(p.amount_gmd) from public.restaurant_payouts p where p.restaurant_id = p_restaurant), 0);
$$;

-- Every minute: remind the restaurant after 2 and 4 minutes, Dispatch after 5; after 10 minutes the money goes back.
create or replace function public.spectrum_food_tick()
returns void language plpgsql security definer set search_path = '' as $$
declare f record;
begin
  for f in select o.*, r.name from public.food_orders o join public.restaurants r on r.id = o.restaurant_id join public.deliveries d on d.id = o.delivery_id
            where o.paid_at is not null and o.accepted_at is null and o.rejected_at is null and d.status = 'submitted'
              and o.paid_at < now() - interval '2 minutes' for update of o skip locked loop
    if f.paid_at < now() - interval '10 minutes' then
      perform public.spectrum_food_reject(f.delivery_id, 'No answer', null);
      perform public.spectrum_tell_staff('food_order', 'Food order not answered', format('%s did not answer. The customer gets the money back.', f.name));
    elsif f.reminded < 3 and f.paid_at < now() - interval '5 minutes' then
      update public.food_orders set reminded = 3 where delivery_id = f.delivery_id;
      perform public.spectrum_tell_staff('food_order', 'Food order waits', format('%s has not answered for 5 minutes. Please call the restaurant.', f.name));
    elsif f.reminded < (case when f.paid_at < now() - interval '4 minutes' then 2 else 1 end) then
      update public.food_orders set reminded = reminded + 1 where delivery_id = f.delivery_id;
      perform public.spectrum_tell_restaurant(f.delivery_id, 'A food order is waiting', 'Please accept or reject it.');
    end if;
  end loop;
end;
$$;

-- ---------- 5. Dispatch ----------
create or replace function public.dispatch_food()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return jsonb_build_object(
    'settings', (select value from public.app_settings where key = 'food'),
    'waiting', (select count(*) from public.food_orders f join public.deliveries d on d.id = f.delivery_id
                 where f.paid_at is not null and f.accepted_at is null and f.rejected_at is null and d.status = 'submitted'),
    'restaurants', (select coalesce(jsonb_agg(public.spectrum_restaurant_json(r) || jsonb_build_object('phone', r.phone, 'landmarks', r.landmarks,
        'commission', r.commission, 'owed', public.spectrum_restaurant_owed(r.id),
        'items', (select count(*) from public.restaurant_items i where i.restaurant_id = r.id and not i.deleted),
        'staff', (select coalesce(jsonb_agg(jsonb_build_object('user_id', s.user_id, 'name', p.full_name, 'email', u.email)), '[]'::jsonb)
                    from public.restaurant_staff s join auth.users u on u.id = s.user_id left join public.profiles p on p.id = s.user_id where s.restaurant_id = r.id)) order by r.name), '[]'::jsonb)
      from public.restaurants r));
end;
$$;

create or replace function public.dispatch_save_restaurant(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v_lat float8 := (p->>'lat')::float8; v_lng float8 := (p->>'lng')::float8;
begin
  perform public.spectrum_require_dispatch();
  if coalesce(btrim(p->>'name'), '') = '' then raise exception 'The name is missing'; end if;
  if v_lat is not null and not (v_lat between 13.0 and 13.9 and v_lng between -16.9 and -13.7) then raise exception 'This place is outside The Gambia'; end if;
  if v_id is null then insert into public.restaurants (name) values (btrim(p->>'name')) returning id into v_id; end if;
  update public.restaurants set name = btrim(p->>'name'), area = coalesce(btrim(p->>'area'), ''), phone = nullif(btrim(p->>'phone'), ''),
      lat = v_lat, lng = v_lng, landmarks = nullif(btrim(p->>'landmarks'), ''),
      photo_path = coalesce(nullif(p->>'photo', ''), photo_path),
      opens = (p->>'opens')::time, closes = (p->>'closes')::time, cook_minutes = (p->>'minutes')::int,
      active = coalesce((p->>'active')::boolean, true), updated_at = now() where id = v_id;
  return v_id;
end;
$$;

create or replace function public.dispatch_save_item(p_restaurant uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid;
begin
  perform public.spectrum_require_dispatch();
  if coalesce(btrim(p->>'name'), '') = '' or coalesce(btrim(p->>'category'), '') = '' then raise exception 'Name and group are needed'; end if;
  if coalesce((p->>'price')::int, 0) not between 1 and 20000 then raise exception 'The price is not right'; end if;
  if v_id is null then
    insert into public.restaurant_items (restaurant_id, category, name, price_gmd, photo_path, sort)
      values (p_restaurant, btrim(p->>'category'), btrim(p->>'name'), (p->>'price')::int, nullif(p->>'photo', ''),
        coalesce((select max(sort) from public.restaurant_items where restaurant_id = p_restaurant and category = btrim(p->>'category')),
                 (select coalesce(max(sort), 0) from public.restaurant_items where restaurant_id = p_restaurant)) + 1) returning id into v_id;
  else
    update public.restaurant_items set category = btrim(p->>'category'), name = btrim(p->>'name'), price_gmd = (p->>'price')::int,
      photo_path = coalesce(nullif(p->>'photo', ''), photo_path), deleted = coalesce((p->>'deleted')::boolean, false) where id = v_id and restaurant_id = p_restaurant;
  end if;
  return v_id;
end;
$$;

-- Who answers the orders of a restaurant: a person who already has an account in the app.
create or replace function public.dispatch_restaurant_person(p_restaurant uuid, p_who text, p_add boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid; v_digits text := right(regexp_replace(coalesce(p_who, ''), '[^0-9]', '', 'g'), 7);
begin
  perform public.spectrum_require_dispatch();
  select u.id into v from auth.users u left join public.profiles p on p.id = u.id
   where lower(u.email) = lower(btrim(p_who)) or u.id::text = p_who
      or (position('@' in p_who) = 0 and length(v_digits) = 7 and right(regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g'), 7) = v_digits)
   order by (lower(u.email) = lower(btrim(p_who))) desc limit 1;
  if v is null then raise exception 'No account found with this email or phone number. The person must first create an account in the app.'; end if;
  if p_add then
    insert into public.restaurant_staff (restaurant_id, user_id) values (p_restaurant, v) on conflict do nothing;
    perform public.spectrum_push(v, 'SmileYobu', 'You can now answer the orders of ' || (select name from public.restaurants where id = p_restaurant) || '.', jsonb_build_object('kind', 'food_order'));
  else delete from public.restaurant_staff where restaurant_id = p_restaurant and user_id = v; end if;
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_food_everyone(p_on boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.user_roles r where r.user_id = auth.uid() and r.role = 'admin') then raise exception 'Only an admin can do this'; end if;
  update public.app_settings set value = value || jsonb_build_object('everyone', coalesce(p_on, false)), updated_at = now() where key = 'food';
  return public.dispatch_food();
end;
$$;

create or replace function public.admin_pay_restaurant(p_restaurant uuid, p_amount numeric, p_method text, p_reference text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.user_roles r where r.user_id = auth.uid() and r.role = 'admin') then raise exception 'Only an admin can do this'; end if;
  perform 1 from public.restaurants where id = p_restaurant for update;
  if coalesce(p_amount, 0) <= 0 or p_amount > public.spectrum_restaurant_owed(p_restaurant) then raise exception 'This is more than SmileYobu owes the restaurant'; end if;
  insert into public.restaurant_payouts (restaurant_id, amount_gmd, method, reference, paid_by)
    values (p_restaurant, p_amount, nullif(btrim(p_method), ''), nullif(btrim(p_reference), ''), auth.uid());
  return public.dispatch_food();
end;
$$;

-- ---------- 6. Changes in existing functions ----------
create function pg_temp.patch(p_name text, p_from text, p_to text) returns void language plpgsql as $f$
declare f text := replace(pg_get_functiondef(p_name::regprocedure), chr(13), ''); a text := replace(p_from, chr(13), ''); b text := replace(p_to, chr(13), '');
begin
  if position(b in f) > 0 then return; end if;
  if position(a in f) = 0 then raise exception 'SQL 79: part not found in %', p_name; end if;
  execute overlay(f placing b from position(a in f) for length(a));
end $f$;

-- Food has its own delivery price, checked in food_order.
select pg_temp.patch('public.spectrum_check_new_price()', '  if auth.uid() is null then
    return new;', '  if auth.uid() is null or new.food_gmd is not null then
    return new;');
-- The rider gets his share of the normal price, also when the customer pays less for food.
select pg_temp.patch('public.spectrum_offer_keep_share()', '  return new;', '  new.rider_share := new.rider_share * coalesce((select greatest(1, public.spectrum_fare(d.estimated_km) / nullif(d.estimated_fee_gmd, 0))
    from public.deliveries d where d.id = new.delivery_id and d.food_gmd is not null), 1);
  return new;');
-- To pay: food and delivery together, once.
select pg_temp.patch('public.spectrum_balance(public.deliveries)', 'greatest(coalesce(d.estimated_fee_gmd, 0) - coalesce(d.final_paid_gmd, 0), 0)',
  'greatest(coalesce(d.estimated_fee_gmd, 0) - coalesce(d.final_paid_gmd, 0), 0) + case when coalesce(d.final_paid_gmd, 0) = 0 then coalesce(d.food_gmd, 0) else 0 end');
select pg_temp.patch('public.customer_payment(uuid)', '''total'', d.estimated_fee_gmd,', '''total'', d.estimated_fee_gmd + coalesce(d.food_gmd, 0), ''food'', public.spectrum_food_json(d.id),');
select pg_temp.patch('public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb)', 'v_total := coalesce(d.final_paid_gmd, 0) + p.amount_gmd;',
  'v_total := coalesce(d.final_paid_gmd, 0) + p.amount_gmd - case when coalesce(d.final_paid_gmd, 0) = 0 then coalesce(d.food_gmd, 0) else 0 end;');
select pg_temp.patch('public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb)', 'then case when public.spectrum_closed_for_search()',
  'then case when d.food_gmd is not null then '' We have sent your order to the restaurant.'' when public.spectrum_closed_for_search()');
select pg_temp.patch('public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb)', '  -- Ask a rider straight away. A problem here must never undo the payment.',
  '  if d.food_gmd is not null and v_total >= d.estimated_fee_gmd then perform public.spectrum_food_paid(d.id); end if;
  -- Ask a rider straight away. A problem here must never undo the payment.');
select pg_temp.patch('public.customer_change_payment(uuid, text, text)', '  if d.payment_status = ''paid'' then raise', '  if d.food_gmd is not null then raise exception ''Food is paid in the app before it is cooked''; end if;
  if d.payment_status = ''paid'' then raise');
select pg_temp.patch('public.customer_cancel_delivery(uuid, text)', '  if v_d.goods_payment = ''pay_back''', '  if exists (select 1 from public.food_orders f where f.delivery_id = v_d.id and f.accepted_at is not null) then
    raise exception ''The restaurant is already cooking your food. Please call us.'';
  end if;
  if v_d.goods_payment = ''pay_back''');
select pg_temp.patch('public.spectrum_push_delivery()', 'when ''cancelled'' then case when new.cancel_note', 'when ''cancelled'' then case when new.cancel_note like ''The restaurant cannot%'' then new.cancel_note || ''. You get your money back.'' when new.cancel_note');
select pg_temp.patch('public.dispatch_search_again(uuid)', '  update public.deliveries
     set dispatch_round', '  if exists (select 1 from public.food_orders f where f.delivery_id = p_delivery and f.accepted_at is null) then
    return jsonb_build_object(''ok'', false, ''message'', ''The restaurant has not accepted this order yet'');
  end if;
  update public.deliveries
     set dispatch_round');
select pg_temp.patch('public.spectrum_search_state(uuid)', '    when now() < public.spectrum_search_from(d.dispatch_search_from, d.scheduled_for, d.submitted_at)
      then ''scheduled''', '    when d.food_gmd is not null and now() < d.dispatch_search_from
      then case when d.dispatch_search_from = ''infinity'' then ''awaiting_restaurant'' else ''cooking'' end
    when now() < public.spectrum_search_from(d.dispatch_search_from, d.scheduled_for, d.submitted_at)
      then ''scheduled''');
select pg_temp.patch(f, '''parcel'', public.spectrum_stop_json(d, true),', '''food'', public.spectrum_food_json(d.id), ''parcel'', public.spectrum_stop_json(d, true),')
  from unnest(array['public.my_delivery_status(uuid)', 'public.spectrum_booking_json(public.deliveries)', 'public.spectrum_rider_delivery_json(uuid, uuid)']) f;

insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('We have sent your order to the restaurant.', 'Nous avons envoyé votre commande au restaurant.', 'أرسلنا طلبك إلى المطعم.', null),
  ('Your food is being cooked', 'Votre repas est en préparation', 'يتم تحضير طعامك', null),
  ('{} accepted your order.', '{} a accepté votre commande.', 'قبل {} طلبك.', '^(.+?) accepted your order\.$'),
  ('Ready in about {} minutes.', 'Prêt dans environ {} minutes.', 'سيكون جاهزًا خلال حوالي {} دقيقة.', '^Ready in about (.+?) minutes\.$'),
  ('The restaurant cannot make this order: {}.', 'Le restaurant ne peut pas préparer cette commande : {}.', 'لا يستطيع المطعم تحضير هذا الطلب: {}.', '^The restaurant cannot make this order: (.+?)\.$'),
  ('You get your money back.', 'Vous serez remboursé.', 'ستسترد أموالك.', null),
  ('The food is ready', 'Le repas est prêt', 'الطعام جاهز', null),
  ('{} is waiting for you.', '{} vous attend.', '{} بانتظارك.', '^(.+?) is waiting for you\.$'),
  ('New food order', 'Nouvelle commande de repas', 'طلب طعام جديد', null),
  ('Please accept or reject it.', 'Veuillez l''accepter ou la refuser.', 'يرجى قبوله أو رفضه.', null),
  ('A food order is waiting', 'Une commande attend', 'هناك طلب ينتظر', null),
  ('You can now answer the orders of {}.', 'Vous pouvez maintenant répondre aux commandes de {}.', 'يمكنك الآن الرد على طلبات {}.', '^You can now answer the orders of (.+?)\.$')
on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;

-- ---------- 7. The first two kitchens, with sample menus and prices (from Chill Zone's menu, until the real ones come) ----------
do $$
declare v uuid;
begin
  if not exists (select 1 from public.restaurants) then
    insert into public.restaurants (name, area) values ('Mary''s Kitchen', 'Lamin') returning id into v;
    insert into public.restaurant_items (restaurant_id, sort, category, name, price_gmd)
      select v, n, c, i, g from (values
        (1,'Daily lunch','Chicken Domoda',200),(2,'Daily lunch','Fish Domoda',200),(3,'Daily lunch','Beef Domoda',200),
        (4,'Daily lunch','Chicken Benachin',200),(5,'Daily lunch','Fish Benachin',200),(6,'Daily lunch','Beef Benachin',200),
        (7,'Daily lunch','Chicken Yassa',200),(8,'Daily lunch','Fish Yassa',200),(9,'Daily lunch','Beef Yassa',200),
        (20,'Rice dishes','Vegetable Fried Rice',250),(21,'Rice dishes','Chicken Fried Rice',350),(22,'Rice dishes','Shrimp Fried Rice',500),
        (40,'Drinks','Wonjo, Ginger or Baobab Juice',30),(41,'Drinks','Soft drink (Fanta, Sprite, Cola)',80),(42,'Drinks','Malta or Vimto',100),
        (43,'Drinks','Small Water',35),(44,'Drinks','Big Water',70)) x(n, c, i, g);
    insert into public.restaurants (name, area) values ('Malima''s Kitchen', 'Sukuta') returning id into v;
    insert into public.restaurant_items (restaurant_id, sort, category, name, price_gmd)
      select v, n, c, i, g from (values
        (1,'Main dishes','Half Chicken & Chips',300),(2,'Main dishes','Chicken Leg & Chips',275),(3,'Main dishes','Chicken Afra & Chips',250),
        (4,'Main dishes','Beef Burger with Chips & Salad',350),(5,'Main dishes','Chicken Burger with Chips & Salad',300),
        (6,'Main dishes','Battered Fish & Chips',350),(7,'Main dishes','Chicken Shawarma',150),(8,'Main dishes','Shrimp Shawarma',200),
        (20,'Starters','Meat Pie',150),(21,'Starters','Sausage Rolls',150),(22,'Starters','Portion of Chips',150),
        (30,'Desserts','Ice Cream',150),(31,'Desserts','Banana Split',250),(32,'Desserts','Fresh Fruit',250),
        (40,'Drinks','Wonjo, Ginger or Baobab Juice',30),(41,'Drinks','Soft drink (Fanta, Sprite, Cola)',80),(42,'Drinks','Malta or Vimto',100),
        (43,'Drinks','Small Water',35),(44,'Drinks','Big Water',70)) x(n, c, i, g);
  end if;
end $$;

-- ---------- 8. Who may call what ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace
      and p.proname in ('spectrum_food_price','spectrum_restaurant_open','spectrum_is_team','spectrum_sees_food','spectrum_require_restaurant','spectrum_restaurant_json',
        'spectrum_food_json','spectrum_tell_restaurant','spectrum_food_paid','spectrum_food_reject','spectrum_restaurant_owed','spectrum_food_tick',
        'food_home','food_menu','food_order','restaurant_orders','restaurant_accept','restaurant_reject','restaurant_ready','restaurant_switch',
        'dispatch_food','dispatch_save_restaurant','dispatch_save_item','dispatch_restaurant_person','admin_food_everyone','admin_pay_restaurant') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'spectrum%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;

select cron.unschedule(jobid) from cron.job where jobname = 'smileyobu_food';
select cron.schedule('smileyobu_food', '* * * * *', 'select public.spectrum_food_tick()');
commit;
notify pgrst, 'reload schema';

-- Check: expect 5 x OK. The last line is only information.
select 'Restaurants and menus' as "check", case when (select count(*) from public.restaurant_items) >= 30 then 'OK' else 'PROBLEM' end as result
union all select 'Delivery prices', case when public.spectrum_food_price(1.5) = 80 and public.spectrum_food_price(4) = 100 and public.spectrum_food_price(6) = 140 then 'OK' else 'PROBLEM' end
union all select 'Payment of food', case when pg_get_functiondef('public.spectrum_payment_succeeded(uuid, numeric, text, text, text, boolean, jsonb)'::regprocedure) like '%spectrum_food_paid%' then 'OK' else 'PROBLEM' end
union all select 'Rider after the restaurant', case when pg_get_functiondef('public.spectrum_search_state(uuid)'::regprocedure) like '%awaiting_restaurant%' then 'OK' else 'PROBLEM' end
union all select 'Reminders every minute', case when exists (select 1 from cron.job where jobname = 'smileyobu_food') then 'OK' else 'PROBLEM' end
union all select 'Food is shown to', case when (select (value->>'everyone')::boolean from public.app_settings where key = 'food') then 'everyone' else 'only the team and restaurants' end;
