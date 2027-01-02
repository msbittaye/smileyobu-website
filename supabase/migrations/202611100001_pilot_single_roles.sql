-- SmileYobu pilot · one role per account.
--   msbittaye@gmail.com     -> dispatcher only
--   msbittaye@live.com      -> rider only
--   hamzajohn1989@gmail.com -> customer only
-- Safe to run again. Only these three accounts are touched.

begin;

-- 1. Remove the old roles of these three accounts.
delete from public.user_roles
where user_id in (
  select id from auth.users
  where lower(email) in ('msbittaye@gmail.com', 'msbittaye@live.com', 'hamzajohn1989@gmail.com')
);

-- 2. Give each account its single role.
insert into public.user_roles (user_id, role, granted_at)
select u.id, r.role::public.app_role, now()
from auth.users u
join (values
  ('msbittaye@gmail.com',     'dispatcher'),
  ('msbittaye@live.com',      'rider'),
  ('hamzajohn1989@gmail.com', 'customer')
) as r(email, role) on lower(u.email) = r.email
on conflict do nothing;

-- 3. Only msbittaye@live.com stays an approved rider.
insert into public.riders (user_id, approved_at, created_at)
select u.id, now(), now()
from auth.users u
where lower(u.email) = 'msbittaye@live.com'
on conflict do nothing;

commit;

-- The other two accounts are no longer riders. (Kept separate so a delivery
-- that already points to a rider record can never block the role change.)
do $$
begin
  delete from public.riders
  where user_id in (select id from auth.users
                    where lower(email) in ('msbittaye@gmail.com', 'hamzajohn1989@gmail.com'));
exception when foreign_key_violation then
  raise notice 'A rider record is linked to a delivery and was kept; it no longer has the rider role.';
end $$;

-- Check: each email should show exactly one role.
select u.email,
       string_agg(ur.role::text, ', ') as roles,
       exists (select 1 from public.riders r where r.user_id = u.id) as rider_record
from auth.users u
left join public.user_roles ur on ur.user_id = u.id
where lower(u.email) in ('msbittaye@gmail.com', 'msbittaye@live.com', 'hamzajohn1989@gmail.com')
group by u.id, u.email
order by u.email;
