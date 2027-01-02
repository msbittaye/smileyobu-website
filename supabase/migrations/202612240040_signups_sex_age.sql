-- SmileYobu · SQL 040: sex and age group (both optional) on the two website forms, and statistics by
-- sex, age group, area and week on the Dispatch "Website sign-ups" screen.
-- Needs SQL 037, 038 and 039 first. Run once in the SQL Editor. Safe to run again.

begin;

alter table public.launch_signups add column if not exists sex text;        -- male | female | no_say
alter table public.launch_signups add column if not exists age_group text;  -- 18-24 | 25-34 | 35-44 | 45-54 | 55+
alter table public.rider_interest add column if not exists sex text;
alter table public.rider_interest add column if not exists age_group text;

-- "Get notified" form: two more (optional) answers.
drop function if exists public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean);
create or replace function public.public_launch_signup(p_name text, p_phone text, p_email text,
                                                       p_send boolean, p_ride boolean, p_trap text,
                                                       p_area text default null, p_area_other boolean default false,
                                                       p_sex text default null, p_age text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g'), 80), '');
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_phone text;
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  v_area text := nullif(left(regexp_replace(btrim(coalesce(p_area, '')), '\s+', ' ', 'g'), 60), '');
  v_sex text := case when p_sex in ('male', 'female', 'no_say') then p_sex end;
  v_age text := case when p_age in ('18-24', '25-34', '35-44', '45-54', '55+') then p_age end;
  v_id bigint;
begin
  if coalesce(p_trap, '') <> '' then return jsonb_build_object('ok', true); end if;   -- robots only
  if v_name is null then return jsonb_build_object('ok', false, 'message', 'Please enter your full name.'); end if;
  if not coalesce(p_send, false) and not coalesce(p_ride, false) then
    return jsonb_build_object('ok', false, 'message', 'Please tick "I want to send parcels", "I want to become a rider", or both.');
  end if;
  if v_digits = '' and v_email is null then
    return jsonb_build_object('ok', false, 'message', 'Please enter your phone number or your email (at least one).');
  end if;
  if v_digits <> '' then
    if left(v_digits, 3) = '220' and length(v_digits) = 12 then v_digits := substr(v_digits, 4); end if;
    if length(v_digits) <> 9 then
      return jsonb_build_object('ok', false, 'message', 'The phone number has 9 digits, e.g. 87x xxx xxx.');
    end if;
    v_phone := '+220' || v_digits;
  end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' then
    return jsonb_build_object('ok', false, 'message', 'Please enter a valid email address.');
  end if;
  if (select count(*) from public.launch_signups where created_at > now() - interval '1 hour') > 300 then
    return jsonb_build_object('ok', false, 'message', 'Please try again later.');
  end if;

  -- Same phone or email again: update that sign-up instead of adding a second one.
  select id into v_id from public.launch_signups
   where (v_phone is not null and phone = v_phone) or (v_email is not null and email = v_email)
   order by id limit 1;
  if v_id is null then
    insert into public.launch_signups (name, phone, email, wants_send, wants_ride, area, area_is_other, sex, age_group)
    values (v_name, v_phone, v_email, coalesce(p_send, false), coalesce(p_ride, false),
            v_area, v_area is not null and coalesce(p_area_other, false), v_sex, v_age);
  else
    update public.launch_signups
       set name = v_name,
           phone = coalesce(phone, v_phone),
           email = coalesce(email, v_email),
           wants_send = wants_send or coalesce(p_send, false),
           wants_ride = wants_ride or coalesce(p_ride, false),
           area = coalesce(v_area, area),
           sex = coalesce(v_sex, sex),
           age_group = coalesce(v_age, age_group),
           area_is_other = case when v_area is null then area_is_other else coalesce(p_area_other, false) end
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'message', format('Thank you, %s! We will let you know when SmileYobu launches.', v_name));
exception when unique_violation then
  return jsonb_build_object('ok', true, 'message', 'Thank you! You are already on the list.');
end;
$$;
revoke all on function public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean, text, text) from public;
grant execute on function public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean, text, text) to anon, authenticated;

-- Rider application: saves sex and age group too.
create or replace function public.public_rider_interest(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(regexp_replace(btrim(coalesce(p->>'name', '')), '\s+', ' ', 'g'), 80), '');
  v_d1 text := regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g');
  v_d2 text := regexp_replace(coalesce(p->>'phone2', ''), '[^0-9]', '', 'g');
  v_dw text := regexp_replace(coalesce(p->>'whatsapp_number', ''), '[^0-9]', '', 'g');
  v_wa text := coalesce(p->>'whatsapp', '');
  v_email text := nullif(lower(btrim(coalesce(p->>'email', ''))), '');
  v_area text := nullif(left(regexp_replace(btrim(coalesce(p->>'area', '')), '\s+', ' ', 'g'), 60), '');
  v_papers text := nullif(p->>'bike_papers', '');
  v_docs text[]; v_times text[]; v_deliv text[]; v_phones text[];
  v_sex text := case when p->>'sex' in ('male', 'female', 'no_say') then p->>'sex' end;
  v_age text := case when p->>'age_group' in ('18-24', '25-34', '35-44', '45-54', '55+') then p->>'age_group' end;
  v_new boolean;
begin
  if coalesce(p->>'trap', '') <> '' then return jsonb_build_object('ok', true); end if;   -- robots only
  if v_name is null or v_name !~ '\S+\s+\S+' then
    return jsonb_build_object('ok', false, 'message', 'Please enter your full name (first name and surname).');
  end if;
  if left(v_d1, 3) = '220' and length(v_d1) = 12 then v_d1 := substr(v_d1, 4); end if;
  if left(v_d2, 3) = '220' and length(v_d2) = 12 then v_d2 := substr(v_d2, 4); end if;
  if left(v_dw, 3) = '220' and length(v_dw) = 12 then v_dw := substr(v_dw, 4); end if;
  if length(v_d1) <> 9 then
    return jsonb_build_object('ok', false, 'message', 'Please enter your phone number – 9 digits, e.g. 8xx xxx xxx.');
  end if;
  if v_d2 <> '' and (length(v_d2) <> 9 or v_d2 = v_d1) then
    return jsonb_build_object('ok', false, 'message', 'Please check the second number (9 digits, different from the first) – or leave it empty.');
  end if;
  if v_wa not in ('phone1', 'phone2', 'both', 'other', 'none') or (v_wa in ('phone2', 'both') and v_d2 = '') then
    return jsonb_build_object('ok', false, 'message', 'Please answer: which number is on WhatsApp?');
  end if;
  if v_wa = 'other' and length(v_dw) <> 9 then
    return jsonb_build_object('ok', false, 'message', 'Please enter your WhatsApp number – 9 digits.');
  end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' then
    return jsonb_build_object('ok', false, 'message', 'Please enter a valid email address, or leave it empty.');
  end if;
  if v_area is null then return jsonb_build_object('ok', false, 'message', 'Please tell us where you live.'); end if;
  if coalesce((p->>'adult')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'message', 'Riders must be 18 years or older.');
  end if;
  if coalesce((p->>'consent')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'message', 'Please tick the box so we may contact you.');
  end if;
  if coalesce(p->>'nationality', '') not in ('gambian', 'non_gambian')
     or coalesce(p->>'licence', '') not in ('yes', 'applied', 'no')
     or coalesce(p->>'bike', '') not in ('own', 'access', 'need')
     or coalesce(p->>'experience', '') not in ('lt1', '1to3', 'gt3')
     or coalesce(p->>'maps', '') not in ('often', 'little', 'learn')
     or coalesce(p->>'availability', '') not in ('full', 'part', 'weekends')
     or (v_papers is not null and v_papers not in ('yes', 'expired', 'no')) then
    return jsonb_build_object('ok', false, 'message', 'Please answer every question in the form.');
  end if;
  select coalesce(array_agg(distinct x), '{}') into v_docs
    from jsonb_array_elements_text(coalesce(p->'docs', '[]'::jsonb)) x where x in ('id', 'residence', 'work_permit');
  select coalesce(array_agg(distinct x), '{}') into v_times
    from jsonb_array_elements_text(coalesce(p->'times', '[]'::jsonb)) x where x in ('morning', 'afternoon', 'evening');
  select coalesce(array_agg(distinct x), '{}') into v_deliv
    from jsonb_array_elements_text(coalesce(p->'deliveries', '[]'::jsonb)) x where x in ('app', 'company', 'own', 'no');
  select coalesce(array_agg(distinct x), '{}') into v_phones
    from jsonb_array_elements_text(coalesce(p->'phones', '[]'::jsonb)) x where x in ('android', 'iphone', 'simple', 'none');
  if cardinality(v_deliv) = 0 or ('no' = any(v_deliv) and cardinality(v_deliv) > 1) then
    return jsonb_build_object('ok', false, 'message', 'Please answer: have you done deliveries before?');
  end if;
  if cardinality(v_phones) = 0 or ('none' = any(v_phones) and cardinality(v_phones) > 1) then
    return jsonb_build_object('ok', false, 'message', 'Please tick the phone you have.');
  end if;
  if cardinality(v_times) = 0 then
    return jsonb_build_object('ok', false, 'message', 'Please tick at least one time that suits you.');
  end if;
  if (select count(*) from public.rider_interest where updated_at > now() - interval '1 hour') > 200 then
    return jsonb_build_object('ok', false, 'message', 'Please try again later.');
  end if;

  -- Same (first) phone again: update that application (keep your status and notes).
  insert into public.rider_interest as r (name, phone, phone2, whatsapp, whatsapp_number, email, area, area_is_other,
                                          nationality, docs, licence, bike, bike_papers, experience, deliveries, phones,
                                          maps, availability, times, note, sex, age_group)
  values (v_name, '+220' || v_d1, case when v_d2 <> '' then '+220' || v_d2 end, v_wa,
          case when v_wa = 'other' then '+220' || v_dw end, v_email, v_area,
          coalesce((p->>'area_other')::boolean, false), p->>'nationality', v_docs, p->>'licence', p->>'bike',
          case when p->>'bike' in ('own', 'access') then v_papers end, p->>'experience', v_deliv, v_phones,
          p->>'maps', p->>'availability', v_times, nullif(left(btrim(coalesce(p->>'note', '')), 500), ''), v_sex, v_age)
  on conflict (phone) do update
     set name = excluded.name, phone2 = excluded.phone2, whatsapp = excluded.whatsapp,
         whatsapp_number = excluded.whatsapp_number, email = coalesce(excluded.email, r.email),
         area = excluded.area, area_is_other = excluded.area_is_other, nationality = excluded.nationality,
         docs = excluded.docs, licence = excluded.licence, bike = excluded.bike, bike_papers = excluded.bike_papers,
         experience = excluded.experience, deliveries = excluded.deliveries, phones = excluded.phones,
         maps = excluded.maps, availability = excluded.availability, times = excluded.times,
         note = coalesce(excluded.note, r.note), sex = coalesce(excluded.sex, r.sex),
         age_group = coalesce(excluded.age_group, r.age_group), updated_at = now()
  returning (xmax = 0) into v_new;

  return jsonb_build_object('ok', true, 'message',
    case when v_new then format('Thank you, %s! We have your application and will contact you before launch.', v_name)
         else format('Thank you, %s! We have updated your application.', v_name) end);
end;
$$;
revoke all on function public.public_rider_interest(jsonb) from public;
grant execute on function public.public_rider_interest(jsonb) to anon, authenticated;

-- Dispatch screen: adds the breakdowns.
create or replace function public.dispatch_signups()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_launch jsonb; v_launch_areas jsonb; v_launch_list jsonb;
  v_riders jsonb; v_rider_areas jsonb; v_rider_list jsonb;
  v_l_sex jsonb; v_l_age jsonb; v_l_week jsonb; v_r_sex jsonb; v_r_age jsonb; v_r_week jsonb;
begin
  perform public.spectrum_require_dispatch();

  select jsonb_build_object(
           'total', count(*),
           'customers_only', count(*) filter (where wants_send and not wants_ride),
           'riders_only', count(*) filter (where wants_ride and not wants_send),
           'both', count(*) filter (where wants_send and wants_ride),
           'with_phone', count(*) filter (where phone is not null),
           'with_email', count(*) filter (where email is not null),
           'last_7_days', count(*) filter (where created_at > now() - interval '7 days'),
           'today', count(*) filter (where created_at::date = (now() at time zone 'Africa/Banjul')::date))
    into v_launch from public.launch_signups;
  select coalesce(jsonb_agg(jsonb_build_object('area', a, 'people', n) order by n desc, a), '[]')
    into v_launch_areas
    from (select coalesce(area, 'Not given') a, count(*) n from public.launch_signups group by 1) x;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'created_at', created_at, 'name', name, 'phone', phone, 'email', email,
           'send', wants_send, 'ride', wants_ride, 'area', area, 'area_typed', area_is_other,
           'sex', sex, 'age_group', age_group)
           order by created_at desc), '[]')
    into v_launch_list from public.launch_signups;

  select jsonb_build_object(
           'total', count(*),
           'new', count(*) filter (where status = 'new'),
           'with_licence', count(*) filter (where licence = 'yes'),
           'own_bike', count(*) filter (where bike = 'own'),
           'family_bike', count(*) filter (where bike = 'access'),
           'need_bike', count(*) filter (where bike = 'need'),
           'ready', count(*) filter (where licence = 'yes' and bike in ('own','access')
                                     and phones && array['android','iphone']),
           'smartphone', count(*) filter (where phones && array['android','iphone']),
           'maps_often', count(*) filter (where maps = 'often'),
           'full_time', count(*) filter (where availability = 'full'),
           'part_time', count(*) filter (where availability = 'part'),
           'weekends', count(*) filter (where availability = 'weekends'),
           'non_gambian', count(*) filter (where nationality = 'non_gambian'),
           'whatsapp', count(*) filter (where whatsapp <> 'none'),
           'last_7_days', count(*) filter (where created_at > now() - interval '7 days'))
    into v_riders from public.rider_interest;
  select coalesce(jsonb_agg(jsonb_build_object('area', area, 'riders', n, 'with_bike', b) order by n desc, area), '[]')
    into v_rider_areas
    from (select area, count(*) n, count(*) filter (where bike in ('own','access')) b
            from public.rider_interest group by area) x;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'created_at', created_at, 'name', name, 'phone', phone, 'phone2', phone2,
           'whatsapp', case whatsapp when 'phone1' then phone when 'phone2' then phone2
                                     when 'both' then phone when 'other' then whatsapp_number end,
           'email', email, 'area', area, 'nationality', nationality, 'docs', docs, 'licence', licence,
           'bike', bike, 'bike_papers', bike_papers, 'experience', experience, 'deliveries', deliveries,
           'phones', phones, 'maps', maps, 'availability', availability, 'times', times, 'note', note,
           'status', status, 'contacted_at', contacted_at, 'admin_note', admin_note,
           'sex', sex, 'age_group', age_group)
           order by created_at desc), '[]')
    into v_rider_list from public.rider_interest;

  -- Breakdowns: sex, age group, sign-ups per week (last 12 weeks).
  select coalesce(jsonb_object_agg(k, n), '{}') into v_l_sex
    from (select coalesce(sex, 'not_given') k, count(*) n from public.launch_signups group by 1) x;
  select coalesce(jsonb_object_agg(k, n), '{}') into v_l_age
    from (select coalesce(age_group, 'not_given') k, count(*) n from public.launch_signups group by 1) x;
  select coalesce(jsonb_agg(jsonb_build_object('week', w, 'count', n) order by w), '[]') into v_l_week
    from (select date_trunc('week', created_at at time zone 'Africa/Banjul')::date w, count(*) n
            from public.launch_signups where created_at > now() - interval '12 weeks' group by 1) x;
  select coalesce(jsonb_object_agg(k, n), '{}') into v_r_sex
    from (select coalesce(sex, 'not_given') k, count(*) n from public.rider_interest group by 1) x;
  select coalesce(jsonb_object_agg(k, n), '{}') into v_r_age
    from (select coalesce(age_group, 'not_given') k, count(*) n from public.rider_interest group by 1) x;
  select coalesce(jsonb_agg(jsonb_build_object('week', w, 'count', n) order by w), '[]') into v_r_week
    from (select date_trunc('week', created_at at time zone 'Africa/Banjul')::date w, count(*) n
            from public.rider_interest where created_at > now() - interval '12 weeks' group by 1) x;

  return jsonb_build_object(
    'launch', v_launch || jsonb_build_object('areas', v_launch_areas, 'list', v_launch_list,
                                             'sex', v_l_sex, 'age', v_l_age, 'weeks', v_l_week),
    'riders', v_riders || jsonb_build_object('areas', v_rider_areas, 'list', v_rider_list,
                                             'sex', v_r_sex, 'age', v_r_age, 'weeks', v_r_week));
end;
$$;
revoke all on function public.dispatch_signups() from public, anon;
grant execute on function public.dispatch_signups() to authenticated;

commit;

notify pgrst, 'reload schema';
