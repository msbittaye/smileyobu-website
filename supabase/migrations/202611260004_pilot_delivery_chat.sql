-- SmileYobu pilot · In-app messages between the customer and the rider (and Dispatch).
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Adds one table and two functions. Nothing is deleted, so no "destructive" warning is expected.
-- Phones cannot read or write the table directly; only through the two functions.

begin;

create table if not exists public.delivery_messages (
  id bigint generated always as identity primary key,
  delivery_id uuid not null references public.deliveries(id) on delete cascade,
  sender_id uuid references auth.users(id) on delete set null,
  sender_role text not null check (sender_role in ('customer', 'rider', 'dispatch')),
  body text not null check (length(btrim(body)) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists delivery_messages_delivery_idx on public.delivery_messages (delivery_id, id);
alter table public.delivery_messages enable row level security;

-- Who is writing about this delivery: its customer, its rider, or Dispatch. Null = nobody allowed.
create or replace function public.spectrum_chat_role(p_delivery uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when exists (select 1 from public.deliveries d where d.id = p_delivery and d.customer_id = auth.uid()) then 'customer'
    when exists (select 1 from public.delivery_offers o
                  where o.delivery_id = p_delivery and o.rider_id = auth.uid()
                    and o.status in ('accepted', 'completed')) then 'rider'
    when exists (select 1 from public.user_roles ur
                  where ur.user_id = auth.uid() and ur.role in ('dispatcher', 'admin')) then 'dispatch'
    else null end;
$$;

create or replace function public.delivery_chat(p_delivery uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
begin
  if auth.uid() is null or v_role is null then
    raise exception 'You cannot see messages for this delivery';
  end if;
  return jsonb_build_object(
    'me', v_role,
    'messages', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'from', m.sender_role, 'mine', m.sender_id = auth.uid(),
        'body', m.body, 'at', m.created_at) order by m.id)
      from (select * from public.delivery_messages
             where delivery_id = p_delivery order by id desc limit 200) m), '[]'::jsonb));
end;
$$;

create or replace function public.delivery_chat_send(p_delivery uuid, p_body text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
begin
  if auth.uid() is null or v_role is null then
    raise exception 'You cannot send messages for this delivery';
  end if;
  if coalesce(btrim(p_body), '') = '' then
    raise exception 'Please type a message';
  end if;
  insert into public.delivery_messages (delivery_id, sender_id, sender_role, body)
  values (p_delivery, auth.uid(), v_role, left(btrim(p_body), 1000));
  return public.delivery_chat(p_delivery);
end;
$$;

revoke all on table public.delivery_messages from anon, authenticated;
revoke all on function public.spectrum_chat_role(uuid) from public, anon, authenticated;
revoke all on function public.delivery_chat(uuid) from public, anon;
revoke all on function public.delivery_chat_send(uuid, text) from public, anon;
grant execute on function public.delivery_chat(uuid) to authenticated;
grant execute on function public.delivery_chat_send(uuid, text) to authenticated;

commit;

-- Check: expect "delivery_messages" and 3 functions.
select 'Table' as item, count(*)::text as result
  from information_schema.tables where table_schema = 'public' and table_name = 'delivery_messages'
union all
select 'Chat functions (expect 3)', count(*)::text
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public' and p.proname in ('spectrum_chat_role', 'delivery_chat', 'delivery_chat_send');
