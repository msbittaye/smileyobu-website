-- SmileYobu · SQL 036: "Get notified at launch" sign-ups from smileyobu.com.
-- Name required; phone and email are separate – at least one of them. The website (no login) can only
-- ADD a sign-up through one checked function; nobody can read the list from the website.
-- See the list with the query at the bottom. Safe to run again (also if an earlier version was run).

begin;

create table if not exists public.launch_signups (
  id bigint generated always as identity primary key,
  name text,
  wants_send boolean not null default false,
  wants_ride boolean not null default false,
  created_at timestamptz not null default now(),
  notified_at timestamptz
);
alter table public.launch_signups add column if not exists phone text;
alter table public.launch_signups add column if not exists email text;
-- From the first version (one "contact" field): keep it, but no longer required.
alter table public.launch_signups add column if not exists contact text;
alter table public.launch_signups alter column contact drop not null;
drop index if exists public.launch_signups_contact_uidx;
update public.launch_signups set email = lower(contact) where email is null and phone is null and contact like '%@%';
update public.launch_signups set phone = contact where email is null and phone is null and contact is not null;
create unique index if not exists launch_signups_phone_uidx on public.launch_signups (phone) where phone is not null;
create unique index if not exists launch_signups_email_uidx on public.launch_signups (email) where email is not null;
alter table public.launch_signups enable row level security;   -- no policies: not readable from phones or the website

drop function if exists public.public_launch_signup(text, text, boolean, boolean, text);

create or replace function public.public_launch_signup(p_name text, p_phone text, p_email text,
                                                       p_send boolean, p_ride boolean, p_trap text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(btrim(coalesce(p_name, '')), 80), '');
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_phone text;
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  v_id bigint;
begin
  if coalesce(p_trap, '') <> '' then return jsonb_build_object('ok', true); end if;   -- robots only
  if v_name is null then return jsonb_build_object('ok', false, 'message', 'Please enter your name.'); end if;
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
    insert into public.launch_signups (name, phone, email, wants_send, wants_ride)
    values (v_name, v_phone, v_email, coalesce(p_send, false), coalesce(p_ride, false));
  else
    update public.launch_signups
       set name = v_name,
           phone = coalesce(phone, v_phone),
           email = coalesce(email, v_email),
           wants_send = wants_send or coalesce(p_send, false),
           wants_ride = wants_ride or coalesce(p_ride, false)
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'message', format('Thank you, %s! We will let you know when SmileYobu launches.', v_name));
exception when unique_violation then
  return jsonb_build_object('ok', true, 'message', 'Thank you! You are already on the list.');
end;
$$;
revoke all on function public.public_launch_signup(text, text, text, boolean, boolean, text) from public;
grant execute on function public.public_launch_signup(text, text, text, boolean, boolean, text) to anon, authenticated;

commit;

-- Tell the website's connection about the new function straight away.
notify pgrst, 'reload schema';

-- The list (run any time in the SQL Editor):
select created_at::date as signed_up, name, phone, email,
       case when wants_ride and wants_send then 'send + ride' when wants_ride then 'ride'
            when wants_send then 'send' else 'just tell me' end as interested_in
  from public.launch_signups order by created_at desc;
