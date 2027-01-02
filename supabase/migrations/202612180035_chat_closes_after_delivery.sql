-- SmileYobu · SQL 035: the customer–rider chat closes 10 minutes after the delivery ends
-- (delivered, returned or cancelled). Old messages stay readable; Dispatch can always write.
-- Safe to run again.

begin;

create or replace function public.spectrum_chat_closes_at(p_delivery uuid)
returns timestamptz language sql stable security definer set search_path = '' as $$
  select case
    when d.status = 'delivered' then coalesce(d.delivered_at, d.updated_at) + interval '10 minutes'
    when d.status = 'cancelled' then coalesce(d.cancelled_at, d.updated_at) + interval '10 minutes'
    else null end
  from public.deliveries d where d.id = p_delivery;
$$;

create or replace function public.delivery_chat_send(p_delivery uuid, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
  v_closes timestamptz := public.spectrum_chat_closes_at(p_delivery);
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
  insert into public.delivery_messages (delivery_id, sender_id, sender_role, body)
  values (p_delivery, auth.uid(), v_role, left(btrim(p_body), 1000));
  return public.delivery_chat(p_delivery);
end;
$$;
revoke all on function public.delivery_chat_send(uuid, text) from public, anon;
grant execute on function public.delivery_chat_send(uuid, text) to authenticated;

create or replace function public.delivery_chat(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.spectrum_chat_role(p_delivery);
  v_closes timestamptz := public.spectrum_chat_closes_at(p_delivery);
begin
  if auth.uid() is null or v_role is null then
    raise exception 'You cannot see messages for this delivery';
  end if;
  return jsonb_build_object(
    'me', v_role,
    'open', v_role = 'dispatch' or v_closes is null or now() <= v_closes,
    'closes_at', v_closes,
    'messages', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'from', m.sender_role, 'mine', m.sender_id = auth.uid(),
        'body', m.body, 'at', m.created_at) order by m.id)
      from (select * from public.delivery_messages
             where delivery_id = p_delivery order by id desc limit 200) m), '[]'::jsonb))
    || coalesce(public.spectrum_chat_names(p_delivery), '{}'::jsonb);
end;
$$;
grant execute on function public.delivery_chat(uuid) to authenticated;

commit;

select 'Chat closes after delivery (expect 1)' as item, count(*)::text as result
  from pg_proc where proname = 'spectrum_chat_closes_at';
