-- SQL 057: phone numbers from every country on the website forms.
-- A Gambian number has 7 or 9 digits. Other countries come with their code (+254712345678) and have no fixed length.
-- Safe to run twice. Nothing that is already saved is changed.
begin;

-- One way to write a number: '+220872874494', '+254712345678'. Null = not a phone number.
create or replace function public.spectrum_clean_phone(p text)
returns text language sql immutable set search_path = '' as $$
  with a as (select regexp_replace(regexp_replace(coalesce(p, ''), '[^0-9+]', '', 'g'), '^00', '+') as v),
       b as (select left(v, 1) = '+' as plus, replace(v, '+', '') as d from a)
  select case
    when plus and left(d, 3) = '220' then case when length(d) in (10, 12) then '+' || d end
    when plus then case when length(d) between 6 and 15 and left(d, 1) <> '0' then '+' || d end
    when length(d) in (7, 9) then '+220' || d
    when length(d) in (10, 12) and left(d, 3) = '220' then '+' || d
  end from b;
$$;
revoke all on function public.spectrum_clean_phone(text) from public, anon, authenticated;

-- For comparing numbers: without the code 220, so that 7-digit numbers also match.
create or replace function public.spectrum_phone9(p text)
returns text language sql immutable set search_path = '' as $$
  select nullif(right(regexp_replace(regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g'), '^(00)?220(\d{7}|\d{9})$', '\2'), 9), '');
$$;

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
  v_age text := case when p_age in ('under18', '18-24', '25-34', '35-44', '45-54', '55+') then p_age end;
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
    v_phone := public.spectrum_clean_phone(p_phone);
    if v_phone is null then
      return jsonb_build_object('ok', false, 'message', 'Please check your phone number. A Gambian number has 7 or 9 digits; for another country, choose its code.');
    end if;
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

create or replace function public.public_rider_interest(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(regexp_replace(btrim(coalesce(p->>'name', '')), '\s+', ' ', 'g'), 80), '');
  v_d1 text := regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g');
  v_d2 text := regexp_replace(coalesce(p->>'phone2', ''), '[^0-9]', '', 'g');
  v_p1 text := public.spectrum_clean_phone(p->>'phone');
  v_p2 text := public.spectrum_clean_phone(p->>'phone2');
  v_pw text := public.spectrum_clean_phone(p->>'whatsapp_number');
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
  if v_d1 = '' then return jsonb_build_object('ok', false, 'message', 'Please enter your phone number.'); end if;
  if v_p1 is null then
    return jsonb_build_object('ok', false, 'message', 'Please check your phone number. A Gambian number has 7 or 9 digits; for another country, choose its code.');
  end if;
  if v_d2 <> '' and v_p2 is null then
    return jsonb_build_object('ok', false, 'message', 'Please check the second number – or leave it empty.');
  end if;
  if v_p2 = v_p1 then
    return jsonb_build_object('ok', false, 'message', 'The second number is the same as the first – please leave it empty.');
  end if;
  if v_wa not in ('phone1', 'phone2', 'both', 'other', 'none') or (v_wa in ('phone2', 'both') and v_d2 = '') then
    return jsonb_build_object('ok', false, 'message', 'Please answer: which number is on WhatsApp?');
  end if;
  if v_wa = 'other' and v_pw is null then
    return jsonb_build_object('ok', false, 'message', 'Please check your WhatsApp number.');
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
  values (v_name, v_p1, v_p2, v_wa,
          case when v_wa = 'other' then v_pw end, v_email, v_area,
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

commit;

select 'SQL 057 done: phone numbers from every country' as result;
