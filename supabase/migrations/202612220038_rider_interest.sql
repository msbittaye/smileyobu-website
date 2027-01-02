-- SmileYobu · SQL 038: pre-launch rider applications from smileyobu.com (#apply).
-- The website (no login) can only ADD an application through one checked function; nobody can read the
-- list from the website. Run the top part in the SQL Editor (down to "notify pgrst"). Safe to run again –
-- also if you ran the first version of this file (it converts the table to the new questions).
-- The list and the statistics: see the queries at the bottom (save them as snippets).

begin;

create table if not exists public.rider_interest (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  name text not null,
  phone text not null,                -- +220 and 9 digits
  phone2 text,                        -- optional second number
  whatsapp text not null default 'none', -- phone1 | phone2 | both | other | none
  whatsapp_number text,               -- when whatsapp = other
  email text,
  area text not null,
  area_is_other boolean not null default false,
  nationality text not null,          -- gambian | non_gambian
  docs text[] not null default '{}',  -- id | residence | work_permit (what they have now)
  licence text not null,              -- yes | applied | no
  bike text not null,                 -- own | access | need
  bike_papers text,                   -- yes | expired | no (only for own / access)
  experience text not null,           -- lt1 | 1to3 | gt3
  deliveries text[] not null default '{}', -- app | company | own | no
  phones text[] not null default '{}',     -- android | iphone | simple | none
  maps text,                          -- often | little | learn (finding addresses with a map app)
  availability text not null,         -- full | part | weekends
  times text[] not null default '{}', -- morning | afternoon | evening
  note text,
  status text not null default 'new', -- for you: new | contacted | met | invited | not_now
  contacted_at timestamptz,
  admin_note text
);

-- Convert the table from the first version of this file (22 Dec morning), if it was run.
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rider_interest'
             and column_name = 'whatsapp' and data_type = 'boolean') then
    alter table public.rider_interest alter column whatsapp drop default;
    alter table public.rider_interest alter column whatsapp type text using case when whatsapp then 'phone1' else 'none' end;
    alter table public.rider_interest alter column whatsapp set default 'none';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rider_interest'
             and column_name = 'deliveries' and data_type = 'text') then
    alter table public.rider_interest alter column deliveries type text[]
      using array[case deliveries when 'business' then 'company' else deliveries end];
    alter table public.rider_interest alter column deliveries set default '{}';
  end if;
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rider_interest'
             and column_name = 'smartphone') then
    alter table public.rider_interest rename column smartphone to phones;
    alter table public.rider_interest alter column phones type text[] using array[phones];
    alter table public.rider_interest alter column phones set default '{}';
  end if;
end $$;
alter table public.rider_interest add column if not exists phone2 text;
alter table public.rider_interest add column if not exists whatsapp_number text;
alter table public.rider_interest add column if not exists maps text;
create unique index if not exists rider_interest_phone_uidx on public.rider_interest (phone);
alter table public.rider_interest enable row level security;   -- no policies: not readable from phones or the website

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
                                          maps, availability, times, note)
  values (v_name, '+220' || v_d1, case when v_d2 <> '' then '+220' || v_d2 end, v_wa,
          case when v_wa = 'other' then '+220' || v_dw end, v_email, v_area,
          coalesce((p->>'area_other')::boolean, false), p->>'nationality', v_docs, p->>'licence', p->>'bike',
          case when p->>'bike' in ('own', 'access') then v_papers end, p->>'experience', v_deliv, v_phones,
          p->>'maps', p->>'availability', v_times, nullif(left(btrim(coalesce(p->>'note', '')), 500), ''))
  on conflict (phone) do update
     set name = excluded.name, phone2 = excluded.phone2, whatsapp = excluded.whatsapp,
         whatsapp_number = excluded.whatsapp_number, email = coalesce(excluded.email, r.email),
         area = excluded.area, area_is_other = excluded.area_is_other, nationality = excluded.nationality,
         docs = excluded.docs, licence = excluded.licence, bike = excluded.bike, bike_papers = excluded.bike_papers,
         experience = excluded.experience, deliveries = excluded.deliveries, phones = excluded.phones,
         maps = excluded.maps, availability = excluded.availability, times = excluded.times,
         note = coalesce(excluded.note, r.note), updated_at = now()
  returning (xmax = 0) into v_new;

  return jsonb_build_object('ok', true, 'message',
    case when v_new then format('Thank you, %s! We have your application and will contact you before launch.', v_name)
         else format('Thank you, %s! We have updated your application.', v_name) end);
end;
$$;
revoke all on function public.public_rider_interest(jsonb) from public;
grant execute on function public.public_rider_interest(jsonb) to anon, authenticated;

commit;

notify pgrst, 'reload schema';   -- the website sees the new function straight away


-- ═════ 1. THE LIST (newest first) ═════
select created_at::date as applied, status, name, phone, phone2,
       case whatsapp when 'phone1' then phone when 'phone2' then phone2 when 'both' then 'both numbers'
                     when 'other' then whatsapp_number else 'no WhatsApp – call/SMS' end as whatsapp,
       area, case nationality when 'gambian' then 'Gambian' else 'Non-Gambian' end as nationality,
       array_to_string(docs, ', ') as documents, licence,
       case bike when 'own' then 'Own bike' when 'access' then 'Family/friend''s bike' else 'Needs a bike' end as bike,
       bike_papers, experience, array_to_string(deliveries, ', ') as deliveries, array_to_string(phones, ', ') as phones,
       maps, availability, array_to_string(times, ', ') as times, note
  from public.rider_interest order by created_at desc;


-- ═════ 2. THE STATISTICS ═════
select count(*)                                                   as applications,
       count(*) filter (where licence = 'yes')                     as with_licence,
       count(*) filter (where bike = 'own')                        as own_bike,
       count(*) filter (where bike = 'access')                     as family_friend_bike,
       count(*) filter (where bike = 'need')                       as need_a_bike,
       count(*) filter (where bike in ('own','access') and bike_papers = 'yes') as bike_papers_ok,
       count(*) filter (where licence = 'yes' and bike in ('own','access')
                        and (phones && array['android','iphone'])) as ready_to_ride,
       count(*) filter (where phones && array['android','iphone']) as smartphone,
       count(*) filter (where 'none' = any(phones))                as no_smartphone,
       count(*) filter (where maps = 'often')                      as maps_often,
       count(*) filter (where availability = 'full')               as full_time,
       count(*) filter (where availability = 'part')               as part_time,
       count(*) filter (where availability = 'weekends')           as weekends,
       count(*) filter (where nationality = 'non_gambian')         as non_gambian,
       count(*) filter (where not ('no' = any(deliveries)))        as delivery_experience,
       count(*) filter (where whatsapp <> 'none')                  as on_whatsapp,
       count(*) filter (where created_at > now() - interval '7 days') as last_7_days
  from public.rider_interest;

-- Where the riders live (most first).
select area, count(*) as riders,
       count(*) filter (where bike in ('own','access')) as with_bike,
       count(*) filter (where licence = 'yes') as with_licence
  from public.rider_interest group by area order by 2 desc;


-- ═════ 3. MARK A RIDER AS CONTACTED (change the phone number and the status) ═════
-- update public.rider_interest set status = 'contacted', contacted_at = now(), admin_note = 'Called, meeting on Monday'
--  where phone = '+220XXXXXXXXX';
