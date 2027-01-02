-- Spectrum Delivery: first-time profile setup and name lock.
-- Run once in the Spectrum Delivery Dev SQL Editor. Safe to run again.
--
-- What it does:
--   1. Adds two columns to profiles: terms_accepted_at and profile_completed_at.
--   2. Replaces update_own_profile with a version that records terms acceptance.
--   3. Adds a trigger: once a profile is completed, a signed-in user can no
--      longer change their own name. Spectrum staff can still correct it here
--      in the SQL Editor (no signed-in user there).

begin;

alter table public.profiles
  add column if not exists terms_accepted_at timestamptz,
  add column if not exists profile_completed_at timestamptz;

-- Remove the earlier two-argument version so it cannot be used to skip the lock.
drop function if exists public.update_own_profile(text, text);

create or replace function public.update_own_profile(new_full_name text, new_phone text, accept_terms boolean default false)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing public.profiles%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Not signed in';
  end if;
  if new_full_name is null or length(btrim(new_full_name)) = 0 or length(new_full_name) > 120 then
    raise exception 'Please provide a full name of up to 120 characters';
  end if;
  if new_phone is not null and length(new_phone) > 30 then
    raise exception 'Telephone number is too long';
  end if;

  select * into existing from public.profiles where id = auth.uid() for update;
  if not found then
    raise exception 'Profile not found for this account';
  end if;
  if existing.profile_completed_at is not null and btrim(new_full_name) <> existing.full_name then
    raise exception 'Your name is locked. Please contact Spectrum support to correct it.';
  end if;

  update public.profiles
     set full_name = btrim(new_full_name),
         phone = nullif(btrim(coalesce(new_phone, '')), ''),
         terms_accepted_at = case when accept_terms then coalesce(terms_accepted_at, now()) else terms_accepted_at end,
         profile_completed_at = case when accept_terms then coalesce(profile_completed_at, now()) else profile_completed_at end,
         updated_at = now()
   where id = auth.uid();
end;
$$;

revoke all on function public.update_own_profile(text, text, boolean) from public, anon;
grant execute on function public.update_own_profile(text, text, boolean) to authenticated;

-- Name lock, enforced for every route a signed-in user could take.
create or replace function public.prevent_locked_name_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if old.profile_completed_at is not null
     and new.full_name is distinct from old.full_name
     and auth.uid() is not null then
    raise exception 'Your name is locked. Please contact Spectrum support to correct it.';
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_lock_name on public.profiles;
create trigger profiles_lock_name
  before update on public.profiles
  for each row execute function public.prevent_locked_name_change();

commit;

-- Check (should list both new columns):
select column_name from information_schema.columns
 where table_schema = 'public' and table_name = 'profiles'
   and column_name in ('terms_accepted_at', 'profile_completed_at');
