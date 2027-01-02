-- SmileYobu pilot · SQL 019: names in messages (like WhatsApp).
-- The chat now returns the customer's and the rider's names, so the top of the chat shows
-- "Rider · Lamin" or "Customer · Awa Jallow", and message notifications show the name too.
-- Safe to run again. Nothing is deleted.

begin;

-- Customer: full name from the account, else the sender name on the booking.
-- Rider: display name, else first name (same as the live status card).
create or replace function public.spectrum_chat_names(p_delivery uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'reference', d.reference,
    'customer_name', coalesce(nullif(btrim(cp.full_name), ''), nullif(btrim(d.sender_name), ''), 'Customer'),
    'rider_name', (select coalesce(nullif(btrim(rd.display_name), ''), nullif(split_part(btrim(p.full_name), ' ', 1), ''), 'Rider')
                     from public.delivery_offers o
                     join public.profiles p on p.id = o.rider_id
                     left join public.riders rd on rd.user_id = o.rider_id
                    where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                    order by o.offered_at desc
                    limit 1))
  from public.deliveries d
  left join public.profiles cp on cp.id = d.customer_id
  where d.id = p_delivery;
$$;
revoke all on function public.spectrum_chat_names(uuid) from public, anon, authenticated;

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
             where delivery_id = p_delivery order by id desc limit 200) m), '[]'::jsonb))
    || coalesce(public.spectrum_chat_names(p_delivery), '{}'::jsonb);
end;
$$;

-- Message notification title: "Rider · Lamin · SD-…" / "Customer · Awa Jallow · SD-…".
create or replace function public.spectrum_push_message()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  d public.deliveries;
  v_rider uuid;
  n jsonb := public.spectrum_chat_names(new.delivery_id);
  v_from text := case new.sender_role
    when 'customer' then 'Customer · ' || coalesce(n->>'customer_name', 'Customer')
    when 'rider' then 'Rider · ' || coalesce(n->>'rider_name', 'Rider')
    else 'SmileYobu Dispatch' end;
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

commit;

-- Check: expect a name for each (run while signed in as nobody, so it reads one recent delivery directly).
select 'names on latest chat' as item,
       public.spectrum_chat_names(m.delivery_id)::text as result
  from public.delivery_messages m order by m.id desc limit 1;
