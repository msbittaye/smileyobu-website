-- SmileYobu · SQL 064 (27 Dec 2026)
--  1. The customer's phone asks once about all open bookings (before: once for every drop-off).
--  2. Saving by the rider may take up to 25 seconds when the server is slow (before: 8).
--  3. The progress of a delivery is one notification that is brought up to date.
-- Safe to run again. Works with older versions of the app too.
begin;

create or replace function public.my_deliveries_now(p_ids uuid[])
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  perform public.spectrum_dispatch_tick();
  return (select coalesce(jsonb_object_agg(d.id, jsonb_build_object(
      'status', d.status,
      'search_state', public.spectrum_search_state(d.id),
      'payment_status', d.payment_status,
      'parcel', jsonb_build_object('phase', public.spectrum_phase(d)),
      'delivered_at', d.delivered_at, 'returned_at', d.returned_at,
      'cancel_note', (select l.cancel_note from public.deliveries l where l.id = public.spectrum_trip_lead(d.id)),
      'rider_name', (select coalesce(nullif(btrim(rd.display_name), ''), split_part(btrim(p.full_name), ' ', 1))
                       from public.delivery_offers o
                       join public.profiles p on p.id = o.rider_id
                       join public.riders rd on rd.user_id = o.rider_id
                      where o.delivery_id = d.id and o.status in ('accepted', 'completed')
                      order by o.offered_at desc limit 1))), '{}'::jsonb)
    from public.deliveries d
   where d.id = any (p_ids[1:40]) and d.customer_id = auth.uid());
end;
$$;
revoke all on function public.my_deliveries_now(uuid[]) from public, anon;
grant execute on function public.my_deliveries_now(uuid[]) to authenticated;

-- What a rider does at the door must not be given up after 8 seconds.
alter function public.rider_advance(uuid, text) set statement_timeout = '25s';
alter function public.rider_arrived(uuid, double precision, double precision) set statement_timeout = '25s';
alter function public.rider_confirm_cash(uuid) set statement_timeout = '25s';
alter function public.rider_complete(uuid, text, jsonb) set statement_timeout = '25s';
alter function public.rider_handed_back(uuid, text) set statement_timeout = '25s';
alter function public.rider_not_available(uuid, text) set statement_timeout = '25s';

create or replace function public.spectrum_push(p_user uuid, p_title text, p_body text, p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
  d public.deliveries;
  v_label text;
  v_lang text;
  v_thread text;
begin
  if p_user is null then return; end if;
  if not exists (select 1 from public.push_tokens where user_id = p_user) then return; end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;

  -- The progress of one delivery or trip is one notification that is brought up to date.
  -- Messages, questions and price changes keep their own.
  begin
    if p_data->>'kind' = 'offer' then
      v_thread := 'offer';
    elsif p_data->>'kind' = 'delivery' and coalesce(p_data->>'delivery_id', '') <> ''
          and (p_title like 'SmileYobu · %' or p_title in ('Your rider has arrived', 'Your rider is at the destination',
               'Arriving soon', 'Payment received', 'Your booking is waiting for payment')) then
      select 'delivery-' || coalesce(x.trip_id, x.id)::text into v_thread
        from public.deliveries x where x.id = (p_data->>'delivery_id')::uuid;
    end if;
  exception when others then v_thread := null;
  end;

  -- Put the name and place next to the delivery code.
  begin
    if coalesce(p_data->>'delivery_id', '') <> '' then
      select * into d from public.deliveries where id = (p_data->>'delivery_id')::uuid;
      if found and coalesce(d.reference, '') <> '' then
        if p_user = d.customer_id then
          v_label := concat_ws(' ', nullif(btrim(d.recipient_name), ''),
                       '(' || public.spectrum_area(d.destination_label) || ')') || ' · ' || d.reference;
        elsif exists (select 1 from public.delivery_offers o where o.delivery_id = d.id and o.rider_id = p_user) then
          v_label := concat_ws(' ', nullif(btrim(d.sender_name), ''),
                       '(' || concat_ws(' → ', public.spectrum_area(d.pickup_label), public.spectrum_area(d.destination_label)) || ')')
                     || ' · ' || d.reference;
        else
          v_label := d.reference || ' · ' || concat_ws(' ', nullif(btrim(d.sender_name), ''),
                       '(' || concat_ws(' → ', public.spectrum_area(d.pickup_label), public.spectrum_area(d.destination_label)) || ')');
        end if;
        v_label := btrim(replace(v_label, '()', ''));
        if position(d.reference in coalesce(p_title, '')) > 0 then
          p_title := replace(p_title, d.reference, v_label);
        elsif position(d.reference in coalesce(p_body, '')) > 0 then
          p_body := replace(p_body, d.reference, v_label);
        end if;
      end if;
    end if;
  exception when others then null; -- a label problem must never stop the notification
  end;

  -- In the language this person has chosen in the app. Chat messages stay as they were typed.
  begin
    select l.language into v_lang from public.app_languages l where l.user_id = p_user;
    if v_lang in ('fr', 'ar') then
      p_title := public.spectrum_say(p_title, v_lang);
      if p_data->>'kind' is distinct from 'chat' then
        p_body := public.spectrum_say(p_body, v_lang);
      elsif btrim(p_body) in ('On my way', 'Coming in 5 minutes', 'Please call me') then
        p_body := public.spectrum_say(p_body, v_lang);
      end if;
    end if;
  exception when others then null; -- better in English than not at all
  end;

  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/push',
    body := jsonb_build_object('user_id', p_user, 'title', p_title, 'body', p_body, 'data', coalesce(p_data, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object('thread', v_thread))),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret));
exception when others then
  null;
end;
$$;
revoke all on function public.spectrum_push(uuid, text, text, jsonb) from public, anon, authenticated;

commit;

notify pgrst, 'reload schema';

select 'SQL 064' as item,
       case when to_regprocedure('public.my_deliveries_now(uuid[])') is not null
             and pg_get_functiondef('public.spectrum_push(uuid,text,text,jsonb)'::regprocedure) like '%v_thread%'
             and (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
                   and 'statement_timeout=25s' = any (p.proconfig)) = 6
            then 'OK' else 'PROBLEM' end as result;
