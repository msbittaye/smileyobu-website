-- SmileYobu SQL 058 (27 Dec 2026). Needs SQL 056. Safe to run again.
-- After every upload Google Play tries the app with robots. They sign in with Google (ericbowers.50827@gmail.com)
-- and tap the ready-made support messages. They are now marked "Google test", stand at the bottom of the list,
-- and are not counted or announced. Nothing is deleted; the robots can still use the app.
begin;

-- A Google test account: the email Google gives its robots, only Google sign-in, no booking and no rider.
create or replace function public.spectrum_google_test(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from auth.users u where u.id = p_user
      and (lower(u.email) ~ '^[a-z]+[.][0-9]{5}@gmail[.]com$' or lower(u.email) like '%@cloudtestlabaccounts.com')
      and u.raw_app_meta_data->>'provider' = 'google')
    and not exists (select 1 from public.deliveries d where d.customer_id = p_user)
    and not exists (select 1 from public.riders r where r.user_id = p_user);
$$;

-- Quiet: a test account that only tapped ready-made messages. As soon as somebody types an own message,
-- the team is told as usual – so a real person with such an email is never missed.
create or replace function public.spectrum_quiet_support(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select public.spectrum_google_test(p_user)
    and not exists (select 1 from public.support_messages m where m.user_id = p_user and not m.from_team
      and btrim(m.body) not in ('I need help with my account', 'Question about my delivery', 'Payment question', 'I want to report a problem'));
$$;
revoke all on function public.spectrum_google_test(uuid) from public, anon, authenticated;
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
           (array_agg(m.body order by m.id desc))[1] as last_body, max(m.created_at) as last_at,
           not (array_agg(m.from_team order by m.id desc))[1] as waiting,
           case when public.spectrum_quiet_support(m.user_id) then 0 else count(*) filter (where not m.from_team
             and m.id > coalesce((select r.team_read from public.support_reads r where r.user_id = m.user_id), 0)) end as unread
      from public.support_messages m left join public.profiles p on p.id = m.user_id
     group by m.user_id, p.full_name, p.phone order by max(m.created_at) desc limit 200) t), '[]'::jsonb);
end;
$$;

create or replace function public.dispatch_inbox_counts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return jsonb_build_object(
    'support', (select count(distinct m.user_id) from public.support_messages m where not m.from_team
                 and m.id > coalesce((select r.team_read from public.support_reads r where r.user_id = m.user_id), 0)
                 and not public.spectrum_quiet_support(m.user_id)),
    'reports', (select count(*) from public.chat_reports where status = 'open'));
end;
$$;

commit;

notify pgrst, 'reload schema';

-- The result: the second number should be 0. If not, somebody with such an email booked: look at that account.
select 'Google test accounts' as item, count(*) as number from auth.users u where public.spectrum_google_test(u.id)
union all
select 'Accounts with such an email that also booked or ride (look at them)', count(*) from auth.users u
 where lower(u.email) ~ '^[a-z]+[.][0-9]{5}@gmail[.]com$' and not public.spectrum_google_test(u.id);
