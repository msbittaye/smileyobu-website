-- SmileYobu · SQL 043: motorbike condition + "head start" from the website rider form.
-- (1) Website rider form and in-app application ask the motorbike's condition (own / family or friend's bike);
--     the app also asks to confirm brakes, lights, tyres, horn and mirrors work; expired insurance is refused.
-- (2) A rider who filled in the website form gets the app application filled in (same phone or email).
-- (3) Dispatch sees "Also applied on the website" on in-app applications.
-- Needs SQL 038–041 first. Run once in the SQL Editor. Safe to run again.

begin;

alter table public.rider_interest add column if not exists bike_condition text;      -- good | small_repairs | big_repairs
alter table public.rider_applications
  add column if not exists bike_condition text,
  add column if not exists bike_checks_confirmed boolean not null default false;

-- Last 9 digits of a Gambian number (+220 / 00220 / spaces removed).
create or replace function public.spectrum_phone9(p text)
returns text language sql immutable set search_path = '' as $$
  select nullif(right(regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g'), 9), '');
$$;

-- The latest website application with this phone (first or second number) or email.
create or replace function public.spectrum_website_rider_match(p_phone text, p_email text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select to_jsonb(r) - 'admin_note' - 'status' - 'contacted_at'
    from public.rider_interest r
   where (public.spectrum_phone9(p_phone) is not null
          and public.spectrum_phone9(p_phone) in (public.spectrum_phone9(r.phone), public.spectrum_phone9(r.phone2)))
      or (nullif(lower(btrim(p_email)), '') is not null and lower(r.email) = lower(btrim(p_email)))
   order by r.updated_at desc limit 1;
$$;
revoke all on function public.spectrum_website_rider_match(text, text) from public, anon, authenticated;

-- App: "Did I already apply on the website?" – matched on the account's phone or email.
create or replace function public.my_website_rider_interest()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_phone text; v_email text;
begin
  if auth.uid() is null then return null; end if;
  select phone into v_phone from public.profiles where id = auth.uid();
  select email into v_email from auth.users where id = auth.uid();
  return public.spectrum_website_rider_match(v_phone, v_email);
end;
$$;
revoke all on function public.my_website_rider_interest() from public, anon;
grant execute on function public.my_website_rider_interest() to authenticated;

-- Website rider form: saves the motorbike condition.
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
  v_cond text := case when p->>'bike_condition' in ('good', 'small_repairs', 'big_repairs') then p->>'bike_condition' end;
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
  if p->>'bike' in ('own', 'access') and v_cond is null then
    return jsonb_build_object('ok', false, 'message', 'Please answer: what condition is the motorbike in?');
  end if;
  if (select count(*) from public.rider_interest where updated_at > now() - interval '1 hour') > 200 then
    return jsonb_build_object('ok', false, 'message', 'Please try again later.');
  end if;

  -- Same (first) phone again: update that application (keep your status and notes).
  insert into public.rider_interest as r (name, phone, phone2, whatsapp, whatsapp_number, email, area, area_is_other,
                                          nationality, docs, licence, bike, bike_papers, experience, deliveries, phones,
                                          maps, availability, times, note, sex, age_group, bike_condition)
  values (v_name, '+220' || v_d1, case when v_d2 <> '' then '+220' || v_d2 end, v_wa,
          case when v_wa = 'other' then '+220' || v_dw end, v_email, v_area,
          coalesce((p->>'area_other')::boolean, false), p->>'nationality', v_docs, p->>'licence', p->>'bike',
          case when p->>'bike' in ('own', 'access') then v_papers end, p->>'experience', v_deliv, v_phones,
          p->>'maps', p->>'availability', v_times, nullif(left(btrim(coalesce(p->>'note', '')), 500), ''), v_sex, v_age, case when p->>'bike' in ('own', 'access') then v_cond end)
  on conflict (phone) do update
     set name = excluded.name, phone2 = excluded.phone2, whatsapp = excluded.whatsapp,
         whatsapp_number = excluded.whatsapp_number, email = coalesce(excluded.email, r.email),
         area = excluded.area, area_is_other = excluded.area_is_other, nationality = excluded.nationality,
         docs = excluded.docs, licence = excluded.licence, bike = excluded.bike, bike_papers = excluded.bike_papers,
         experience = excluded.experience, deliveries = excluded.deliveries, phones = excluded.phones,
         maps = excluded.maps, availability = excluded.availability, times = excluded.times,
         note = coalesce(excluded.note, r.note), sex = coalesce(excluded.sex, r.sex),
         age_group = coalesce(excluded.age_group, r.age_group), bike_condition = excluded.bike_condition, updated_at = now()
  returning (xmax = 0) into v_new;

  return jsonb_build_object('ok', true, 'message',
    case when v_new then format('Thank you, %s! We have your application and will contact you before launch.', v_name)
         else format('Thank you, %s! We have updated your application.', v_name) end);
end;
$$;
revoke all on function public.public_rider_interest(jsonb) from public;
grant execute on function public.public_rider_interest(jsonb) to anon, authenticated;

-- Dispatch "Website sign-ups": condition in the list and in the numbers.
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
           'bike_good', count(*) filter (where bike in ('own','access') and bike_condition = 'good'),
           'bike_repairs', count(*) filter (where bike in ('own','access') and bike_condition in ('small_repairs','big_repairs')),
           'ready', count(*) filter (where licence = 'yes' and bike in ('own','access')
                                     and coalesce(bike_condition, 'good') = 'good'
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
           'sex', sex, 'age_group', age_group, 'bike_condition', bike_condition)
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

-- In-app application: condition + safety checks.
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
    guarantor_relationship = nullif(btrim(p->>'guarantor_relationship'), ''),
    payout_bank = nullif(btrim(p->>'payout_bank'), ''), payout_bban = nullif(btrim(p->>'payout_bban'), ''),
    payout_method = nullif(p->>'payout_method', ''), payout_name = nullif(btrim(p->>'payout_name'), ''),
    payout_number = nullif(btrim(p->>'payout_number'), ''),
    own_motorbike = coalesce((p->>'own_motorbike')::boolean, false),
    bike_plate = nullif(upper(btrim(p->>'bike_plate')), ''), bike_model = nullif(btrim(p->>'bike_model'), ''),
    bike_colour = nullif(btrim(p->>'bike_colour'), ''), bike_photo_path = nullif(p->>'bike_photo_path', ''),
    bike_insurance_expiry = nullif(p->>'bike_insurance_expiry', '')::date,
    bike_insurance_photo_path = nullif(p->>'bike_insurance_photo_path', ''),
    bike_road_licence_expiry = nullif(p->>'bike_road_licence_expiry', '')::date,
    terms_accepted = coalesce((p->>'terms_accepted')::boolean, false),
    nationality = case when p->>'nationality' in ('Gambian', 'Non-Gambian') then p->>'nationality' end,
    work_permit_number = nullif(upper(btrim(p->>'work_permit_number')), ''),
    work_permit_expiry = nullif(p->>'work_permit_expiry', '')::date,
    work_permit_path = nullif(p->>'work_permit_path', ''),
    bike_condition = case when p->>'bike_condition' in ('good', 'small_repairs', 'big_repairs') then p->>'bike_condition' end,
    bike_checks_confirmed = coalesce((p->>'bike_checks_confirmed')::boolean, false),
    updated_at = now()
  where user_id = auth.uid();
  return public.my_rider_application();
end;
$$;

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
  elsif a.date_of_birth > current_date - interval '18 years' then raise exception 'You must be at least 18 years old to apply'; end if;
  if a.phone is null or a.address is null then v_missing := v_missing || 'phone and address'::text; end if;
  if a.face_photo_path is null then v_missing := v_missing || 'photo of yourself'::text; end if;
  if a.id_type is null or a.id_number is null or a.id_front_path is null then v_missing := v_missing || 'identity document'::text; end if;
  if a.id_type = 'Other' and a.id_type_other is null then v_missing := v_missing || 'name of the identity document'::text; end if;
  -- Nationality; non-Gambians: residence permit (non-Gambian ID card) and a valid work permit (passport not needed).
  if a.nationality is null then v_missing := v_missing || 'nationality'::text; end if;
  if a.nationality = 'Non-Gambian' then
    if coalesce(a.id_type, '') <> 'Residence permit' then
      v_missing := v_missing || 'residence permit (non-Gambian ID card)'::text;
    end if;
    if a.work_permit_number is null or a.work_permit_expiry is null or a.work_permit_path is null then
      v_missing := v_missing || 'work permit'::text;
    end if;
    if a.work_permit_expiry is not null and a.work_permit_expiry < current_date then
      raise exception 'Your work permit has expired';
    end if;
  end if;
  if a.licence_number is null or a.licence_expiry is null or a.licence_photo_path is null then v_missing := v_missing || 'driving licence'::text; end if;
  if a.licence_expiry is not null and a.licence_expiry < current_date then raise exception 'Your driving licence has expired'; end if;
  if not a.licence_valid_confirmed then v_missing := v_missing || 'confirmation that your licence is valid'::text; end if;
  if a.emergency_name is null or a.emergency_phone is null then v_missing := v_missing || 'emergency contact'::text; end if;
  if a.payout_method is null or a.payout_number is null then v_missing := v_missing || 'where to pay your earnings'::text; end if;
  if a.payout_method = 'Bank account' and (a.payout_bank is null or a.payout_bban is null or a.payout_name is null) then
    v_missing := v_missing || 'bank, BBAN and account holder name'::text;
  end if;
  if a.own_motorbike and (a.bike_plate is null or a.bike_photo_path is null or a.bike_insurance_expiry is null) then
    v_missing := v_missing || 'motorbike details'::text;
  end if;
  if a.own_motorbike and a.bike_condition is null then v_missing := v_missing || 'condition of the motorbike'::text; end if;
  if a.own_motorbike and not a.bike_checks_confirmed then
    v_missing := v_missing || 'confirmation that the brakes, lights, tyres, horn and mirrors work'::text;
  end if;
  if a.own_motorbike and a.bike_insurance_expiry is not null and a.bike_insurance_expiry < current_date then
    raise exception 'The motorbike insurance has expired';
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

revoke all on function public.save_rider_application(jsonb) from public, anon;
revoke all on function public.submit_rider_application() from public, anon;
grant execute on function public.save_rider_application(jsonb) to authenticated;
grant execute on function public.submit_rider_application() to authenticated;

-- Dispatch → Applications: "Also applied on the website".
create or replace function public.rider_applications_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := public.spectrum_require_dispatch();
begin
  return coalesce((select jsonb_agg(to_jsonb(a) || jsonb_build_object('email', u.email,
                       'website', public.spectrum_website_rider_match(a.phone, u.email))
                     order by case a.status when 'submitted' then 0 when 'changes_requested' then 1 else 2 end,
                              coalesce(a.submitted_at, a.updated_at) desc)
                     from public.rider_applications a
                     join auth.users u on u.id = a.user_id
                    where a.status <> 'draft'), '[]'::jsonb);
end;
$$;
revoke all on function public.rider_applications_list() from public, anon;
grant execute on function public.rider_applications_list() to authenticated;

commit;

notify pgrst, 'reload schema';
