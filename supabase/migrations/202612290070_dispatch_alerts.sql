-- SmileYobu · SQL 070 (29 Dec 2026)
--  1. Support messages in Dispatch: the newest message is always on top.
--  2. Dispatch gets a notification and an email for a rider application (app or website) and for "Get notified".
--  3. Bookings that Dispatch makes for a customer: WhatsApp, phone call, SMS or in person.
--  4. The numbers for the new Overview.
-- Safe to run again. Run after SQL 069. Works with older versions of the app too.
begin;

-- 1. Support list ---------------------------------------------------------------
do $$
declare v text := pg_get_functiondef('public.dispatch_support_list()'::regprocedure);
begin
  execute replace(v, 'order by t.quiet, t.waiting desc, t.last_at desc', 'order by t.quiet, t.last_at desc');
end $$;

-- 2. Tell Dispatch ----------------------------------------------------------------
create table if not exists public.staff_alerts (
  id bigint generated always as identity primary key,
  kind text not null,
  created_at timestamptz not null default now()
);
alter table public.staff_alerts enable row level security;
revoke all on public.staff_alerts from public, anon, authenticated;

-- A notification on the phones and an email to everybody in Dispatch.
-- Other email addresses instead: insert into public.app_settings (key, value) values ('dispatch_alert_emails', '["support@smileyobu.com"]');
create or replace function public.spectrum_tell_staff(p_kind text, p_title text, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
declare s record; v_n int; v_secret text; v_to jsonb;
begin
  delete from public.staff_alerts where created_at < now() - interval '2 days';
  select count(*) into v_n from public.staff_alerts where created_at > now() - interval '1 hour';
  if v_n >= 20 then return; end if;   -- somebody plays with the form: not hundreds of messages
  insert into public.staff_alerts (kind) values (p_kind);
  if v_n = 19 then p_body := p_body || ' There are many today; the next ones come without a message for one hour.'; end if;

  for s in select distinct r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin') loop
    perform public.spectrum_push(s.user_id, p_title, p_body, jsonb_build_object('kind', p_kind));
  end loop;

  select a.value into v_to from public.app_settings a where a.key = 'dispatch_alert_emails' and jsonb_typeof(a.value) = 'array';
  if v_to is null then
    select jsonb_agg(distinct lower(u.email)) into v_to from auth.users u join public.user_roles r on r.user_id = u.id
     where r.role in ('dispatcher', 'admin') and coalesce(u.email, '') <> '';
  end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_to is null or v_secret is null then return; end if;
  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/staff-mail',
    body := jsonb_build_object('to', v_to, 'subject', p_title, 'text', p_body || E'\n\nOpen the SmileYobu app (Dispatch) to see everything.'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret));
exception when others then
  raise warning 'staff alert: %', sqlerrm;   -- a message that fails must never stop the form
end;
$$;
revoke all on function public.spectrum_tell_staff(text, text, text) from public, anon, authenticated;

create or replace function public.spectrum_new_signup()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_tell_staff('signup', 'New sign-up on the website',
    coalesce(new.name, 'Somebody') || coalesce(' (' || new.area || ')', '') || ' wants to '
    || case when new.wants_send and new.wants_ride then 'send parcels and become a rider.' when new.wants_ride then 'become a rider.' else 'send parcels.' end);
  return null;
end;
$$;
create or replace function public.spectrum_new_website_rider()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_tell_staff('rider_application', 'New rider application (website)',
    new.name || ' (' || new.area || ') has applied on the website. '
    || case new.bike when 'own' then 'Has a motorbike.' when 'access' then 'Can use a motorbike of family or friends.' else 'Needs a motorbike.' end);
  return null;
end;
$$;
create or replace function public.spectrum_new_app_rider()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status is distinct from 'submitted' or (tg_op = 'UPDATE' and old.status = 'submitted') then return null; end if;
  if public.spectrum_google_test(new.user_id) then return null; end if;
  perform public.spectrum_tell_staff('rider_application',
    case when tg_op = 'UPDATE' and old.status = 'changes_requested' then 'Rider application sent again (app)' else 'New rider application (app)' end,
    btrim(coalesce(new.first_name, '') || ' ' || coalesce(new.surname, '')) || ' waits for your answer.');
  return null;
end;
$$;
revoke all on function public.spectrum_new_signup() from public, anon, authenticated;
revoke all on function public.spectrum_new_website_rider() from public, anon, authenticated;
revoke all on function public.spectrum_new_app_rider() from public, anon, authenticated;
drop trigger if exists tell_staff on public.launch_signups;
create trigger tell_staff after insert on public.launch_signups for each row execute function public.spectrum_new_signup();
drop trigger if exists tell_staff on public.rider_interest;
create trigger tell_staff after insert on public.rider_interest for each row execute function public.spectrum_new_website_rider();
drop trigger if exists tell_staff on public.rider_applications;
create trigger tell_staff after insert or update of status on public.rider_applications for each row execute function public.spectrum_new_app_rider();

-- 3. Bookings by Dispatch -------------------------------------------------------------
drop function if exists public.dispatch_booked_for_customer(uuid);
create or replace function public.dispatch_booked_for_customer(p_delivery uuid, p_channel text default 'whatsapp')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries;
begin
  perform public.spectrum_require_dispatch();
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid();
  if not found then raise exception 'Booking not found'; end if;
  update public.deliveries set
         booked_through = case when p_channel in ('whatsapp', 'call', 'sms', 'person') then p_channel else 'whatsapp' end,
         rating_reminded_at = coalesce(rating_reminded_at, now())   -- nobody asks Dispatch to rate the rider
   where customer_id = auth.uid() and (id = d.id or (d.trip_id is not null and trip_id = d.trip_id));
  return jsonb_build_object('ok', true, 'reference', d.reference);
end;
$$;
revoke all on function public.dispatch_booked_for_customer(uuid, text) from public, anon;
grant execute on function public.dispatch_booked_for_customer(uuid, text) to authenticated;

-- 4. What waits for Dispatch ------------------------------------------------------------
create or replace function public.dispatch_inbox_counts()
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  perform public.spectrum_seen();
  return jsonb_build_object(
    'support', (select count(distinct m.user_id) from public.support_messages m where not m.from_team
                 and m.id > coalesce((select r.team_read from public.support_reads r where r.user_id = m.user_id), 0)
                 and not public.spectrum_quiet_support(m.user_id)),
    'reports', (select count(*) from public.chat_reports where status = 'open'),
    'applications', (select count(*) from public.rider_applications where status = 'submitted'),
    'website_riders', (select count(*) from public.rider_interest where status = 'new'),
    'signups_today', (select count(*) from public.launch_signups
                       where (created_at at time zone 'Africa/Banjul')::date = (now() at time zone 'Africa/Banjul')::date),
    'deletions', (select count(*) from public.account_deletion_requests where status = 'open'));
end;
$$;

commit;

notify pgrst, 'reload schema';

select 'SQL 070' as item, case when
      pg_get_functiondef('public.dispatch_support_list()'::regprocedure) not like '%t.waiting desc%'
  and (select count(*) from pg_trigger where tgname = 'tell_staff' and not tgisinternal) = 3
  and to_regprocedure('public.dispatch_booked_for_customer(uuid)') is null
  and pg_get_functiondef('public.dispatch_inbox_counts()'::regprocedure) like '%website_riders%'
  then 'OK' else 'PROBLEM' end as result;
