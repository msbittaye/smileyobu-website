-- SmileYobu · SQL 038: pre-launch rider applications from smileyobu.com (#apply).
-- The website (no login) can only ADD an application through one checked function; nobody can read the
-- list from the website. Run the top part once in the SQL Editor (down to "notify pgrst"). Safe to run again.
-- The list and the statistics: see the queries at the bottom (save them as snippets).

begin;

create table if not exists public.rider_interest (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  name text not null,
  phone text not null,              -- +220 and 9 digits
  whatsapp boolean not null default false,
  email text,
  area text not null,
  area_is_other boolean not null default false,
  nationality text not null,        -- gambian | non_gambian
  docs text[] not null default '{}',-- id | residence | work_permit (what they have now)
  licence text not null,            -- yes | applied | no
  bike text not null,               -- own | access | need
  bike_papers text,                 -- yes | expired | no (only for own / access)
  experience text not null,         -- lt1 | 1to3 | gt3
  deliveries text not null,         -- app | business | no
  smartphone text not null,         -- android | iphone | none
  availability text not null,       -- full | part | weekends
  times text[] not null default '{}', -- morning | afternoon | evening
  note text,
  status text not null default 'new', -- for you: new | contacted | met | invited | not_now
  contacted_at timestamptz,
  admin_note text
);
create unique index if not exists rider_interest_phone_uidx on public.rider_interest (phone);
alter table public.rider_interest enable row level security;   -- no policies: not readable from phones or the website

create or replace function public.public_rider_interest(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(regexp_replace(btrim(coalesce(p->>'name', '')), '\s+', ' ', 'g'), 80), '');
  v_digits text := regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g');
  v_email text := nullif(lower(btrim(coalesce(p->>'email', ''))), '');
  v_area text := nullif(left(regexp_replace(btrim(coalesce(p->>'area', '')), '\s+', ' ', 'g'), 60), '');
  v_docs text[];
  v_times text[];
  v_papers text := nullif(p->>'bike_papers', '');
  v_new boolean;
begin
  if coalesce(p->>'trap', '') <> '' then return jsonb_build_object('ok', true); end if;   -- robots only
  if v_name is null or v_name !~ '\S+\s+\S+' then
    return jsonb_build_object('ok', false, 'message', 'Please enter your full name (first name and surname).');
  end if;
  if left(v_digits, 3) = '220' and length(v_digits) = 12 then v_digits := substr(v_digits, 4); end if;
  if length(v_digits) <> 9 then
    return jsonb_build_object('ok', false, 'message', 'Please enter your phone number – 9 digits, e.g. 87x xxx xxx.');
  end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' then
    return jsonb_build_object('ok', false, 'message', 'Please enter a valid email address, or leave it empty.');
  end if;
  if v_area is null then return jsonb_build_object('ok', false, 'message', 'Please tell us where you live.'); end if;
  if coalesce((p->>'adult')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'message', 'Riders must be 18 years or older.');
  end if;
  if coalesce((p->>'consent')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'message', 'Please tick the last box so we may contact you.');
  end if;
  if coalesce(p->>'nationality', '') not in ('gambian', 'non_gambian')
     or coalesce(p->>'licence', '') not in ('yes', 'applied', 'no')
     or coalesce(p->>'bike', '') not in ('own', 'access', 'need')
     or coalesce(p->>'experience', '') not in ('lt1', '1to3', 'gt3')
     or coalesce(p->>'deliveries', '') not in ('app', 'business', 'no')
     or coalesce(p->>'smartphone', '') not in ('android', 'iphone', 'none')
     or coalesce(p->>'availability', '') not in ('full', 'part', 'weekends')
     or (v_papers is not null and v_papers not in ('yes', 'expired', 'no')) then
    return jsonb_build_object('ok', false, 'message', 'Please answer every question in the form.');
  end if;
  select coalesce(array_agg(distinct x), '{}') into v_docs
    from jsonb_array_elements_text(coalesce(p->'docs', '[]'::jsonb)) x where x in ('id', 'residence', 'work_permit');
  select coalesce(array_agg(distinct x), '{}') into v_times
    from jsonb_array_elements_text(coalesce(p->'times', '[]'::jsonb)) x where x in ('morning', 'afternoon', 'evening');
  if cardinality(v_times) = 0 then
    return jsonb_build_object('ok', false, 'message', 'Please tick at least one time that suits you.');
  end if;
  if (select count(*) from public.rider_interest where updated_at > now() - interval '1 hour') > 200 then
    return jsonb_build_object('ok', false, 'message', 'Please try again later.');
  end if;

  -- Same phone again: update that application (keep your status and notes).
  insert into public.rider_interest as r (name, phone, whatsapp, email, area, area_is_other, nationality, docs, licence, bike,
                                          bike_papers, experience, deliveries, smartphone, availability, times, note)
  values (v_name, '+220' || v_digits, coalesce((p->>'whatsapp')::boolean, false), v_email, v_area,
          coalesce((p->>'area_other')::boolean, false), p->>'nationality', v_docs, p->>'licence', p->>'bike',
          case when p->>'bike' in ('own', 'access') then v_papers end, p->>'experience', p->>'deliveries',
          p->>'smartphone', p->>'availability', v_times, nullif(left(btrim(coalesce(p->>'note', '')), 500), ''))
  on conflict (phone) do update
     set name = excluded.name, whatsapp = excluded.whatsapp, email = coalesce(excluded.email, r.email),
         area = excluded.area, area_is_other = excluded.area_is_other, nationality = excluded.nationality,
         docs = excluded.docs, licence = excluded.licence, bike = excluded.bike, bike_papers = excluded.bike_papers,
         experience = excluded.experience, deliveries = excluded.deliveries, smartphone = excluded.smartphone,
         availability = excluded.availability, times = excluded.times, note = coalesce(excluded.note, r.note),
         updated_at = now()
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
select created_at::date as applied, status, name, phone,
       case when whatsapp then 'yes' else '' end as whatsapp, area,
       case nationality when 'gambian' then 'Gambian' else 'Non-Gambian' end as nationality,
       array_to_string(docs, ', ') as documents, licence,
       case bike when 'own' then 'Own bike' when 'access' then 'Can borrow' else 'Needs a bike' end as bike,
       bike_papers, experience, deliveries, smartphone, availability, array_to_string(times, ', ') as times, note
  from public.rider_interest order by created_at desc;


-- ═════ 2. THE STATISTICS ═════
select count(*)                                                   as applications,
       count(*) filter (where licence = 'yes')                     as with_licence,
       count(*) filter (where bike = 'own')                        as own_bike,
       count(*) filter (where bike = 'access')                     as can_borrow_bike,
       count(*) filter (where bike = 'need')                       as need_a_bike,
       count(*) filter (where bike in ('own','access') and bike_papers = 'yes') as bike_papers_ok,
       count(*) filter (where licence = 'yes' and bike in ('own','access') and smartphone <> 'none') as ready_to_ride,
       count(*) filter (where availability = 'full')               as full_time,
       count(*) filter (where availability = 'part')               as part_time,
       count(*) filter (where availability = 'weekends')           as weekends,
       count(*) filter (where nationality = 'non_gambian')         as non_gambian,
       count(*) filter (where smartphone = 'none')                 as no_smartphone,
       count(*) filter (where deliveries <> 'no')                  as delivery_experience,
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
