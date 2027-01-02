-- SmileYobu pilot · roles for the three test accounts.
-- Run AFTER each person has signed in to the app once. Safe to run again.

begin;

insert into public.user_roles (user_id, role, granted_at)
select u.id, r.role::public.app_role, now()
from auth.users u
join (values
  ('msbittaye@gmail.com',  'dispatcher'),
  ('msbittaye@gmail.com',  'rider'),
  ('msbittaye@gmail.com',  'customer'),
  ('msbittaye@live.com',   'rider'),
  ('msbittaye@live.com',   'customer'),
  ('hamzajohn1989@gmail.com', 'rider'),
  ('hamzajohn1989@gmail.com', 'customer')
) as r(email, role) on lower(u.email) = r.email
on conflict do nothing;

-- Approved riders.
insert into public.riders (user_id, approved_at, created_at)
select u.id, now(), now()
from auth.users u
where lower(u.email) in ('msbittaye@gmail.com', 'msbittaye@live.com', 'hamzajohn1989@gmail.com')
on conflict do nothing;

commit;

-- Check: each email with its roles. An email missing here has not signed in yet.
select u.email, string_agg(ur.role::text, ', ' order by ur.role::text) as roles,
       (select approved_at is not null from public.riders where user_id = u.id) as approved_rider
from auth.users u
left join public.user_roles ur on ur.user_id = u.id
where lower(u.email) in ('msbittaye@gmail.com', 'msbittaye@live.com', 'hamzajohn1989@gmail.com')
group by u.id, u.email
order by u.email;
