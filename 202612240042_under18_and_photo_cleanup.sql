-- SmileYobu · SQL 042: (1) "Under 18" age group on the "Get notified" form (riders stay 18+);
-- (2) proof-of-delivery and parcel photos are deleted automatically 90 days after they were taken.
-- Needs SQL 040 first, and the updated "payments" Edge Function (it does the deleting).
-- Run once in the SQL Editor. Safe to run again.

begin;

-- (1) "Get notified": accept "under18" as an age group.
create or replace function public.public_launch_signup(p_name text, p_phone text, p_email text,
                                                       p_send boolean, p_ride boolean, p_trap text,
                                                       p_area text default null, p_area_other boolean default false,
                                                       p_sex text default null, p_age text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name text := nullif(left(regexp_replace(btrim(coalesce(p_name, '')), '\s+', ' ', 'g'), 80), '');
  v_digits text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
  v_phone text;
  v_email text := nullif(lower(btrim(coalesce(p_email, ''))), '');
  v_area text := nullif(left(regexp_replace(btrim(coalesce(p_area, '')), '\s+', ' ', 'g'), 60), '');
  v_sex text := case when p_sex in ('male', 'female', 'no_say') then p_sex end;
  v_age text := case when p_age in ('under18', '18-24', '25-34', '35-44', '45-54', '55+') then p_age end;
  v_id bigint;
begin
  if coalesce(p_trap, '') <> '' then return jsonb_build_object('ok', true); end if;   -- robots only
  if v_name is null then return jsonb_build_object('ok', false, 'message', 'Please enter your full name.'); end if;
  if not coalesce(p_send, false) and not coalesce(p_ride, false) then
    return jsonb_build_object('ok', false, 'message', 'Please tick "I want to send parcels", "I want to become a rider", or both.');
  end if;
  if v_digits = '' and v_email is null then
    return jsonb_build_object('ok', false, 'message', 'Please enter your phone number or your email (at least one).');
  end if;
  if v_digits <> '' then
    if left(v_digits, 3) = '220' and length(v_digits) = 12 then v_digits := substr(v_digits, 4); end if;
    if length(v_digits) <> 9 then
      return jsonb_build_object('ok', false, 'message', 'The phone number has 9 digits, e.g. 87x xxx xxx.');
    end if;
    v_phone := '+220' || v_digits;
  end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' then
    return jsonb_build_object('ok', false, 'message', 'Please enter a valid email address.');
  end if;
  if (select count(*) from public.launch_signups where created_at > now() - interval '1 hour') > 300 then
    return jsonb_build_object('ok', false, 'message', 'Please try again later.');
  end if;

  -- Same phone or email again: update that sign-up instead of adding a second one.
  select id into v_id from public.launch_signups
   where (v_phone is not null and phone = v_phone) or (v_email is not null and email = v_email)
   order by id limit 1;
  if v_id is null then
    insert into public.launch_signups (name, phone, email, wants_send, wants_ride, area, area_is_other, sex, age_group)
    values (v_name, v_phone, v_email, coalesce(p_send, false), coalesce(p_ride, false),
            v_area, v_area is not null and coalesce(p_area_other, false), v_sex, v_age);
  else
    update public.launch_signups
       set name = v_name,
           phone = coalesce(phone, v_phone),
           email = coalesce(email, v_email),
           wants_send = wants_send or coalesce(p_send, false),
           wants_ride = wants_ride or coalesce(p_ride, false),
           area = coalesce(v_area, area),
           sex = coalesce(v_sex, sex),
           age_group = coalesce(v_age, age_group),
           area_is_other = case when v_area is null then area_is_other else coalesce(p_area_other, false) end
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'message', format('Thank you, %s! We will let you know when SmileYobu launches.', v_name));
exception when unique_violation then
  return jsonb_build_object('ok', true, 'message', 'Thank you! You are already on the list.');
end;
$$;
revoke all on function public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean, text, text) from public;
grant execute on function public.public_launch_signup(text, text, text, boolean, boolean, text, text, boolean, text, text) to anon, authenticated;

-- (2a) Photos in "delivery-photos" older than p_days (only the server's own key may ask).
create or replace function public.spectrum_old_delivery_photos(p_days int default 90, p_limit int default 500)
returns table(name text) language sql stable security definer set search_path = '' as $$
  select o.name from storage.objects o
   where o.bucket_id = 'delivery-photos' and o.created_at < now() - make_interval(days => greatest(p_days, 30))
   order by o.created_at limit least(greatest(p_limit, 1), 1000);
$$;
revoke all on function public.spectrum_old_delivery_photos(int, int) from public, anon, authenticated;
grant execute on function public.spectrum_old_delivery_photos(int, int) to service_role;

-- (2b) Asks the payments function to delete them (it uses the storage API, so the files really go).
create or replace function public.spectrum_photo_cleanup_call()
returns void language plpgsql security definer set search_path = '' as $$
declare v_secret text;
begin
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;
  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/payments',
    body := jsonb_build_object('action', 'cleanup_photos'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 60000);
end;
$$;
revoke all on function public.spectrum_photo_cleanup_call() from public, anon, authenticated;

commit;

-- (2c) Every night at 03:00 Gambia time (= 03:00 UTC).
select cron.unschedule('smileyobu_photo_cleanup') where exists (select 1 from cron.job where jobname = 'smileyobu_photo_cleanup');
select cron.schedule('smileyobu_photo_cleanup', '0 3 * * *', 'select public.spectrum_photo_cleanup_call()');

notify pgrst, 'reload schema';

-- Check: the nightly job (expect one row).
select jobname, schedule from cron.job where jobname = 'smileyobu_photo_cleanup';
