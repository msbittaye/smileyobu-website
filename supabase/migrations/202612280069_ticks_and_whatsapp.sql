-- SmileYobu · SQL 069 (28 Dec 2026)
--  1. Ticks in the chats: 1 = sent (saved on our server), 2 = the other phone has it, 3 = read.
--  2. Bookings that Dispatch makes for people who write or speak to us on WhatsApp.
-- Safe to run again. Run after SQL 067 and 068. Works with older versions of the app too.
begin;

-- 1. Ticks -------------------------------------------------------------------
create table if not exists public.app_seen (
  user_id uuid primary key references auth.users(id) on delete cascade,
  at timestamptz not null default now()
);
create table if not exists public.chat_reads (
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  read_upto bigint not null default 0,
  primary key (delivery_id, user_id)
);
alter table public.app_seen enable row level security;
alter table public.chat_reads enable row level security;
revoke all on public.app_seen, public.chat_reads from public, anon, authenticated;

-- This person's app is on now. Written at most every 15 seconds.
create or replace function public.spectrum_seen()
returns void language sql security definer set search_path = '' as $$
  insert into public.app_seen as s (user_id, at) select auth.uid(), now() where auth.uid() is not null
    on conflict (user_id) do update set at = now() where s.at < now() - interval '15 seconds';
$$;

create or replace function public.spectrum_last_seen(p_user uuid)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select greatest((select s.at from public.app_seen s where s.user_id = p_user),
                  (select r.last_seen_at from public.riders r where r.user_id = p_user));
$$;

-- For the person who wrote [m]. The other side: rider or customer; for a message of Dispatch both.
create or replace function public.spectrum_chat_tick(m public.delivery_messages, p_other uuid)
returns integer language sql stable security definer set search_path = '' as $$
  with others as (
    select p_other as id where p_other is not null
    union
    select d.customer_id from public.deliveries d where m.sender_role = 'dispatch' and d.id = m.delivery_id
    union
    select o.rider_id from public.delivery_offers o where m.sender_role = 'dispatch' and o.delivery_id = m.delivery_id
       and o.status in ('accepted', 'completed'))
  select case
    when exists (select 1 from public.chat_reads c join others x on x.id = c.user_id
                  where c.delivery_id = m.delivery_id and c.read_upto >= m.id and x.id <> m.sender_id) then 3
    when exists (select 1 from others x where x.id <> m.sender_id and public.spectrum_last_seen(x.id) >= m.created_at) then 2
    else 1 end;
$$;
revoke all on function public.spectrum_seen() from public, anon, authenticated;
revoke all on function public.spectrum_last_seen(uuid) from public, anon, authenticated;
revoke all on function public.spectrum_chat_tick(public.delivery_messages, uuid) from public, anon, authenticated;

create or replace function public.delivery_chat(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
  v_closes timestamptz := public.spectrum_chat_closes_at(p_delivery);
  v_other uuid := public.spectrum_chat_other(p_delivery);
  v_i_blocked boolean; v_blocked_me boolean;
  v_last bigint;
begin
  if auth.uid() is null or v_role is null then
    raise exception 'You cannot see messages for this delivery';
  end if;
  -- Who opens the chat has read it.
  perform public.spectrum_seen();
  select coalesce(max(id), 0) into v_last from public.delivery_messages where delivery_id = p_delivery;
  insert into public.chat_reads as c (delivery_id, user_id, read_upto) values (p_delivery, auth.uid(), v_last)
    on conflict (delivery_id, user_id) do update set read_upto = excluded.read_upto where c.read_upto < excluded.read_upto;
  v_i_blocked := exists (select 1 from public.chat_blocks b where b.blocker = auth.uid() and b.blocked = v_other);
  v_blocked_me := exists (select 1 from public.chat_blocks b where b.blocker = v_other and b.blocked = auth.uid());
  return jsonb_build_object(
    'me', v_role,
    'open', v_role = 'dispatch' or v_closes is null or now() <= v_closes,
    'closes_at', v_closes,
    'can_report', v_other is not null,
    'i_blocked', v_i_blocked,
    'blocked_me', v_blocked_me,
    -- Messages of a person you blocked are hidden.
    'messages', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'from', m.sender_role, 'mine', m.sender_id = auth.uid(),
        'body', m.body, 'at', m.created_at,
        'tick', case when m.sender_id = auth.uid() then public.spectrum_chat_tick(m, v_other) end) order by m.id)
      from (select * from public.delivery_messages
             where delivery_id = p_delivery and not (v_i_blocked and sender_id is not distinct from v_other)
             order by id desc limit 200) m), '[]'::jsonb))
    || coalesce(public.spectrum_chat_names(p_delivery), '{}'::jsonb);
end;
$$;

create or replace function public.spectrum_support_json(p_user uuid, p_team boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  with r as (select coalesce((select person_read from public.support_reads where user_id = p_user), 0) as person,
                    coalesce((select team_read from public.support_reads where user_id = p_user), 0) as team,
                    public.spectrum_last_seen(p_user) as person_at,
                    (select max(s.at) from public.app_seen s join public.user_roles u on u.user_id = s.user_id
                      where u.role in ('dispatcher', 'admin') and s.user_id <> p_user) as team_at)
  select jsonb_build_object('messages', coalesce((select jsonb_agg(jsonb_build_object(
      'id', m.id, 'mine', m.from_team = p_team, 'from_team', m.from_team, 'body', m.body, 'at', m.created_at,
      'tick', case when m.from_team <> p_team then null
                   when m.id <= case when p_team then r.person else r.team end then 3
                   when m.created_at <= case when p_team then r.person_at else r.team_at end then 2 else 1 end) order by m.id)
    from (select * from public.support_messages where user_id = p_user order by id desc limit 300) m), '[]'::jsonb))
  from r;
$$;
revoke all on function public.spectrum_support_json(uuid, boolean) from public, anon, authenticated;

create or replace function public.support_unread()
returns integer language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_seen();
  return (select count(*)::int from public.support_messages m
   where m.user_id = auth.uid() and m.from_team and not m.auto
     and m.id > coalesce((select r.person_read from public.support_reads r where r.user_id = auth.uid()), 0));
end;
$$;

-- 2. WhatsApp bookings ---------------------------------------------------------
alter table public.deliveries add column if not exists booked_through text;

-- Right after booking: only Dispatch, only its own new booking (all drop-offs of a trip).
create or replace function public.dispatch_booked_for_customer(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.deliveries;
begin
  perform public.spectrum_require_dispatch();
  select * into d from public.deliveries where id = p_delivery and customer_id = auth.uid();
  if not found then raise exception 'Booking not found'; end if;
  update public.deliveries set booked_through = 'whatsapp',
         rating_reminded_at = coalesce(rating_reminded_at, now())   -- nobody asks Dispatch to rate the rider
   where customer_id = auth.uid() and (id = d.id or (d.trip_id is not null and trip_id = d.trip_id));
  return jsonb_build_object('ok', true, 'reference', d.reference);
end;
$$;
revoke all on function public.dispatch_booked_for_customer(uuid) from public, anon;
grant execute on function public.dispatch_booked_for_customer(uuid) to authenticated;

do $$
declare v text; a text; b text;
begin
  -- The Dispatch board shows how it was booked.
  a := 'public.spectrum_booking_json(d)'; b := a || ' || jsonb_build_object(''booked_through'', d.booked_through)';
  v := pg_get_functiondef('public.dispatch_board()'::regprocedure);
  execute replace(replace(v, b, a), a, b);
  -- "This app is on" is noted where the app asks anyway.
  a := '  perform public.spectrum_dispatch_tick();'; b := a || E'\n  perform public.spectrum_seen();';
  v := pg_get_functiondef('public.my_deliveries_now(uuid[])'::regprocedure);
  execute replace(replace(v, b, a), a, b);
  a := '  perform public.spectrum_require_dispatch();'; b := a || E'\n  perform public.spectrum_seen();';
  v := replace(pg_get_functiondef('public.dispatch_inbox_counts()'::regprocedure), ' STABLE SECURITY DEFINER', ' SECURITY DEFINER');
  execute replace(replace(v, b, a), a, b);
end $$;

commit;

notify pgrst, 'reload schema';

select 'SQL 069' as item, case when
      pg_get_functiondef('public.delivery_chat(uuid)'::regprocedure) like '%spectrum_chat_tick%'
  and pg_get_functiondef('public.dispatch_board()'::regprocedure) like '%booked_through%'
  and pg_get_functiondef('public.my_deliveries_now(uuid[])'::regprocedure) like '%spectrum_seen%'
  and pg_get_functiondef('public.dispatch_inbox_counts()'::regprocedure) like '%spectrum_seen%'
  and (select count(*) from pg_proc where pronamespace = 'public'::regnamespace
        and proname in ('dispatch_inbox_counts', 'my_deliveries_now', 'support_unread', 'delivery_chat') and provolatile = 'v') = 4
  then 'OK' else 'PROBLEM' end as result;
