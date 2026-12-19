-- SmileYobu · SQL 036: "Get notified at launch" sign-ups from smileyobu.com.
-- The website (no login) can only ADD a sign-up through one checked function; nobody can read
-- the list from the website. See the list with the query at the bottom. Safe to run again.

begin;

create table if not exists public.launch_signups (
  id bigint generated always as identity primary key,
  name text,
  contact text not null,              -- phone number or email
  wants_send boolean not null default true,
  wants_ride boolean not null default false,
  created_at timestamptz not null default now(),
  notified_at timestamptz
);
create unique index if not exists launch_signups_contact_uidx on public.launch_signups (lower(contact));
alter table public.launch_signups enable row level security;   -- no policies: not readable from phones or the website

create or replace function public.public_launch_signup(p_name text, p_contact text, p_send boolean, p_ride boolean, p_trap text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_contact text := lower(btrim(coalesce(p_contact, '')));
  v_digits text := regexp_replace(v_contact, '[^0-9]', '', 'g');
begin
  -- Hidden field that people never fill in, only robots.
  if coalesce(p_trap, '') <> '' then return jsonb_build_object('ok', true); end if;
  -- Gambian number (7 or 9 digits, with or without 220) or an email address.
  if v_contact ~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' then
    null;
  elsif length(v_digits) in (7, 9) or (left(v_digits, 3) = '220' and length(v_digits) in (10, 12)) then
    v_contact := '+220' || case when left(v_digits, 3) = '220' and length(v_digits) in (10, 12) then substr(v_digits, 4) else v_digits end;
  else
    return jsonb_build_object('ok', false, 'message', 'Please enter a Gambian phone number or an email address.');
  end if;
  -- Simple protection against floods.
  if (select count(*) from public.launch_signups where created_at > now() - interval '1 hour') > 300 then
    return jsonb_build_object('ok', false, 'message', 'Please try again later.');
  end if;
  insert into public.launch_signups (name, contact, wants_send, wants_ride)
  values (nullif(left(btrim(coalesce(p_name, '')), 80), ''), v_contact, coalesce(p_send, true), coalesce(p_ride, false))
  on conflict (lower(contact)) do update
     set name = coalesce(excluded.name, public.launch_signups.name),
         wants_send = public.launch_signups.wants_send or excluded.wants_send,
         wants_ride = public.launch_signups.wants_ride or excluded.wants_ride;
  return jsonb_build_object('ok', true, 'message', 'Thank you! We will let you know when SmileYobu launches.');
end;
$$;
revoke all on function public.public_launch_signup(text, text, boolean, boolean, text) from public;
grant execute on function public.public_launch_signup(text, text, boolean, boolean, text) to anon, authenticated;

commit;

-- The list (run any time in the SQL Editor):
select created_at::date as signed_up, name, contact,
       case when wants_ride and wants_send then 'send + ride' when wants_ride then 'ride' else 'send' end as interested_in
  from public.launch_signups order by created_at desc;
