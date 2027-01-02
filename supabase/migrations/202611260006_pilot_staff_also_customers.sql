-- SmileYobu pilot · Let the rider and Dispatch test accounts also use the app as customers.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Adds the "customer" role; their rider / Dispatch roles stay. Nothing is deleted.
--
-- To give any other account an extra role later, copy the insert and change the email
-- and the role ('customer', 'rider' or 'dispatcher'). A rider also needs a row in
-- public.riders with approved_at set (see 202611100001_pilot_single_roles.sql).

begin;

insert into public.user_roles (user_id, role, granted_at)
select u.id, 'customer'::public.app_role, now()
  from auth.users u
 where lower(u.email) in ('msbittaye@live.com', 'msbittaye@gmail.com')
on conflict do nothing;

commit;

-- Check: each email and its roles.
select u.email, string_agg(ur.role::text, ', ' order by ur.role::text) as roles
  from auth.users u
  left join public.user_roles ur on ur.user_id = u.id
 where lower(u.email) in ('msbittaye@gmail.com', 'msbittaye@live.com', 'hamzajohn1989@gmail.com')
 group by u.email
 order by u.email;
