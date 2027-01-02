-- SmileYobu SQL 81 (1 Jan 2027). Needs SQL 79. Safe to run again. It replaces SQL 80 (right also when SQL 80 was run).
-- Restaurants look after themselves: pictures, menu, prices, extras, contact details, hours and place.
-- Customers: details of a dish, extras, drinks. Places on the map are only set by people, never by this file.
begin;

create function pg_temp.patch(p_name text, p_from text, p_to text) returns void language plpgsql as $f$
declare f text := replace(pg_get_functiondef(p_name::regprocedure), chr(13), ''); a text := replace(p_from, chr(13), ''); b text := replace(p_to, chr(13), '');
begin
  if position(b in f) > 0 then return; end if;
  if position(a in f) = 0 then raise exception 'SQL 81: part not found in %', p_name; end if;
  execute overlay(f placing b from position(a in f) for length(a));
end $f$;

-- ---------- 1. New columns, and example pictures and extras for testing (only the first time) ----------
do $$
begin
  -- SQL 80 had put the middle of Lamin and Sukuta: taken away again. A place that somebody set himself stays.
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'restaurants' and column_name = 'place_approx') then
    execute 'update public.restaurants set lat = null, lng = null where place_approx';
  end if;
  alter table public.restaurants add column if not exists about text;
  alter table public.restaurants add column if not exists pending jsonb;
  alter table public.restaurants add column if not exists photo_sample boolean not null default false;
  alter table public.restaurant_items add column if not exists more_photos jsonb not null default '[]'::jsonb;
  alter table public.restaurant_staff add column if not exists owner boolean not null default true;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'restaurant_items' and column_name = 'extras') then
    alter table public.restaurant_items add column about text, add column extras jsonb not null default '[]'::jsonb, add column photo_sample boolean not null default false;
    update public.restaurants r set photo_path = 'asset:' || x.p, photo_sample = true
      from (values ('Mary''s Kitchen', 'benachin'), ('Malima''s Kitchen', 'half_chicken')) x(n, p) where r.name = x.n and r.photo_path is null;
    insert into public.restaurant_items (restaurant_id, category, name, price_gmd, sort)
      select restaurant_id, category, 'Vimto', price_gmd, sort from public.restaurant_items where name = 'Malta or Vimto' and not deleted;
    update public.restaurant_items set name = 'Malta' where name = 'Malta or Vimto';
    update public.restaurant_items i set photo_path = 'asset:' || x.p, photo_sample = true
      from (values ('Chicken Domoda','domoda'),('Fish Domoda','domoda'),('Beef Domoda','domoda'),
        ('Chicken Benachin','benachin'),('Fish Benachin','benachin'),('Beef Benachin','benachin'),
        ('Chicken Yassa','chicken_yassa'),('Fish Yassa','fish_yassa'),('Beef Yassa','beef_yassa'),
        ('Vegetable Fried Rice','fried_rice'),('Chicken Fried Rice','chicken_rice'),('Shrimp Fried Rice','shrimp_fried_rice'),
        ('Half Chicken & Chips','half_chicken'),('Chicken Leg & Chips','chicken_leg'),('Chicken Afra & Chips','chicken_afra'),
        ('Beef Burger with Chips & Salad','beef_burger'),('Chicken Burger with Chips & Salad','chicken_burger'),
        ('Battered Fish & Chips','fish_chips'),('Chicken Shawarma','shawarma'),('Shrimp Shawarma','shawarma'),
        ('Meat Pie','meat_pie'),('Sausage Rolls','sausage_roll'),('Portion of Chips','chips'),
        ('Ice Cream','ice_cream'),('Banana Split','banana_split'),('Fresh Fruit','fruit'),
        ('Wonjo, Ginger or Baobab Juice','wonjo'),('Soft drink (Fanta, Sprite, Cola)','soft_drink'),
        ('Malta','malta'),('Vimto','vimto'),('Small Water','water'),('Big Water','water')) x(n, p)
     where i.name = x.n and i.photo_path is null;
    update public.restaurant_items set extras = '[{"name":"Extra sauce","price":25},{"name":"Extra chilli","price":0},{"name":"Extra rice","price":100},{"name":"Small salad","price":100}]'
     where category in ('Daily lunch', 'Rice dishes');
    update public.restaurant_items set extras = '[{"name":"Extra cheese","price":50},{"name":"Extra egg","price":25},{"name":"Extra beef","price":175},{"name":"Extra sauce","price":25},{"name":"Extra chilli","price":0},{"name":"Small salad","price":100}]'
     where name ilike '%burger%';
    update public.restaurant_items set extras = '[{"name":"Extra sauce","price":25},{"name":"Extra chilli","price":0},{"name":"Extra chips","price":150},{"name":"Small salad","price":100}]'
     where category = 'Main dishes' and name not ilike '%burger%';
  end if;
end $$;

-- ---------- 2. Who may change a restaurant ----------
-- Owner: everything of his restaurant, prices too; only a new name or a new place waits for SmileYobu's approval. Helper: orders, and what is sold out. SmileYobu's team: every restaurant.
create or replace function public.spectrum_require_owner(p_restaurant uuid)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v uuid := auth.uid();
begin
  if v is null or not (public.spectrum_is_team(v)
      or exists (select 1 from public.restaurant_staff s where s.restaurant_id = p_restaurant and s.user_id = v and s.owner)) then
    raise exception 'Only the owner of the restaurant can change this';
  end if;
  return v;
end;
$$;

create or replace function public.can_add_food_photo()
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and (public.spectrum_is_team(auth.uid()) or exists (select 1 from public.restaurant_staff s where s.user_id = auth.uid() and s.owner));
$$;
drop policy if exists "food photos: team adds" on storage.objects;
drop policy if exists "food photos: team and owners add" on storage.objects;
create policy "food photos: team and owners add" on storage.objects for insert to authenticated
  with check (bucket_id = 'food-photos' and public.can_add_food_photo());
update storage.buckets set file_size_limit = 8388608, allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'] where id = 'food-photos';

-- ---------- 3. What the app reads ----------
-- Example pictures are only for testing: as soon as food is open for everyone, customers do not see them.
create or replace function public.spectrum_food_photo(p_path text, p_sample boolean)
returns text language sql stable security definer set search_path = '' as $$
  select case when p_sample and coalesce((select (value->>'everyone')::boolean from public.app_settings where key = 'food'), false) then null else p_path end;
$$;

create or replace function public.spectrum_restaurant_json(r public.restaurants)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', r.id, 'name', r.name, 'area', r.area, 'lat', r.lat, 'lng', r.lng,
    'photo', public.spectrum_food_photo(r.photo_path, r.photo_sample), 'photo_sample', r.photo_sample, 'about', r.about,
    'opens', to_char(r.opens, 'HH24:MI'), 'closes', to_char(r.closes, 'HH24:MI'), 'minutes', r.cook_minutes,
    'paused', r.paused, 'active', r.active, 'open_now', public.spectrum_restaurant_open(r, now()));
$$;

-- For the restaurant itself and for Dispatch.
create or replace function public.spectrum_restaurant_full(r public.restaurants)
returns jsonb language sql stable security definer set search_path = '' as $$
  select public.spectrum_restaurant_json(r) || jsonb_build_object('phone', r.phone, 'landmarks', r.landmarks, 'pending', r.pending,
    'items', (select count(*) from public.restaurant_items i where i.restaurant_id = r.id and not i.deleted),
    'samples', (select count(*) from public.restaurant_items i where i.restaurant_id = r.id and not i.deleted and i.photo_sample) + r.photo_sample::int,
    'staff', (select coalesce(jsonb_agg(jsonb_build_object('user_id', s.user_id, 'name', p.full_name, 'owner', s.owner,
                 'email', case when public.spectrum_is_team(auth.uid()) then u.email end) order by s.owner desc, p.full_name), '[]'::jsonb)
                from public.restaurant_staff s join auth.users u on u.id = s.user_id left join public.profiles p on p.id = s.user_id where s.restaurant_id = r.id));
$$;

create or replace function public.food_home()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v uuid := auth.uid();
begin
  return jsonb_build_object(
    'show', public.spectrum_sees_food(v),
    'prices', (select value - 'everyone' from public.app_settings where key = 'food'),
    'mine', (select coalesce(jsonb_agg(public.spectrum_restaurant_full(r) || jsonb_build_object('owner', s.owner) order by r.name), '[]'::jsonb)
               from public.restaurants r join public.restaurant_staff s on s.restaurant_id = r.id where s.user_id = v),
    -- SmileYobu's team is told which restaurants customers cannot see yet.
    'hidden', case when public.spectrum_is_team(v) then (select coalesce(jsonb_agg(r.name order by r.name), '[]'::jsonb) from public.restaurants r where r.active and r.lat is null) end,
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
  return (select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'category', i.category, 'name', i.name, 'price', i.price_gmd, 'about', i.about, 'extras', i.extras,
      'photo', public.spectrum_food_photo(i.photo_path, i.photo_sample), 'more_photos', i.more_photos, 'photo_sample', i.photo_sample, 'available', i.available) order by i.sort, i.name), '[]'::jsonb)
    from public.restaurant_items i where i.restaurant_id = p_restaurant and not i.deleted);
end;
$$;

-- ---------- 4. Order with extras: items [{id, n, extras: [names]}]. The server alone decides the price. ----------
select pg_temp.patch('public.food_order(jsonb)', '  v_line float8;', '  e jsonb; i public.restaurant_items; v_n int; v_unit int; v_extra int; v_names jsonb; x text;
  v_line float8;');
select pg_temp.patch('public.food_order(jsonb)', '  select count(*) into v_asked from jsonb_array_elements(p->''items'') x where (x->>''n'')::int > 0;
  select coalesce(jsonb_agg(jsonb_build_object(''id'', i.id, ''name'', i.name, ''n'', x.n, ''price'', i.price_gmd) order by i.sort, i.name), ''[]''::jsonb),
         sum(i.price_gmd * x.n), count(*)
    into v_items, v_food, v_count
    from (select (e->>''id'')::uuid as id, sum((e->>''n'')::int)::int as n from jsonb_array_elements(p->''items'') e where (e->>''n'')::int between 1 and 50 group by 1) x
    join public.restaurant_items i on i.id = x.id and i.restaurant_id = r.id and i.available and not i.deleted;
  if v_count = 0 then raise exception ''Please choose something to eat or drink''; end if;
  if v_count <> v_asked then raise exception ''Something you chose is sold out. Please look at the menu again.''; end if;',
'  v_items := ''[]''::jsonb; v_food := 0;
  for e in select value from jsonb_array_elements(case when jsonb_typeof(p->''items'') = ''array'' then p->''items'' else ''[]''::jsonb end) limit 100 loop
    v_n := coalesce((e->>''n'')::int, 0);
    continue when v_n = 0;
    if v_n not between 1 and 50 then raise exception ''This order is too big. Please call us.''; end if;
    select * into i from public.restaurant_items m where m.id = (e->>''id'')::uuid and m.restaurant_id = r.id and m.available and not m.deleted;
    if not found then raise exception ''Something you chose is sold out. Please look at the menu again.''; end if;
    v_unit := i.price_gmd; v_names := ''[]''::jsonb;
    for x in select distinct t from jsonb_array_elements_text(case when jsonb_typeof(e->''extras'') = ''array'' then e->''extras'' else ''[]''::jsonb end) t order by t loop
      select (y->>''price'')::int into v_extra from jsonb_array_elements(i.extras) y where y->>''name'' = x limit 1;
      if not found then raise exception ''Something you chose is sold out. Please look at the menu again.''; end if;
      v_unit := v_unit + v_extra; v_names := v_names || to_jsonb(x);
    end loop;
    v_items := v_items || jsonb_build_array(jsonb_build_object(''id'', i.id, ''name'', i.name, ''n'', v_n, ''price'', v_unit, ''extras'', v_names));
    v_food := v_food + v_unit * v_n;
  end loop;
  if jsonb_array_length(v_items) = 0 then raise exception ''Please choose something to eat or drink''; end if;');
select pg_temp.patch('public.spectrum_food_paid(uuid)', '(i->>''n'') || '' × '' || (i->>''name'')',
  '(i->>''n'') || '' × '' || (i->>''name'') || coalesce('' (+ '' || (select string_agg(t, '', '') from jsonb_array_elements_text(i->''extras'') t) || '')'', '''')');

-- ---------- 5. Changes by the owner (or by Dispatch) ----------
create or replace function public.spectrum_photo_ok(p_path text)
returns boolean language sql immutable set search_path = '' as $$ select coalesce(p_path, '') ~ '^[A-Za-z0-9_-]{1,80}\.jpg$'; $$;

create or replace function public.restaurant_save(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v_lat float8 := (p->>'lat')::float8; v_lng float8 := (p->>'lng')::float8; v_team boolean := public.spectrum_is_team(auth.uid());
  a public.restaurants; v_wait jsonb := '{}'::jsonb;
begin
  if v_id is null then perform public.spectrum_require_dispatch(); else perform public.spectrum_require_owner(v_id); end if;
  if coalesce(btrim(p->>'name'), '') = '' then raise exception 'The name is missing'; end if;
  if length(btrim(p->>'name')) > 60 or length(coalesce(p->>'about', '')) > 400 then raise exception 'This text is too long'; end if;
  if (v_lat is null) <> (v_lng is null) or (v_lat is not null and not (v_lat between 13.0 and 13.9 and v_lng between -16.9 and -13.7)) then raise exception 'This place is outside The Gambia'; end if;
  if coalesce((p->>'minutes')::int, 0) not between 5 and 180 then raise exception 'The cooking time must be between 5 and 180 minutes'; end if;
  if nullif(p->>'photo', '') is not null and not public.spectrum_photo_ok(p->>'photo') then raise exception 'The photo could not be saved'; end if;
  if v_id is null then insert into public.restaurants (name) values (btrim(p->>'name')) returning id into v_id; end if;
  select * into a from public.restaurants where id = v_id for update;
  if not found then raise exception 'Restaurant not found'; end if;
  -- The owner's new name or new place waits; until then the old one stays. Everything else counts at once.
  if not v_team then
    if btrim(p->>'name') <> a.name then v_wait := v_wait || jsonb_build_object('name', btrim(p->>'name')); end if;
    if v_lat is not null and (v_lat, v_lng) is distinct from (a.lat, a.lng) then v_wait := v_wait || jsonb_build_object('lat', v_lat, 'lng', v_lng); end if;
    if v_wait = '{}'::jsonb then v_wait := null;
    elsif a.pending is not null and a.pending - 'at' = v_wait then v_wait := a.pending;
    else
      v_wait := v_wait || jsonb_build_object('at', clock_timestamp());
      perform public.spectrum_tell_staff('restaurant_change', 'Please check a restaurant', format('%s wants to change: %s', a.name,
        concat_ws(', ', case when v_wait ? 'name' then 'name to ' || (v_wait->>'name') end, case when v_wait ? 'lat' then 'place on the map' end)));
    end if;
  end if;
  update public.restaurants set name = case when v_team then btrim(p->>'name') else name end, pending = case when v_team then pending else v_wait end, area = left(coalesce(btrim(p->>'area'), ''), 60), phone = nullif(btrim(p->>'phone'), ''),
      about = nullif(btrim(p->>'about'), ''), lat = case when v_team then coalesce(v_lat, lat) else lat end, lng = case when v_team then coalesce(v_lng, lng) else lng end, landmarks = nullif(left(btrim(p->>'landmarks'), 200), ''),
      photo_path = coalesce(nullif(p->>'photo', ''), photo_path), photo_sample = photo_sample and nullif(p->>'photo', '') is null,
      opens = (p->>'opens')::time, closes = (p->>'closes')::time, cook_minutes = (p->>'minutes')::int,
      active = case when v_team then coalesce((p->>'active')::boolean, active) else active end, updated_at = now() where id = v_id;
  return v_id;
end;
$$;

create or replace function public.restaurant_save_item(p_restaurant uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid := nullif(p->>'id', '')::uuid; v_photo text; v_photos jsonb := p->'photos'; v_old text; v_extras jsonb := '[]'::jsonb; x jsonb; v_name text; v_cat text := left(btrim(p->>'category'), 40);
begin
  perform public.spectrum_require_owner(p_restaurant);
  if coalesce((p->>'deleted')::boolean, false) then
    update public.restaurant_items set deleted = true where id = v_id and restaurant_id = p_restaurant;
    return v_id;
  end if;
  if coalesce(btrim(p->>'name'), '') = '' or coalesce(v_cat, '') = '' then raise exception 'Name and group are needed'; end if;
  if length(btrim(p->>'name')) > 80 or length(coalesce(p->>'about', '')) > 400 then raise exception 'This text is too long'; end if;
  if coalesce((p->>'price')::int, 0) not between 1 and 20000 then raise exception 'The price is not right'; end if;
  -- Pictures: the first one is the main picture, at most 3. Not sent: they stay as they are.
  if jsonb_typeof(v_photos) is distinct from 'array' then v_photos := null; end if;
  if v_photos is not null then
    select photo_path into v_old from public.restaurant_items where id = v_id and restaurant_id = p_restaurant;
    if jsonb_array_length(v_photos) > 3 then raise exception 'Not more than 3 photos'; end if;
    if exists (select 1 from jsonb_array_elements_text(v_photos) t where not public.spectrum_photo_ok(t) and t is distinct from v_old) then raise exception 'The photo could not be saved'; end if;
    v_photo := v_photos->>0;
  end if;
  if jsonb_typeof(p->'extras') = 'array' then
    for x in select value from jsonb_array_elements(p->'extras') loop
      v_name := btrim(x->>'name');
      if coalesce(v_name, '') = '' or length(v_name) > 40 or coalesce((x->>'price')::int, -1) not between 0 and 5000 then raise exception 'An extra needs a name and a price'; end if;
      if exists (select 1 from jsonb_array_elements(v_extras) y where lower(y->>'name') = lower(v_name)) then raise exception 'This extra is there twice: %', v_name; end if;
      v_extras := v_extras || jsonb_build_array(jsonb_build_object('name', v_name, 'price', (x->>'price')::int));
    end loop;
    if jsonb_array_length(v_extras) > 20 then raise exception 'Not more than 20 extras'; end if;
  end if;
  if v_id is null then
    if (select count(*) from public.restaurant_items where restaurant_id = p_restaurant and not deleted) >= 300 then raise exception 'The menu is full'; end if;
    insert into public.restaurant_items (restaurant_id, category, name, price_gmd, about, extras, photo_path, more_photos, sort)
      values (p_restaurant, v_cat, btrim(p->>'name'), (p->>'price')::int, nullif(btrim(p->>'about'), ''), v_extras, v_photo, coalesce(v_photos - 0, '[]'::jsonb),
        coalesce((select max(sort) from public.restaurant_items where restaurant_id = p_restaurant and category = v_cat and not deleted),
                 (select coalesce(max(sort), 0) + 1 from public.restaurant_items where restaurant_id = p_restaurant))) returning id into v_id;
  else
    update public.restaurant_items set name = btrim(p->>'name'), price_gmd = (p->>'price')::int, about = nullif(btrim(p->>'about'), ''),
      extras = case when jsonb_typeof(p->'extras') = 'array' then v_extras else extras end,
      -- Another group: the dish moves to that part of the menu.
      sort = case when category = v_cat then sort else coalesce((select max(o.sort) from public.restaurant_items o where o.restaurant_id = p_restaurant and o.category = v_cat and not o.deleted),
        (select max(o.sort) + 1 from public.restaurant_items o where o.restaurant_id = p_restaurant)) end, category = v_cat,
      photo_path = case when v_photos is null then photo_path else v_photo end, more_photos = case when v_photos is null then more_photos else v_photos - 0 end,
      photo_sample = photo_sample and (v_photos is null or v_photo is not distinct from photo_path) where id = v_id and restaurant_id = p_restaurant;
    if not found then raise exception 'This dish was not found'; end if;
  end if;
  return v_id;
end;
$$;

-- The owner lets helpers answer orders. Owners are only added and removed by SmileYobu.
create or replace function public.restaurant_helper(p_restaurant uuid, p_who text, p_add boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid; v_digits text := right(regexp_replace(coalesce(p_who, ''), '[^0-9]', '', 'g'), 7);
begin
  perform public.spectrum_require_owner(p_restaurant);
  if not p_add then
    delete from public.restaurant_staff where restaurant_id = p_restaurant and user_id::text = p_who and not owner;
    return jsonb_build_object('ok', true);
  end if;
  if (select count(*) from public.restaurant_staff where restaurant_id = p_restaurant) >= 10 then raise exception 'Not more than 10 people'; end if;
  select u.id into v from auth.users u left join public.profiles p on p.id = u.id
   where lower(u.email) = lower(btrim(p_who))
      or (position('@' in p_who) = 0 and length(v_digits) = 7 and right(regexp_replace(coalesce(p.phone, ''), '[^0-9]', '', 'g'), 7) = v_digits)
   order by (lower(u.email) = lower(btrim(p_who))) desc limit 1;
  if v is null then raise exception 'No account found with this email or phone number. The person must first create an account in the app.'; end if;
  insert into public.restaurant_staff (restaurant_id, user_id, owner) values (p_restaurant, v, false) on conflict do nothing;
  perform public.spectrum_push(v, 'SmileYobu', 'You can now answer the orders of ' || (select name from public.restaurants where id = p_restaurant) || '.', jsonb_build_object('kind', 'food_order'));
  return jsonb_build_object('ok', true);
end;
$$;

-- ---------- 6. Dispatch ----------
-- New name or new place of a restaurant: yes or no. p_at: exactly what Dispatch has seen.
create or replace function public.dispatch_restaurant_change(p_restaurant uuid, p_at text, p_ok boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.restaurants; s record;
begin
  perform public.spectrum_require_dispatch();
  select * into r from public.restaurants where id = p_restaurant for update;
  if r.pending is null then return public.dispatch_food(); end if;
  if r.pending->>'at' is distinct from p_at then raise exception 'The restaurant has changed it again. Please look again.'; end if;
  update public.restaurants set pending = null, updated_at = now(),
      name = case when p_ok then coalesce(r.pending->>'name', name) else name end,
      lat = case when p_ok then coalesce((r.pending->>'lat')::float8, lat) else lat end,
      lng = case when p_ok then coalesce((r.pending->>'lng')::float8, lng) else lng end where id = p_restaurant;
  for s in select user_id from public.restaurant_staff where restaurant_id = p_restaurant and owner loop
    perform public.spectrum_push(s.user_id, 'SmileYobu', case when p_ok then 'Your change is approved. Customers see it now.' else 'Your change was not approved. Please write to us.' end,
      jsonb_build_object('kind', 'food_order'));
  end loop;
  return public.dispatch_food();
end;
$$;
insert into public.spectrum_texts (en, fr, ar, pattern) values
  ('Your change is approved.', 'Votre modification est approuvée.', 'تمت الموافقة على التغيير.', null),
  ('Customers see it now.', 'Les clients la voient maintenant.', 'يراه العملاء الآن.', null),
  ('Your change was not approved.', 'Votre modification n''a pas été approuvée.', 'لم تتم الموافقة على التغيير.', null),
  ('Please write to us.', 'Veuillez nous écrire.', 'يرجى مراسلتنا.', null)
on conflict (en) do update set fr = excluded.fr, ar = excluded.ar, pattern = excluded.pattern;

create or replace function public.dispatch_save_restaurant(p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
begin perform public.spectrum_require_dispatch(); return public.restaurant_save(p); end; $$;
create or replace function public.dispatch_save_item(p_restaurant uuid, p jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
begin perform public.spectrum_require_dispatch(); return public.restaurant_save_item(p_restaurant, p); end; $$;

create or replace function public.dispatch_food()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return jsonb_build_object(
    'settings', (select value from public.app_settings where key = 'food'),
    'waiting', (select count(*) from public.food_orders f join public.deliveries d on d.id = f.delivery_id
                 where f.paid_at is not null and f.accepted_at is null and f.rejected_at is null and d.status = 'submitted'),
    'restaurants', (select coalesce(jsonb_agg(public.spectrum_restaurant_full(r) || jsonb_build_object('commission', r.commission, 'owed', public.spectrum_restaurant_owed(r.id)) order by r.name), '[]'::jsonb)
      from public.restaurants r));
end;
$$;

create or replace function public.admin_food_everyone(p_on boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.user_roles r where r.user_id = auth.uid() and r.role = 'admin') then raise exception 'Only an admin can do this'; end if;
  if p_on and exists (select 1 from public.restaurants r where r.active and r.lat is null) then
    raise exception 'First set the place of every restaurant on the map, or hide the restaurant';
  end if;
  update public.app_settings set value = value || jsonb_build_object('everyone', coalesce(p_on, false)), updated_at = now() where key = 'food';
  return public.dispatch_food();
end;
$$;
-- Dispatch's list "To do" counts them.
select pg_temp.patch('public.dispatch_inbox_counts()', '''reports'', (select', '''restaurant_changes'', (select count(*) from public.restaurants where pending is not null), ''reports'', (select');
alter table public.restaurants drop column if exists place_approx;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p where p.pronamespace = 'public'::regnamespace
      and p.proname in ('spectrum_require_owner','can_add_food_photo','spectrum_food_photo','spectrum_restaurant_json','spectrum_restaurant_full','spectrum_photo_ok','food_home','food_menu',
        'restaurant_save','restaurant_save_item','restaurant_helper','dispatch_save_restaurant','dispatch_save_item','dispatch_food','admin_food_everyone','dispatch_restaurant_change') loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'spectrum%' then execute format('grant execute on function %s to authenticated', f.sig); end if;
  end loop;
end $$;
commit;
notify pgrst, 'reload schema';

-- Check: expect 5 x OK. The last lines tell which restaurants have a place on the map.
select 'Example pictures and extras' as "check", case when exists (select 1 from public.restaurant_items where extras <> '[]'::jsonb) then 'OK' else 'PROBLEM' end as result
union all select 'Order with extras', case when pg_get_functiondef('public.food_order(jsonb)'::regprocedure) like '%v_names%' then 'OK' else 'PROBLEM' end
union all select 'Owners may add pictures', case when exists (select 1 from pg_policies where schemaname = 'storage' and policyname = 'food photos: team and owners add') then 'OK' else 'PROBLEM' end
union all select 'Owners may change their restaurant', case when has_function_privilege('authenticated', 'public.restaurant_save(jsonb)', 'execute') then 'OK' else 'PROBLEM' end
union all select 'Approval of a new name or place', case when pg_get_functiondef('public.dispatch_inbox_counts()'::regprocedure) like '%restaurant_changes%' then 'OK' else 'PROBLEM' end
union all select 'Place of ' || name, case when lat is null then 'not set yet: customers cannot see it' else 'set' end from public.restaurants;
