-- SmileYobu · SQL 055: new prices kept on the server, and account deletion requests for Dispatch (owner, 26 Dec 2026).
-- Needs SQL 052 first. Run once in the SQL Editor. Safe to run again. Existing bookings keep their price.
--
-- PRICES: D80 for the first 2 km, then D20 per km. Each extra drop-off: D50 + D20 per km from the stop before. Rounded to D5.
-- A second try and the rider's pay for a return follow the normal price by themselves.
-- To change a price later: change the one row of the table public.price_settings. The app reads it, no new version is needed.

begin;

do $$
begin
  if to_regprocedure('public.spectrum_back_to(uuid)') is null then
    raise exception 'Please run SQL 052 first, then run this file again';
  end if;
end $$;

-- 1. Prices -------------------------------------------------------------------------------------------------
create table if not exists public.price_settings (
  id boolean primary key default true check (id),                                      -- only one row
  base_gmd numeric not null default 80 check (base_gmd between 5 and 2000),            -- the lowest price
  included_km numeric not null default 2 check (included_km between 0 and 20),         -- ... covers this distance
  extra_km_gmd numeric not null default 20 check (extra_km_gmd between 1 and 500),     -- each km after that
  extra_stop_gmd numeric not null default 50 check (extra_stop_gmd between 0 and 2000),-- each extra drop-off, plus the km
  updated_at timestamptz not null default now()
);
alter table public.price_settings enable row level security;   -- no policies: read through the functions below
revoke all on public.price_settings from public, anon, authenticated;
insert into public.price_settings (id) values (true) on conflict (id) do nothing;

create or replace function public.spectrum_fare(p_km numeric)
returns numeric language sql stable security definer set search_path = '' as $$
  select round((s.base_gmd + greatest(p_km - s.included_km, 0) * s.extra_km_gmd) / 5) * 5 from public.price_settings s;
$$;

-- One drop-off's part of the price of a trip. Drop-off 1: normal price.
create or replace function public.spectrum_trip_leg_fare(p_stop int, p_km numeric)
returns numeric language sql stable security definer set search_path = '' as $$
  select case when p_stop = 1 then public.spectrum_fare(p_km)
              else (select round((s.extra_stop_gmd + greatest(p_km, 0) * s.extra_km_gmd) / 5) * 5 from public.price_settings s) end;
$$;
create or replace function public.spectrum_trip_fare(p_legs numeric[])
returns numeric language sql stable set search_path = '' as $$
  select sum(public.spectrum_trip_leg_fare(l.n::int, l.km)) from unnest(p_legs) with ordinality l(km, n);
$$;
create or replace function public.spectrum_second_try_price(p_km numeric)
returns numeric language sql stable set search_path = '' as $$
  select public.spectrum_fare(greatest(coalesce(p_km, 0), 0));
$$;
create or replace function public.spectrum_return_price(p_km numeric)
returns numeric language sql stable set search_path = '' as $$
  select case when p_km is null then null else public.spectrum_fare(p_km) end;
$$;
drop function if exists public.spectrum_trip_selftest();   -- a test with the old prices written in it
revoke all on function public.spectrum_trip_leg_fare(int, numeric) from public, anon, authenticated;
revoke all on function public.spectrum_trip_fare(numeric[]) from public, anon, authenticated;
revoke all on function public.spectrum_second_try_price(numeric) from public, anon, authenticated;
revoke all on function public.spectrum_return_price(numeric) from public, anon, authenticated;

-- What the app needs to show the price before booking.
create or replace function public.get_prices()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('base_gmd', s.base_gmd, 'included_km', s.included_km, 'extra_km_gmd', s.extra_km_gmd)
    from public.price_settings s;
$$;
revoke all on function public.get_prices() from public;
grant execute on function public.get_prices() to anon, authenticated;

-- 2. Account deletion requests ------------------------------------------------------------------------------
create table if not exists public.account_deletion_requests (
  user_id uuid primary key,                 -- no link to the account: this line stays as proof after the deletion
  requested_at timestamptz not null default now(),
  status text not null default 'open' check (status in ('open', 'done', 'kept')),   -- kept = the person changed their mind
  closed_at timestamptz,
  closed_by uuid
);
alter table public.account_deletion_requests enable row level security;
revoke all on public.account_deletion_requests from public, anon, authenticated;

-- Requests made before this file (they were only noted in the sign-in account).
insert into public.account_deletion_requests (user_id, requested_at)
select u.id, (u.raw_user_meta_data->>'deletion_requested_at')::timestamptz
  from auth.users u where u.raw_user_meta_data->>'deletion_requested_at' is not null
on conflict (user_id) do nothing;

create or replace function public.request_account_deletion()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  insert into public.account_deletion_requests (user_id) values (auth.uid())
  on conflict (user_id) do update set status = 'open', requested_at = now(), closed_at = null, closed_by = null
    where public.account_deletion_requests.status <> 'open';
end;
$$;
revoke all on function public.request_account_deletion() from public, anon;
grant execute on function public.request_account_deletion() to authenticated;

-- Why an account cannot be deleted yet (null = it can).
create or replace function public.spectrum_deletion_problem(p_user uuid)
returns text language plpgsql stable set search_path = '' as $$
declare v_n int; v_owes numeric;
begin
  if exists (select 1 from public.user_roles r where r.user_id = p_user and r.role in ('dispatcher', 'admin')) then
    return 'This is an account of the SmileYobu team. Remove the team role first.';
  end if;
  if exists (select 1 from public.riders r where r.user_id = p_user) then
    return 'This person is a rider. Settle cash and earnings first. Documents are kept for 12 months after the rider stops.';
  end if;
  select count(*) into v_n from public.deliveries d
   where d.customer_id = p_user and d.status not in ('delivered', 'cancelled', 'returned');
  if v_n > 0 then return format('%s delivery(ies) still open. Finish or cancel them first.', v_n); end if;
  select coalesce(sum(public.spectrum_sender_owes(d)), 0) into v_owes from public.deliveries d where d.customer_id = p_user;
  if v_owes > 0 then return format('Still owes D%s. Settle it first.', v_owes); end if;
  return null;
end;
$$;
revoke all on function public.spectrum_deletion_problem(uuid) from public, anon, authenticated;

create or replace function public.dispatch_deletion_requests()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  return jsonb_build_object(
    'open', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', q.user_id, 'requested_at', q.requested_at, 'days_left', 30 - (now()::date - q.requested_at::date),
        'name', p.full_name, 'phone', p.phone, 'email', u.email,
        'applied', exists (select 1 from public.rider_applications a where a.user_id = q.user_id),
        'deliveries', (select count(*) from public.deliveries d where d.customer_id = q.user_id),
        'problem', public.spectrum_deletion_problem(q.user_id)) order by q.requested_at)
      from public.account_deletion_requests q
      join auth.users u on u.id = q.user_id
      left join public.profiles p on p.id = q.user_id
     where q.status = 'open'), '[]'::jsonb),
    'done', (select count(*) from public.account_deletion_requests q where q.status = 'done'));
end;
$$;
revoke all on function public.dispatch_deletion_requests() from public, anon;
grant execute on function public.dispatch_deletion_requests() to authenticated;

-- The person wants to keep the account.
create or replace function public.dispatch_keep_account(p_user uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  update public.account_deletion_requests set status = 'kept', closed_at = now(), closed_by = auth.uid()
   where user_id = p_user and status = 'open';
  if not found then raise exception 'This request is already closed'; end if;
  update auth.users set raw_user_meta_data = raw_user_meta_data - 'deletion_requested_at' where id = p_user;
end;
$$;
revoke all on function public.dispatch_keep_account(uuid) from public, anon;
grant execute on function public.dispatch_keep_account(uuid) to authenticated;

-- Deletes the account for good (admin only, only after a request). Deliveries and payments stay as records without the account.
create or replace function public.dispatch_delete_account(p_user uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_problem text;
begin
  perform public.spectrum_require_admin();
  perform 1 from public.account_deletion_requests where user_id = p_user and status = 'open' for update;
  if not found then raise exception 'There is no open deletion request for this account'; end if;
  v_problem := public.spectrum_deletion_problem(p_user);
  if v_problem is not null then raise exception '%', v_problem; end if;
  update public.deliveries set rating_comment = null where customer_id = p_user and rating_comment is not null;
  delete from auth.users where id = p_user;   -- profile, saved places, language, phone notifications and rider application go with it
  if not found then raise exception 'The account was not found'; end if;
  update public.account_deletion_requests set status = 'done', closed_at = now(), closed_by = auth.uid() where user_id = p_user;
end;
$$;
revoke all on function public.dispatch_delete_account(uuid) from public, anon;
grant execute on function public.dispatch_delete_account(uuid) to authenticated;

-- Photos and documents of a rider application: an admin may remove them, only while there is a deletion request
-- and only when the person did not become a rider.
create or replace function public.spectrum_may_remove_files(p_folder text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.user_roles r where r.user_id = auth.uid() and r.role = 'admin')
     and exists (select 1 from public.account_deletion_requests q where q.user_id::text = p_folder and q.status = 'open')
     and not exists (select 1 from public.riders r where r.user_id::text = p_folder);
$$;
revoke all on function public.spectrum_may_remove_files(text) from public, anon;
grant execute on function public.spectrum_may_remove_files(text) to authenticated;
drop policy if exists "rider docs: remove after deletion request" on storage.objects;
create policy "rider docs: remove after deletion request" on storage.objects for delete to authenticated
  using (bucket_id in ('rider-documents', 'rider-photos') and public.spectrum_may_remove_files((storage.foldername(name))[1]));

commit;

notify pgrst, 'reload schema';

-- Check: expect 2 × OK.
select 'Prices: 1 km D80, 2 km D80, 3 km D100, 4 km D120, 6 km D160; 4 km + 2 km more D210' as "check",
       case when public.spectrum_fare(1) = 80 and public.spectrum_fare(2) = 80 and public.spectrum_fare(3) = 100 and public.spectrum_fare(4) = 120
             and public.spectrum_fare(6) = 160 and public.spectrum_trip_fare(array[4, 2]) = 210 and public.spectrum_second_try_price(1) = 80
            then 'OK' else 'PROBLEM (or the prices were changed in price_settings)' end as result
union all
select 'Account deletion requests', case when to_regprocedure('public.dispatch_deletion_requests()') is not null
       and to_regprocedure('public.dispatch_delete_account(uuid)') is not null then 'OK' else 'PROBLEM' end;
