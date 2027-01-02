-- SmileYobu SQL 76 (30 Dec 2026). Needs SQL 75. Safe to run again.
-- Open every day from 05:00 to 01:00 (owner, 30 Dec 2026). Closed: a rider can only be booked for later.
begin;

insert into public.app_settings (key, value) values ('opening_hours', '{"opens": "05:00", "closes": "01:00", "always": false}'::jsonb)
  on conflict (key) do nothing;      -- hours changed by Dispatch stay
insert into public.app_settings (key, value) values ('support_phone', '"+220866536508"'::jsonb) on conflict (key) do nothing;

-- Open at this moment? The day of The Gambia counts.
create or replace function public.spectrum_is_open(p_at timestamptz)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare h jsonb; t time := (p_at at time zone 'Africa/Banjul')::time; o time; c time;
begin
  select value into h from public.app_settings where key = 'opening_hours';
  if h is null then return true; end if;
  if h ? 'closed_until' and p_at >= (h->>'closed_from')::timestamptz and p_at < (h->>'closed_until')::timestamptz then return false; end if;
  if coalesce((h->>'always')::boolean, false) then return true; end if;
  o := (h->>'opens')::time; c := (h->>'closes')::time;
  if o = c then return true; end if;
  if o < c then return t >= o and t < c; end if;
  return t >= o or t < c;            -- closes after midnight
end;
$$;

-- The next moment we are open (the moment itself when we are open).
create or replace function public.spectrum_next_open(p_at timestamptz)
returns timestamptz language plpgsql stable security definer set search_path = '' as $$
declare h jsonb; v timestamptz := p_at; l timestamp;
begin
  if public.spectrum_is_open(v) then return v; end if;
  select value into h from public.app_settings where key = 'opening_hours';
  if h ? 'closed_until' and v >= (h->>'closed_from')::timestamptz and v < (h->>'closed_until')::timestamptz then
    v := (h->>'closed_until')::timestamptz;
    if public.spectrum_is_open(v) then return v; end if;
  end if;
  l := v at time zone 'Africa/Banjul';
  l := l::date + (h->>'opens')::time + case when l::time >= (h->>'opens')::time then interval '1 day' else interval '0' end;
  v := l at time zone 'Africa/Banjul';
  -- Opening time inside the days we are closed.
  if not public.spectrum_is_open(v) and h ? 'closed_until' then
    v := (h->>'closed_until')::timestamptz;
    if not public.spectrum_is_open(v) then
      l := v at time zone 'Africa/Banjul';
      v := (l::date + (h->>'opens')::time + case when l::time >= (h->>'opens')::time then interval '1 day' else interval '0' end) at time zone 'Africa/Banjul';
    end if;
  end if;
  return v;
end;
$$;

create or replace function public.spectrum_when_open(p_at timestamptz)
returns text language sql stable security definer set search_path = '' as $$
  select to_char(n at time zone 'Africa/Banjul', case when n - p_at < interval '24 hours' then 'HH24:MI' else 'DD/MM/YYYY HH24:MI' end)
    from (select public.spectrum_next_open(p_at) as n) x;
$$;

-- For everybody: the hours, and the phone number of SmileYobu.
create or replace function public.service_hours()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare h jsonb; v uuid := auth.uid();
begin
  select value into h from public.app_settings where key = 'opening_hours';
  return coalesce(h, '{}'::jsonb) - 'by' || jsonb_build_object(
    'now', now(),
    -- The test robots of Google come at night: they must see the whole app.
    'always', coalesce((h->>'always')::boolean, false) or (v is not null and public.spectrum_google_test(v)),
    'phone', (select value #>> '{}' from public.app_settings where key = 'support_phone'),
    -- With a parcel on the way people can always call us.
    'can_call', v is not null and exists (select 1 from public.deliveries d
        where d.status in ('assigned', 'heading_to_pickup', 'collected', 'on_the_way', 'not_available')
          and (d.customer_id = v or exists (select 1 from public.delivery_offers o
                where o.delivery_id = d.id and o.rider_id = v and o.status = 'accepted'))));
end;
$$;

-- Dispatch: change the hours, open day and night, or close for a while (p_closed_until null = not closed).
create or replace function public.dispatch_set_hours(p_opens text, p_closes text, p_always boolean, p_closed_until timestamptz)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid := public.spectrum_require_dispatch(); h jsonb;
begin
  if coalesce(p_opens, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or coalesce(p_closes, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'Please choose the opening and the closing time';
  end if;
  if p_opens = p_closes and not coalesce(p_always, false) then
    raise exception 'Opening and closing time are the same. Switch on "Open day and night" if you mean that.';
  end if;
  if p_closed_until is not null and (p_closed_until <= now() or p_closed_until > now() + interval '31 days') then
    raise exception 'Choose a moment within the next 31 days';
  end if;
  h := jsonb_build_object('opens', p_opens, 'closes', p_closes, 'always', coalesce(p_always, false), 'by', v);
  if p_closed_until is not null then h := h || jsonb_build_object('closed_from', now(), 'closed_until', p_closed_until); end if;
  insert into public.app_settings (key, value) values ('opening_hours', h)
    on conflict (key) do update set value = excluded.value, updated_at = now();
  return public.service_hours();
end;
$$;

-- Only from the SQL Editor: select public.spectrum_set_support_phone('+220XXXXXXXXX');
create or replace function public.spectrum_set_support_phone(p_phone text)
returns text language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(p_phone, '') !~ '^[+]220[0-9]{7,9}$' then raise exception 'Write the number like +220866536508'; end if;
  insert into public.app_settings (key, value) values ('support_phone', to_jsonb(p_phone))
    on conflict (key) do update set value = excluded.value, updated_at = now();
  return 'The app now calls ' || p_phone || '. Please change the website too.';
end;
$$;

-- Nobody books a rider for a moment when we are closed. Dispatch can.
create or replace function public.spectrum_check_hours()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v uuid := auth.uid();
begin
  if v is null or public.spectrum_is_open(coalesce(new.scheduled_for, now())) then return new; end if;
  if exists (select 1 from public.user_roles r where r.user_id = v and r.role in ('dispatcher', 'admin'))
     or public.spectrum_google_test(v) then return new; end if;
  if new.scheduled_for is null then
    raise exception 'We are closed now. We open at %. You can book for later.', public.spectrum_when_open(now());
  end if;
  raise exception 'We are closed at that time. Please choose another time.';
end;
$$;
drop trigger if exists deliveries_check_hours on public.deliveries;
create trigger deliveries_check_hours before insert on public.deliveries for each row execute function public.spectrum_check_hours();

-- Booked for later: riders are asked 45 minutes before, but not while we are closed (then from the opening time, at the latest at the pickup time).
create or replace function public.spectrum_search_from(p_from timestamptz, p_scheduled timestamptz, p_submitted timestamptz)
returns timestamptz language sql stable set search_path = '' as $$
  select coalesce(p_from,
    case when p_scheduled is null then p_submitted
         else least(public.spectrum_next_open(p_scheduled - interval '45 minutes'), p_scheduled) end);
$$;

-- The instant answer in the support chat says when we are open.
do $$
declare
  f text := replace(pg_get_functiondef('public.support_send(text)'::regprocedure), chr(13), '');
  a text := $q$      'Thank you for your message! We have received it. A person from SmileYobu will answer you here as soon as possible. '
      || 'Is it urgent? Call +220 866 536 508.');$q$;
  b text := $q$      'Thank you for your message! We have received it. ' || case when public.spectrum_is_open(now())
      then 'A person from SmileYobu will answer you here as soon as possible. Is it urgent? Call '
        || regexp_replace((select value #>> '{}' from public.app_settings where key = 'support_phone'), '^([+]220)([0-9]{3})([0-9]{3})([0-9]{3})$', '\1 \2 \3 \4') || '.'
      else 'We are closed now. We open at ' || public.spectrum_when_open(now()) || ' and will answer you then.' end);$q$;
begin
  if position('spectrum_when_open' in f) > 0 then return; end if;
  if position(replace(a, chr(13), '') in f) = 0 then raise exception 'SQL 76: part not found in support_send'; end if;
  execute replace(f, replace(a, chr(13), ''), replace(b, chr(13), ''));
end $$;

revoke all on function public.spectrum_is_open(timestamptz), public.spectrum_next_open(timestamptz), public.spectrum_when_open(timestamptz),
  public.spectrum_set_support_phone(text), public.spectrum_check_hours() from public, anon, authenticated;
revoke all on function public.service_hours(), public.dispatch_set_hours(text, text, boolean, timestamptz) from public;
grant execute on function public.service_hours() to anon, authenticated;
revoke all on function public.dispatch_set_hours(text, text, boolean, timestamptz) from anon;
grant execute on function public.dispatch_set_hours(text, text, boolean, timestamptz) to authenticated;
commit;
notify pgrst, 'reload schema';

-- Check: expect 4 x OK. The last line is only information.
select 'Hours for the app' as "check", case when public.service_hours() ? 'can_call' then 'OK' else 'PROBLEM' end as result
union all select 'No booking while closed', case when exists (select 1 from pg_trigger where tgname = 'deliveries_check_hours') then 'OK' else 'PROBLEM' end
union all select 'Riders are not asked while closed', case when pg_get_functiondef('public.spectrum_search_from(timestamptz,timestamptz,timestamptz)'::regprocedure) like '%next_open%' then 'OK' else 'PROBLEM' end
union all select 'Answer in the support chat', case when pg_get_functiondef('public.support_send(text)'::regprocedure) like '%spectrum_when_open%' then 'OK' else 'PROBLEM' end
union all select 'Opening hours now', (select (value->>'opens') || ' to ' || (value->>'closes') from public.app_settings where key = 'opening_hours');
