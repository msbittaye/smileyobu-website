-- SmileYobu SQL 061 (27 Dec 2026). Needs the Edge Function "apple". Safe to run again.
-- Apple's rule: when an account is deleted, its "Sign in with Apple" must be ended at Apple too.
-- The function "apple" keeps one token per person who signed in with Apple. When the account is deleted,
-- the database asks the function to end it. If Apple does not answer, it is tried again every hour.
begin;

create table if not exists public.apple_tokens (
  user_id uuid primary key,               -- no link to the account: the line must outlive it until Apple has confirmed
  refresh_token text not null,
  saved_at timestamptz not null default now(),
  revoke_at timestamptz,                  -- the account was deleted: end the Apple sign-in
  tries int not null default 0,
  last_error text
);
alter table public.apple_tokens enable row level security;    -- no policies: only the server's own key
revoke all on public.apple_tokens from public, anon, authenticated;
grant select, insert, update, delete on public.apple_tokens to service_role;

create or replace function public.spectrum_apple_revoke_call()
returns void language plpgsql security definer set search_path = '' as $$
declare v_secret text;
begin
  if not exists (select 1 from public.apple_tokens where revoke_at is not null and tries < 48) then return; end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'smileyobu_push_secret';
  if v_secret is null then return; end if;
  perform net.http_post(
    url := 'https://bvktrpyefynrjqrabxas.supabase.co/functions/v1/apple',
    body := jsonb_build_object('action', 'revoke'),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', v_secret),
    timeout_milliseconds := 30000);
end;
$$;

create or replace function public.spectrum_apple_account_gone()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.apple_tokens set revoke_at = now() where user_id = old.id and revoke_at is null;
  if found then perform public.spectrum_apple_revoke_call(); end if;
  return old;
exception when others then
  return old;      -- never stops the deletion; the hourly job tries again
end;
$$;
drop trigger if exists profiles_apple_account_gone on public.profiles;
create trigger profiles_apple_account_gone after delete on public.profiles
  for each row execute function public.spectrum_apple_account_gone();

-- Every hour: accounts that are gone, also when the trigger could not do its work.
create or replace function public.spectrum_apple_hourly()
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.apple_tokens t set revoke_at = now()
   where t.revoke_at is null and not exists (select 1 from auth.users u where u.id = t.user_id);
  perform public.spectrum_apple_revoke_call();
end;
$$;

revoke all on function public.spectrum_apple_revoke_call() from public, anon, authenticated;
revoke all on function public.spectrum_apple_account_gone() from public, anon, authenticated;
revoke all on function public.spectrum_apple_hourly() from public, anon, authenticated;

commit;

select cron.unschedule('smileyobu_apple') where exists (select 1 from cron.job where jobname = 'smileyobu_apple');
select cron.schedule('smileyobu_apple', '17 * * * *', 'select public.spectrum_apple_hourly()');

notify pgrst, 'reload schema';

-- Check: expect OK. The second line grows when somebody signs in with Apple in the new iPhone version.
select 'End of the Apple sign-in' as item, case when exists (select 1 from cron.job where jobname = 'smileyobu_apple')
       and exists (select 1 from pg_trigger where tgname = 'profiles_apple_account_gone') then 'OK' else 'PROBLEM' end as result
union all select 'Apple accounts saved', count(*)::text from public.apple_tokens
union all select 'Waiting to be ended', count(*)::text from public.apple_tokens where revoke_at is not null;
