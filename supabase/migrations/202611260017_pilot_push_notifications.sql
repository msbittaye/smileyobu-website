-- SmileYobu pilot · Item 4: push notifications (arrive even when the app is closed).
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev), AFTER the Edge Function "push"
-- is created (see docs/PUSH_SETUP_GUIDE.md). Safe to run again. Nothing is deleted.
--
-- How it works: the database notices an event (new offer, delivery stage, message,
-- application decision) and calls the Edge Function "push", which sends the notification
-- through Firebase to the person's phone(s). A secret shared by the two makes sure nobody
-- else can send notifications. If anything fails, the app keeps working as before.

begin;

create extension if not exists pg_net;

-- Phones that can receive notifications (one person may have several phones).
create table if not exists public.push_tokens (
  token text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  updated_at timestamptz not null default now()
);
create index if not exists push_tokens_user_idx on public.push_tokens(user_id);
alter table public.push_tokens enable row level security;
revoke all on table public.push_tokens from anon, authenticated;

create or replace function public.register_push_token(p_token text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(btrim(p_token), '') = '' then return; end if;
  insert into public.push_tokens (token, user_id, updated_at) values (p_token, auth.uid(), now())
  on conflict (token) do update set user_id = auth.uid(), updated_at = now();
end;
$$;

create or replace function public.unregister_push_token(p_token text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  delete from public.push_tokens where token = p_token and user_id = auth.uid();
end;
$$;

-- The shared secret (made once, kept in the Supabase Vault).
do $$
begin
  if not exists (select 1 from vault.secrets where name = 'smileyobu_push_secret') then
    perform vault.create_secret(replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''),
      'smileyobu_push_secret',
      'Shared with the Edge Function "push" as PUSH_SECRET');
  end if;
end $$;

-- Sends one notification to every phone of p_user. Never blocks the action that caused it.
create or replace function public.spectrum_push(p_user uuid, p_title text, p_body text, p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
begin
  if p_user is null then return; end if;
  if not exists (select 1 from public.push_tokens where user_id = p_user) then return; end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;
  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/push',
    body := jsonb_build_object('user_id', p_user, 'title', p_title, 'body', p_body, 'data', coalesce(p_data, '{}'::jsonb)),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret));
exception when others then
  null;
end;
$$;

-- New offer -> the rider.
create or replace function public.spectrum_push_offer()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
begin
  if new.status = 'pending' then
    select * into d from public.deliveries where id = new.delivery_id;
    perform public.spectrum_push(new.rider_id, 'New delivery offer',
      'Earn D' || public.spectrum_rider_share(new.rider_id, d.estimated_fee_gmd)::text
        || ' · pickup ' || split_part(coalesce(d.pickup_label, ''), ',', 1) || ' · answer within 2 minutes',
      jsonb_build_object('kind', 'offer', 'delivery_id', d.id));
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- Delivery stage / recipient not available -> the customer.
create or replace function public.spectrum_push_delivery()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_rider text;
  v_text text;
begin
  select coalesce(nullif(btrim(r.display_name), ''), split_part(btrim(p.full_name), ' ', 1)) into v_rider
    from public.delivery_offers o
    join public.riders r on r.user_id = o.rider_id
    join public.profiles p on p.id = o.rider_id
   where o.delivery_id = new.id and o.status in ('accepted', 'completed')
   order by o.offered_at desc limit 1;
  v_rider := coalesce(v_rider, 'Your rider');

  if new.status is distinct from old.status then
    v_text := case new.status::text
      when 'assigned' then v_rider || ' accepted your delivery.'
      when 'heading_to_pickup' then v_rider || ' is on the way to the pickup.'
      when 'collected' then v_rider || ' has collected the parcel.'
      when 'on_the_way' then v_rider || ' is on the way to ' || coalesce(new.recipient_name, 'the recipient') || '.'
      when 'delivered' then case when new.handover_type = 'returned' then 'Your parcel was returned to you.'
                                 else 'Delivered to ' || coalesce(new.recipient_name, 'the recipient') || '.' end
      -- Only when SmileYobu cancelled it (not the customer's own cancellation).
      when 'cancelled' then case when auth.uid() is distinct from new.customer_id
                                 then 'SmileYobu cancelled your delivery.' end
      else null end;
  elsif new.recipient_absent_at is not null and old.recipient_absent_at is null then
    v_text := v_rider || ' cannot reach the recipient and is calling them.';
  end if;
  if v_text is not null then
    perform public.spectrum_push(new.customer_id, 'SmileYobu · ' || new.reference, v_text,
      jsonb_build_object('kind', 'delivery', 'delivery_id', new.id));
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- New message -> the other people on that delivery.
create or replace function public.spectrum_push_message()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_rider uuid;
  v_from text := case new.sender_role when 'customer' then 'Customer' when 'rider' then 'Your rider' else 'SmileYobu Dispatch' end;
begin
  select * into d from public.deliveries where id = new.delivery_id;
  select o.rider_id into v_rider from public.delivery_offers o
   where o.delivery_id = new.delivery_id and o.status in ('accepted', 'completed') order by o.offered_at desc limit 1;
  if new.sender_role <> 'customer' then
    perform public.spectrum_push(d.customer_id, v_from || ' · ' || d.reference, left(new.body, 140),
      jsonb_build_object('kind', 'chat', 'delivery_id', d.id));
  end if;
  if new.sender_role <> 'rider' and v_rider is not null then
    perform public.spectrum_push(v_rider, v_from || ' · ' || d.reference, left(new.body, 140),
      jsonb_build_object('kind', 'chat', 'delivery_id', d.id));
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- Rider application decided -> the applicant.
create or replace function public.spectrum_push_application()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status is distinct from old.status and new.status in ('approved', 'changes_requested', 'rejected') then
    perform public.spectrum_push(new.user_id, 'Your rider application',
      case new.status
        when 'approved' then 'Approved! Open Profile in SmileYobu to start as a rider.'
        when 'changes_requested' then 'SmileYobu asked for some changes. Open Profile to see them.'
        else 'Your application was not accepted. Open Profile for details.' end,
      jsonb_build_object('kind', 'application'));
  end if;
  return new;
exception when others then
  return new;
end;
$$;

do $$
begin
  if not exists (select 1 from pg_trigger where tgname = 'push_on_offer') then
    create trigger push_on_offer after insert on public.delivery_offers
      for each row execute function public.spectrum_push_offer();
  end if;
  if not exists (select 1 from pg_trigger where tgname = 'push_on_delivery') then
    create trigger push_on_delivery after update of status, recipient_absent_at on public.deliveries
      for each row execute function public.spectrum_push_delivery();
  end if;
  if not exists (select 1 from pg_trigger where tgname = 'push_on_message') then
    create trigger push_on_message after insert on public.delivery_messages
      for each row execute function public.spectrum_push_message();
  end if;
  if not exists (select 1 from pg_trigger where tgname = 'push_on_application') then
    create trigger push_on_application after update of status on public.rider_applications
      for each row execute function public.spectrum_push_application();
  end if;
end $$;

-- Riders with a locked phone stay offerable for a while (their last known position is used).
create or replace function public.spectrum_dispatch_tick()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  d record;
  r record;
begin
  -- Only one phone runs the engine at a time; the others simply skip.
  if not pg_try_advisory_xact_lock(726001) then
    return;
  end if;

  -- Offers that ran out of time (120 seconds).
  update public.delivery_offers
     set status = 'expired', decided_at = now()
   where status = 'pending'
     and coalesce(expires_at, offered_at + interval '120 seconds') <= now();

  -- Riders whose phone has been silent for 30 minutes are set offline. (With push
  -- notifications a rider can lock the phone and still be offered deliveries.)
  update public.riders
     set is_online = false, online_since = null
   where is_online
     and (last_seen_at is null or last_seen_at < now() - interval '30 minutes');

  for d in
    select x.*
      from public.deliveries x
     where x.status = 'submitted'
       and now() >= public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at)
       and now() <  public.spectrum_search_from(x.dispatch_search_from, x.scheduled_for, x.submitted_at)
                    + interval '15 minutes'
       and not exists (select 1 from public.delivery_offers o
                        where o.delivery_id = x.id and o.status in ('pending', 'accepted'))
     order by x.submitted_at
     limit 20
  loop
    select q.user_id, q.km
      into r
      from (
        select rd.user_id,
               public.spectrum_km(rd.last_lat, rd.last_lng, d.pickup_lat, d.pickup_lng) as km
          from public.riders rd
         where rd.is_online
           and rd.approved_at is not null
           and rd.suspended_at is null
           and rd.last_lat is not null
           and rd.last_seen_at > now() - interval '15 minutes'
           and rd.user_id is distinct from d.customer_id
           and exists (select 1 from public.user_roles ur
                        where ur.user_id = rd.user_id and ur.role = 'rider')
           -- Pilot: one delivery (or one offer) per rider at a time.
           and not exists (select 1 from public.delivery_offers o
                            where o.rider_id = rd.user_id and o.status in ('pending', 'accepted'))
           -- Not a rider who already declined or missed this booking in this round.
           and not exists (select 1 from public.delivery_offers o
                            where o.rider_id = rd.user_id and o.delivery_id = d.id
                              and o.dispatch_round = d.dispatch_round)
      ) q
     -- About 30 minutes from the pickup at most (km x 1.35 road factor at 30 km/h).
     where q.km is null or q.km * 2.7 <= 30
     order by q.km nulls last
     limit 1;

    if found then
      insert into public.delivery_offers
        (delivery_id, rider_id, status, offered_at, expires_at, dispatch_round, distance_km, eta_minutes)
      values
        (d.id, r.user_id, 'pending', now(), now() + interval '120 seconds', d.dispatch_round,
         round((r.km * 1.35)::numeric, 2), round((r.km * 2.7)::numeric, 1));
      perform public.spectrum_log_event(d.id, 'offer_sent', null, null,
        jsonb_build_object('rider_id', r.user_id, 'round', d.dispatch_round));
    end if;
  end loop;
end;
$$;
revoke all on function public.spectrum_dispatch_tick() from public, anon, authenticated;

revoke all on function public.spectrum_push(uuid, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.register_push_token(text) from public, anon;
revoke all on function public.unregister_push_token(text) from public, anon;
grant execute on function public.register_push_token(text) to authenticated;
grant execute on function public.unregister_push_token(text) to authenticated;

commit;

-- Check: 4 notification triggers, and the secret to copy into the Edge Function as PUSH_SECRET.
select 'Notification triggers (expect 4)' as item, count(*)::text as result
  from pg_trigger where tgname in ('push_on_offer', 'push_on_delivery', 'push_on_message', 'push_on_application')
union all
select 'PUSH_SECRET (copy this into the Edge Function secret)', decrypted_secret
  from vault.decrypted_secrets where name = 'smileyobu_push_secret';
