-- SmileYobu · SQL 066 (27 Dec 2026): notifications in the phone's list
--  Customer: the progress of one delivery or trip is ONE notification that is brought up to date.
--            Messages, questions, price changes and refunds keep their own.
--  Rider:    a new offer takes the place of the old one (it has run out). Everything else stays.
--  Dispatch: every notification stays.
-- Safe to run again. Run after SQL 065.
begin;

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

select 'SQL 066' as item,
       case when pg_get_functiondef('public.spectrum_push(uuid,text,text,jsonb)'::regprocedure) like '%v_thread%'
             and pg_get_functiondef('public.rider_advance(uuid,text)'::regprocedure) like '%receiver%'
            then 'OK' else 'PROBLEM' end as result;
