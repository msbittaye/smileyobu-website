-- SmileYobu · SQL 067 (28 Dec 2026)
--  1. Gambian phone numbers follow PURA's plan of 4 September 2026: Africell 87, QCell 83 and Comium 86
--     before the old 7 digits; Gamcel (9…) and Gamtel (42–49, 56) keep 7 digits.
--     An old number is changed to the new one when it is saved, also by older versions of the app.
--  2. Support: an instant answer when somebody writes. It does not count as an answer of the team.
-- Safe to run again.
begin;

-- '7677033' → '877677033'. All other numbers stay as they are (also with +220 in front).
create or replace function public.spectrum_modern_phone(p text)
returns text language sql immutable set search_path = '' as $$
  with a as (select p as raw, regexp_replace(coalesce(p, ''), '[^0-9+]', '', 'g') as v),
       b as (select raw, substring(v from '^(\+220|00220|220)(?=[0-9]{7}$)') as code,
                    substring(v from '^(?:\+220|00220|220|0)?([0-9]{7})$') as d from a)
  select case
    when d is null or d ~ '^(9|4[2-9]|56)' then raw
    when d ~ '^(2|7|4[01])' then coalesce(code, '') || '87' || d
    when d ~ '^[35]' then coalesce(code, '') || '83' || d
    when d ~ '^(6|8[4-7])' then coalesce(code, '') || '86' || d
    else raw end from b;
$$;

-- Website forms: '+220877677033', '+254712345678'. Null = not a phone number.
create or replace function public.spectrum_clean_phone(p text)
returns text language sql immutable set search_path = '' as $$
  with a as (select regexp_replace(regexp_replace(coalesce(public.spectrum_modern_phone(p), ''), '[^0-9+]', '', 'g'), '^00', '+') as v),
       b as (select left(v, 1) = '+' as plus, replace(v, '+', '') as d from a),
       c as (select plus, d, case when plus and left(d, 3) = '220' then substr(d, 4)
                                  when not plus and length(d) in (10, 12) and left(d, 3) = '220' then substr(d, 4)
                                  when not plus and length(d) in (8, 10) and left(d, 1) = '0' then substr(d, 2)
                                  when not plus then d end as gm from b)
  select case
    when gm ~ '^(9[0-9]{6}|4[2-9][0-9]{5}|56[0-9]{5}|(83|86|87|89|44)[0-9]{7})$' then '+220' || gm
    when gm is not null then null
    when length(d) between 6 and 15 and left(d, 1) <> '0' then '+' || d
  end from c;
$$;
revoke all on function public.spectrum_clean_phone(text) from public, anon, authenticated;
revoke all on function public.spectrum_modern_phone(text) from public, anon, authenticated;

create or replace function public.spectrum_modern_phones()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'profiles' then
    new.phone := public.spectrum_modern_phone(new.phone);
  else
    new.sender_phones := array(select public.spectrum_modern_phone(x) from unnest(new.sender_phones) with ordinality u(x, n) order by n);
    new.recipient_phones := array(select public.spectrum_modern_phone(x) from unnest(new.recipient_phones) with ordinality u(x, n) order by n);
  end if;
  return new;
end;
$$;
revoke all on function public.spectrum_modern_phones() from public, anon, authenticated;
drop trigger if exists profiles_modern_phone on public.profiles;
create trigger profiles_modern_phone before insert or update of phone on public.profiles
  for each row execute function public.spectrum_modern_phones();
drop trigger if exists deliveries_modern_phones on public.deliveries;
create trigger deliveries_modern_phones before insert on public.deliveries
  for each row execute function public.spectrum_modern_phones();

-- What is saved already.
update public.profiles set phone = public.spectrum_modern_phone(phone)
 where phone is distinct from public.spectrum_modern_phone(phone);
update public.launch_signups s set phone = public.spectrum_modern_phone(s.phone)
 where s.phone is distinct from public.spectrum_modern_phone(s.phone)
   and not exists (select 1 from public.launch_signups o where o.phone = public.spectrum_modern_phone(s.phone));
update public.rider_interest s set phone = public.spectrum_modern_phone(s.phone)
 where s.phone is distinct from public.spectrum_modern_phone(s.phone)
   and not exists (select 1 from public.rider_interest o where o.phone = public.spectrum_modern_phone(s.phone));
update public.rider_interest set phone2 = public.spectrum_modern_phone(phone2), whatsapp_number = public.spectrum_modern_phone(whatsapp_number)
 where phone2 is distinct from public.spectrum_modern_phone(phone2) or whatsapp_number is distinct from public.spectrum_modern_phone(whatsapp_number);

-- The message of the website forms.
do $$
declare f regprocedure; v text;
begin
  foreach f in array array['public.public_launch_signup(text,text,text,boolean,boolean,text,text,boolean,text,text)'::regprocedure,
                           'public.public_rider_interest(jsonb)'::regprocedure] loop
    v := pg_get_functiondef(f);
    execute replace(v, 'A Gambian number has 7 or 9 digits;', 'Africell, QCell and Comium numbers have 9 digits, Gamcel and Gamtel numbers 7;');
  end loop;
end $$;

-- Support ------------------------------------------------------------------
alter table public.support_messages add column if not exists auto boolean not null default false;

create or replace function public.spectrum_quiet_support(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.spectrum_google_test(p_user)
    and not exists (select 1 from public.support_messages m where m.user_id = p_user and not m.from_team
      and btrim(m.body) not in ('I need help with my account', 'Question about my delivery', 'Payment question', 'I want to report a problem',
        'My parcel is late', 'My parcel is lost or damaged', 'I want to change or cancel my booking', 'Question about riding'));
$$;
revoke all on function public.spectrum_quiet_support(uuid) from public, anon, authenticated;

create or replace function public.support_send(p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid := auth.uid(); v_name text; s record;
begin
  if v is null then raise exception 'Please sign in first'; end if;
  if coalesce(btrim(p_body), '') = '' then raise exception 'Please type a message'; end if;
  if (select count(*) from public.support_messages where user_id = v and not from_team and created_at > now() - interval '1 minute') >= 10 then
    raise exception 'Too many messages. Please wait a minute.';
  end if;
  insert into public.support_messages (user_id, from_team, sender_id, body) values (v, false, v, left(btrim(p_body), 1000));
  -- An instant answer, so that people know the message has arrived. Not when the team is writing already.
  if not exists (select 1 from public.support_messages where user_id = v and from_team and created_at > now() - interval '6 hours') then
    insert into public.support_messages (user_id, from_team, auto, body) values (v, true, true,
      'Thank you for your message! We have received it. A person from SmileYobu will answer you here as soon as possible. '
      || 'Is it urgent? Call +220 866 536 508.');
  end if;
  -- Google's test robots only tap a ready-made message: no alarm on the phones of the team.
  if public.spectrum_quiet_support(v) then return public.support_chat(); end if;
  select coalesce(nullif(btrim(full_name), ''), 'Customer') into v_name from public.profiles where id = v;
  for s in select distinct r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin') and r.user_id <> v loop
    perform public.spectrum_push(s.user_id, 'Support · ' || coalesce(v_name, 'Customer'), left(btrim(p_body), 140),
      jsonb_build_object('kind', 'support_team', 'user_id', v));
  end loop;
  return public.support_chat();
end;
$$;

create or replace function public.dispatch_support_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return coalesce((select jsonb_agg(to_jsonb(t) order by t.quiet, t.waiting desc, t.last_at desc) from (
    select m.user_id, case when public.spectrum_google_test(m.user_id) then 'Google test · ' else '' end
             || coalesce(nullif(btrim(p.full_name), ''), 'Customer') as name,
           public.spectrum_quiet_support(m.user_id) as quiet, p.phone,
           exists (select 1 from public.riders r where r.user_id = m.user_id) as rider,
           (array_agg(m.body order by m.id desc) filter (where not m.auto))[1] as last_body, max(m.created_at) as last_at,
           not (array_agg(m.from_team order by m.id desc) filter (where not m.auto))[1] as waiting,
           case when public.spectrum_quiet_support(m.user_id) then 0 else count(*) filter (where not m.from_team
             and m.id > coalesce((select r.team_read from public.support_reads r where r.user_id = m.user_id), 0)) end as unread
      from public.support_messages m left join public.profiles p on p.id = m.user_id
     group by m.user_id, p.full_name, p.phone order by max(m.created_at) desc limit 200) t), '[]'::jsonb);
end;
$$;

create or replace function public.support_unread()
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.support_messages m
   where m.user_id = auth.uid() and m.from_team and not m.auto
     and m.id > coalesce((select r.person_read from public.support_reads r where r.user_id = auth.uid()), 0);
$$;

commit;

notify pgrst, 'reload schema';

select 'SQL 067' as item, case when public.spectrum_modern_phone('7677033') = '877677033'
    and public.spectrum_modern_phone('+2203939450') = '+220833939450' and public.spectrum_modern_phone('6388169') = '866388169'
    and public.spectrum_modern_phone('9912345') = '9912345' and public.spectrum_modern_phone('4421234') = '4421234'
    and public.spectrum_modern_phone('+254712345678') = '+254712345678' and public.spectrum_clean_phone('7677033') = '+220877677033'
    and not exists (select 1 from public.profiles where phone is distinct from public.spectrum_modern_phone(phone))
  then 'OK' else 'PROBLEM' end as result;
