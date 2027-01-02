-- SmileYobu · SQL 027: names and places in notifications, and short delivery codes.
--
-- 1. Notifications show who and where, not only the code:
--      customer  → "Jim Jobe (Gunjur) · SY-482137"          (the recipient and where it goes)
--      rider     → "Fatou Ceesay (Sukuta → Gunjur) · SY-482137"  (the sender, from → to)
--      Dispatch  → "SY-482137 · Fatou Ceesay (Sukuta → Gunjur)"  (code first)
--    Done in one place (spectrum_push), so every existing notification gets it.
-- 2. New deliveries get a code "SY-" + 6 digits. A code is never given twice within a year:
--    the server first picks a code never used; only if none is found does it reuse one older than 365 days.
--    Older codes (SD-261218-K7Q2) stay as they are. Safe to run again.

begin;

create or replace function public.spectrum_area(p_label text)
returns text language sql immutable set search_path = '' as $$
  select nullif(btrim(split_part(coalesce(p_label, ''), ',', 1)), '');
$$;

create or replace function public.spectrum_push(p_user uuid, p_title text, p_body text, p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
  d public.deliveries;
  v_label text;
begin
  if p_user is null then return; end if;
  if not exists (select 1 from public.push_tokens where user_id = p_user) then return; end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;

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

  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/push',
    body := jsonb_build_object('user_id', p_user, 'title', p_title, 'body', p_body, 'data', coalesce(p_data, '{}'::jsonb)),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret));
exception when others then
  null;
end;
$$;
revoke all on function public.spectrum_push(uuid, text, text, jsonb) from public, anon, authenticated;

-- Short codes: SY- and 6 digits, checked on the server.
create index if not exists deliveries_reference_idx on public.deliveries(reference);

create or replace function public.spectrum_new_reference()
returns text language plpgsql security definer set search_path = '' as $$
declare v text; i int;
begin
  for i in 1..30 loop   -- a code never used before
    v := 'SY-' || (100000 + floor(random() * 900000)::int)::text;
    if not exists (select 1 from public.deliveries where reference = v) then return v; end if;
  end loop;
  for i in 1..200 loop  -- otherwise one last used more than a year ago
    v := 'SY-' || (100000 + floor(random() * 900000)::int)::text;
    if not exists (select 1 from public.deliveries where reference = v and created_at > now() - interval '365 days') then
      return v;
    end if;
  end loop;
  raise exception 'No free delivery code – please try again';
end;
$$;

create or replace function public.spectrum_check_reference()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.reference is null or new.reference !~ '^SY-[1-9][0-9]{5}$'
     or exists (select 1 from public.deliveries where reference = new.reference
                and created_at > now() - interval '365 days') then
    new.reference := public.spectrum_new_reference();
  end if;
  return new;
end;
$$;
drop trigger if exists deliveries_check_reference on public.deliveries;
create trigger deliveries_check_reference
  before insert on public.deliveries
  for each row execute function public.spectrum_check_reference();

commit;

select 'Delivery code rule (expect 1)' as item, count(*)::text as result
  from pg_trigger where tgname = 'deliveries_check_reference'
union all
select 'Example new code', public.spectrum_new_reference();
