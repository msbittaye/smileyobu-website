-- SmileYobu · SQL 037 (complete – works with or without SQL 036): launch sign-ups – "Where do you live?" (optional) and at least one choice
-- (send parcels and/or become a rider). Run once in the SQL Editor. Safe to run again.
-- The list and the statistics: see the two queries at the bottom (save them as snippets).

begin;

-- The sign-up table (also created here, in case SQL 036 was not run in this project).
create table if not exists public.launch_signups (
  id bigint generated always as identity primary key,
  name text,
  phone text,
  email text,
  wants_send boolean not null default false,
  wants_ride boolean not null default false,
  created_at timestamptz not null default now(),
  notified_at timestamptz
);
alter table public.launch_signups add column if not exists phone text;
alter table public.launch_signups add column if not exists email text;
create unique index if not exists launch_signups_phone_uidx on public.launch_signups (phone) where phone is not null;
create unique index if not exists launch_signups_email_uidx on public.launch_signups (email) where email is not null;
alter table public.launch_signups enable row level security;   -- no policies: not readable from phones or the website
drop function if exists public.public_launch_signup(text, text, boolean, boolean, text);

alter table public.launch_signups add column if not exists area text;               -- settlement name
alter table public.launch_signups add column if not exists area_is_other boolean not null default false;  -- typed by hand ("Other")

drop function if exists public.public_launch_signup(text, text, text, boolean, boolean, text);

create or replace function public.public_launch_signup(p_name text, p_phone text, p_email text,
                                                       p_send boolean, p_ride boolean, p_trap text,
                                                       p_area text default null, p_area_other boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g'), 80), '');
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_phone text;
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  v_area text := nullif(left(regexp_replace(btrim(coalesce(p_area, '')), '\s+', ' ', 'g'), 60), '');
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
    insert into public.launch_signups (name, phone, email, wants_send, wants_ride, area, area_is_other)
    values (v_name, v_phone, v_email, coalesce(p_send, false), coalesce(p_ride, false),
            v_area, v_area is not null and coalesce(p_area_other, false));
  else
    update public.launch_signups
       set name = v_name,
           phone = coalesce(phone, v_phone),
           email = coalesce(email, v_email),
           wants_send = wants_send or coalesce(p_send, false),
           wants_ride = wants_ride or coalesce(p_ride, false),
           area = coalesce(v_area, area),
           area_is_other = case when v_area is null then area_is_other else coalesce(p_area_other, false) end
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'message', format('Thank you, %s! We will let you know when SmileYobu launches.', v_name));
exception when unique_violation then
  return jsonb_build_object('ok', true, 'message', 'Thank you! You are already on the list.');
end;
$$;
revoke all on function public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean) from public;
grant execute on function public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean) to anon, authenticated;

commit;

notify pgrst, 'reload schema';   -- the website sees the new version straight away


-- ═════ 1. THE LIST (newest first) ═════
select created_at::date as signed_up, name, phone, email,
       case when wants_send and wants_ride then 'Both' when wants_ride then 'Rider' else 'Customer' end as wants,
       coalesce(area, '–') || case when area_is_other then ' (typed)' else '' end as lives_in
  from public.launch_signups order by created_at desc;


-- ═════ 2. THE STATISTICS ═════
-- Totals: customers only, riders only, both.
select count(*)                                              as total,
       count(*) filter (where wants_send and not wants_ride) as customers_only,
       count(*) filter (where wants_ride and not wants_send) as riders_only,
       count(*) filter (where wants_send and wants_ride)     as both,
       count(*) filter (where wants_send)                    as all_who_want_to_send,
       count(*) filter (where wants_ride)                    as all_who_want_to_ride,
       count(*) filter (where created_at > now() - interval '7 days') as last_7_days
  from public.launch_signups;

-- Where they live (most first).
select coalesce(area, 'Not given') as lives_in, count(*) as people,
       count(*) filter (where wants_send) as send, count(*) filter (where wants_ride) as ride
  from public.launch_signups group by 1 order by 2 desc;

-- Sign-ups per day.
select created_at::date as day, count(*) as sign_ups from public.launch_signups group by 1 order by 1 desc;
