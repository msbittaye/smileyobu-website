-- SmileYobu SQL 056 (26 Dec 2026). Needs SQL 054 and 055. Safe to run again.
-- 1. Support chat: messages reach the SmileYobu team (before, they stayed on the person's own phone).
-- 2. Delivery chat: report a person and block a person (Google Play asks for both in apps with a chat).
begin;

-- 1. Support chat -----------------------------------------------------------
create table if not exists public.support_messages (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,      -- whose conversation this is
  from_team boolean not null default false,
  sender_id uuid references auth.users(id) on delete set null,
  body text not null check (length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists support_messages_user_idx on public.support_messages (user_id, id);
create table if not exists public.support_reads (
  user_id uuid primary key references auth.users(id) on delete cascade,
  person_read bigint not null default 0,
  team_read bigint not null default 0
);
alter table public.support_messages enable row level security;
alter table public.support_reads enable row level security;
revoke all on public.support_messages, public.support_reads from public, anon, authenticated;

create or replace function public.spectrum_support_json(p_user uuid, p_team boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('messages', coalesce((select jsonb_agg(jsonb_build_object(
      'id', m.id, 'mine', m.from_team = p_team, 'from_team', m.from_team, 'body', m.body, 'at', m.created_at) order by m.id)
    from (select * from public.support_messages where user_id = p_user order by id desc limit 300) m), '[]'::jsonb));
$$;
revoke all on function public.spectrum_support_json(uuid, boolean) from public, anon, authenticated;

-- The person: read the conversation (and mark it as read), write, and the number of new answers.
create or replace function public.support_chat()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid := auth.uid(); v_last bigint;
begin
  if v is null then raise exception 'Please sign in first'; end if;
  select coalesce(max(id), 0) into v_last from public.support_messages where user_id = v;
  insert into public.support_reads (user_id, person_read) values (v, v_last)
    on conflict (user_id) do update set person_read = greatest(public.support_reads.person_read, excluded.person_read);
  return public.spectrum_support_json(v, false);
end;
$$;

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
  select coalesce(nullif(btrim(full_name), ''), 'Customer') into v_name from public.profiles where id = v;
  for s in select distinct r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin') and r.user_id <> v loop
    perform public.spectrum_push(s.user_id, 'Support · ' || coalesce(v_name, 'Customer'), left(btrim(p_body), 140),
      jsonb_build_object('kind', 'support_team', 'user_id', v));
  end loop;
  return public.support_chat();
end;
$$;

create or replace function public.support_unread()
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.support_messages m
   where m.user_id = auth.uid() and m.from_team
     and m.id > coalesce((select r.person_read from public.support_reads r where r.user_id = auth.uid()), 0);
$$;

-- The team: all conversations, one conversation, answer.
create or replace function public.dispatch_support_list()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return coalesce((select jsonb_agg(to_jsonb(t) order by t.waiting desc, t.last_at desc) from (
    select m.user_id, coalesce(nullif(btrim(p.full_name), ''), 'Customer') as name, p.phone,
           exists (select 1 from public.riders r where r.user_id = m.user_id) as rider,
           (array_agg(m.body order by m.id desc))[1] as last_body, max(m.created_at) as last_at,
           not (array_agg(m.from_team order by m.id desc))[1] as waiting,
           count(*) filter (where not m.from_team
             and m.id > coalesce((select r.team_read from public.support_reads r where r.user_id = m.user_id), 0)) as unread
      from public.support_messages m left join public.profiles p on p.id = m.user_id
     group by m.user_id, p.full_name, p.phone order by max(m.created_at) desc limit 200) t), '[]'::jsonb);
end;
$$;

create or replace function public.dispatch_support_chat(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_last bigint;
begin
  perform public.spectrum_require_dispatch();
  select coalesce(max(id), 0) into v_last from public.support_messages where user_id = p_user;
  if v_last > 0 then
    insert into public.support_reads (user_id, team_read) values (p_user, v_last)
      on conflict (user_id) do update set team_read = greatest(public.support_reads.team_read, excluded.team_read);
  end if;
  return public.spectrum_support_json(p_user, true);
end;
$$;

create or replace function public.dispatch_support_send(p_user uuid, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  if coalesce(btrim(p_body), '') = '' then raise exception 'Please type a message'; end if;
  if not exists (select 1 from auth.users u where u.id = p_user) then raise exception 'This account does not exist any more'; end if;
  insert into public.support_messages (user_id, from_team, sender_id, body) values (p_user, true, auth.uid(), left(btrim(p_body), 1000));
  perform public.spectrum_push(p_user, 'SmileYobu Support', left(btrim(p_body), 140), jsonb_build_object('kind', 'support'));
  return public.dispatch_support_chat(p_user);
end;
$$;

-- 2. Report and block in the delivery chat ------------------------------------
create table if not exists public.chat_blocks (
  blocker uuid not null references auth.users(id) on delete cascade,
  blocked uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker, blocked)
);
create table if not exists public.chat_reports (
  id bigint generated always as identity primary key,
  delivery_id uuid references public.deliveries(id) on delete set null,
  reporter uuid references auth.users(id) on delete set null,
  reported uuid references auth.users(id) on delete set null,
  reporter_role text not null check (reporter_role in ('customer', 'rider')),
  reporter_name text, reported_name text,
  reasons text not null,
  created_at timestamptz not null default now(),
  status text not null default 'open' check (status in ('open', 'done')),
  note text, closed_at timestamptz, closed_by uuid references auth.users(id) on delete set null
);
create index if not exists chat_reports_open_idx on public.chat_reports (created_at) where status = 'open';
alter table public.chat_blocks enable row level security;
alter table public.chat_reports enable row level security;
revoke all on public.chat_blocks, public.chat_reports from public, anon, authenticated;

-- The other person in the chat of a delivery (customer <-> rider). Null for Dispatch, or without a rider.
create or replace function public.spectrum_chat_other(p_delivery uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select case public.spectrum_chat_role(p_delivery)
    when 'customer' then (select o.rider_id from public.delivery_offers o
                           where o.delivery_id = p_delivery and o.status in ('accepted', 'completed') order by o.offered_at desc limit 1)
    when 'rider' then (select d.customer_id from public.deliveries d where d.id = p_delivery)
    else null end;
$$;
revoke all on function public.spectrum_chat_other(uuid) from public, anon, authenticated;

create or replace function public.delivery_chat(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
  v_closes timestamptz := public.spectrum_chat_closes_at(p_delivery);
  v_other uuid := public.spectrum_chat_other(p_delivery);
  v_i_blocked boolean; v_blocked_me boolean;
begin
  if auth.uid() is null or v_role is null then
    raise exception 'You cannot see messages for this delivery';
  end if;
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
        'body', m.body, 'at', m.created_at) order by m.id)
      from (select * from public.delivery_messages
             where delivery_id = p_delivery and not (v_i_blocked and sender_id is not distinct from v_other)
             order by id desc limit 200) m), '[]'::jsonb))
    || coalesce(public.spectrum_chat_names(p_delivery), '{}'::jsonb);
end;
$$;

create or replace function public.delivery_chat_send(p_delivery uuid, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
  v_closes timestamptz := public.spectrum_chat_closes_at(p_delivery);
  v_other uuid := public.spectrum_chat_other(p_delivery);
begin
  if auth.uid() is null or v_role is null then
    raise exception 'You cannot send messages for this delivery';
  end if;
  if v_role <> 'dispatch' and v_closes is not null and now() > v_closes then
    raise exception 'This delivery has ended, so the chat is closed. For help, contact SmileYobu.';
  end if;
  if coalesce(btrim(p_body), '') = '' then
    raise exception 'Please type a message';
  end if;
  if exists (select 1 from public.chat_blocks b where b.blocker = auth.uid() and b.blocked = v_other) then
    raise exception 'You blocked this person. Unblock to write.';
  end if;
  if exists (select 1 from public.chat_blocks b where b.blocker = v_other and b.blocked = auth.uid()) then
    raise exception 'This person does not receive your messages. For help, contact SmileYobu.';
  end if;
  insert into public.delivery_messages (delivery_id, sender_id, sender_role, body)
  values (p_delivery, auth.uid(), v_role, left(btrim(p_body), 1000));
  return public.delivery_chat(p_delivery);
end;
$$;

create or replace function public.delivery_chat_block(p_delivery uuid, p_block boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_other uuid := public.spectrum_chat_other(p_delivery);
begin
  if auth.uid() is null or v_other is null then raise exception 'There is nobody to block in this chat'; end if;
  if v_other = auth.uid() then raise exception 'You cannot block yourself'; end if;
  if p_block then
    insert into public.chat_blocks (blocker, blocked) values (auth.uid(), v_other) on conflict do nothing;
  else
    delete from public.chat_blocks where blocker = auth.uid() and blocked = v_other;
  end if;
  return public.delivery_chat(p_delivery);
end;
$$;

create or replace function public.delivery_chat_report(p_delivery uuid, p_reasons text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
  v_other uuid := public.spectrum_chat_other(p_delivery);
  n jsonb := public.spectrum_chat_names(p_delivery);
  s record;
begin
  if auth.uid() is null or v_other is null then raise exception 'There is nobody to report in this chat'; end if;
  if coalesce(btrim(p_reasons), '') = '' then raise exception 'Please choose a reason'; end if;
  if (select count(*) from public.chat_reports where reporter = auth.uid() and delivery_id = p_delivery and status = 'open') >= 5 then
    raise exception 'You already reported this. SmileYobu will look into it.';
  end if;
  insert into public.chat_reports (delivery_id, reporter, reported, reporter_role, reporter_name, reported_name, reasons)
  values (p_delivery, auth.uid(), v_other, v_role,
          n->>(v_role || '_name'), n->>(case v_role when 'customer' then 'rider_name' else 'customer_name' end), left(btrim(p_reasons), 500));
  for s in select distinct r.user_id from public.user_roles r where r.role in ('dispatcher', 'admin') loop
    perform public.spectrum_push(s.user_id, 'A person was reported', coalesce(n->>'reference', '') || ' · ' || left(btrim(p_reasons), 100),
      jsonb_build_object('kind', 'report'));
  end loop;
end;
$$;

create or replace function public.dispatch_chat_reports()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', c.id, 'delivery_id', c.delivery_id, 'reference', d.reference, 'reporter_role', c.reporter_role,
      'reporter_name', c.reporter_name, 'reporter_phone', a.phone, 'reported_name', c.reported_name, 'reported_phone', b.phone,
      'reasons', c.reasons, 'at', c.created_at, 'status', c.status, 'note', c.note,
      'times', (select count(*) from public.chat_reports x where x.reported = c.reported)) order by (c.status = 'open') desc, c.created_at desc)
    from (select * from public.chat_reports order by (status = 'open') desc, created_at desc limit 100) c
    left join public.deliveries d on d.id = c.delivery_id
    left join public.profiles a on a.id = c.reporter
    left join public.profiles b on b.id = c.reported), '[]'::jsonb);
end;
$$;

create or replace function public.dispatch_close_report(p_id bigint, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  if coalesce(btrim(p_note), '') = '' then raise exception 'Please write what you did'; end if;
  update public.chat_reports set status = 'done', note = left(btrim(p_note), 500), closed_at = now(), closed_by = auth.uid()
   where id = p_id and status = 'open';
  if not found then raise exception 'This report is already closed'; end if;
end;
$$;

-- The numbers on the Dispatch Overview.
create or replace function public.dispatch_inbox_counts()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return jsonb_build_object(
    'support', (select count(distinct m.user_id) from public.support_messages m where not m.from_team
                 and m.id > coalesce((select r.team_read from public.support_reads r where r.user_id = m.user_id), 0)),
    'reports', (select count(*) from public.chat_reports where status = 'open'));
end;
$$;

do $$ declare f text; begin
  foreach f in array array['support_chat()', 'support_send(text)', 'support_unread()', 'dispatch_support_list()',
      'dispatch_support_chat(uuid)', 'dispatch_support_send(uuid, text)', 'delivery_chat(uuid)', 'delivery_chat_send(uuid, text)',
      'delivery_chat_block(uuid, boolean)', 'delivery_chat_report(uuid, text)', 'dispatch_chat_reports()',
      'dispatch_close_report(bigint, text)', 'dispatch_inbox_counts()'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

commit;

notify pgrst, 'reload schema';

-- Check: expect 2 x OK.
select 'Support chat' as item, case when count(*) = 6 then 'OK' else 'PROBLEM' end as result from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname in
  ('support_chat', 'support_send', 'support_unread', 'dispatch_support_list', 'dispatch_support_chat', 'dispatch_support_send')
union all
select 'Report and block', case when count(*) = 5 then 'OK' else 'PROBLEM' end from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname in
  ('delivery_chat_block', 'delivery_chat_report', 'dispatch_chat_reports', 'dispatch_close_report', 'dispatch_inbox_counts');
