-- Spectrum Delivery: let a signed-in customer update ONLY their own name and phone.
-- Safe to run more than once. It does not change any table, role or policy.
create or replace function public.update_own_profile(new_full_name text, new_phone text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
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
  update public.profiles
     set full_name = btrim(new_full_name),
         phone = nullif(btrim(coalesce(new_phone, '')), ''),
         updated_at = now()
   where id = auth.uid();
  if not found then
    raise exception 'Profile not found for this account';
  end if;
end;
$$;

revoke all on function public.update_own_profile(text, text) from public, anon;
grant execute on function public.update_own_profile(text, text) to authenticated;
