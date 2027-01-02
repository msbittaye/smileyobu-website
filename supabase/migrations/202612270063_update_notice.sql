-- SmileYobu SQL 063 (27 Dec 2026). Safe to run again.
-- "There is a new version of SmileYobu" on Home. Nobody is forced to update.
-- After a version is PUBLISHED in the store, tell the app its number:
--    select public.spectrum_new_app_version('android', 10);
--    select public.spectrum_new_app_version('ios', 12);      -- the build number of the iPhone version
begin;

create or replace function public.app_latest(p_platform text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'build', coalesce((select (s.value #>> '{}')::int from public.app_settings s where s.key = 'latest_' || p_platform), 0),
    'url', case p_platform when 'ios' then 'https://apps.apple.com/app/id6852480655'
                           else 'https://play.google.com/store/apps/details?id=gm.smileyobu.app' end)
   where p_platform in ('android', 'ios');
$$;
revoke all on function public.app_latest(text) from public;
grant execute on function public.app_latest(text) to anon, authenticated;

-- Only from the SQL Editor.
create or replace function public.spectrum_new_app_version(p_platform text, p_build int)
returns text language plpgsql security definer set search_path = '' as $$
begin
  if p_platform not in ('android', 'ios') or p_build is null or p_build < 0 or p_build > 100000 then
    raise exception 'Use android or ios and the number of the version, e.g. (''android'', 10)';
  end if;
  insert into public.app_settings (key, value) values ('latest_' || p_platform, to_jsonb(p_build))
    on conflict (key) do update set value = excluded.value, updated_at = now();
  return format('People with an older version than %s (%s) now see the message.', p_build, p_platform);
end;
$$;
revoke all on function public.spectrum_new_app_version(text, int) from public, anon, authenticated;

commit;

notify pgrst, 'reload schema';

select 'SQL 063' as item, case when public.app_latest('android') ? 'build' then 'OK' else 'PROBLEM' end as result;
