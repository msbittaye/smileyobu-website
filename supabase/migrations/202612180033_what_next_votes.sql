-- SmileYobu · SQL 033: "What should SmileYobu offer next?" – customers tick what they would use
-- (Taxi rides, Food from restaurants, Groceries, Something else + a note). No promises shown in the app.
-- Results: run the query at the bottom in the SQL Editor. Safe to run again.

begin;

create table if not exists public.service_interest (
  user_id uuid not null references auth.users(id) on delete cascade,
  service text not null check (service in ('taxi', 'food', 'groceries', 'other')),
  note text,
  created_at timestamptz not null default now(),
  primary key (user_id, service)
);
alter table public.service_interest enable row level security;
drop policy if exists service_interest_own on public.service_interest;
create policy service_interest_own on public.service_interest for select to authenticated using (user_id = auth.uid());

-- Saves the person's choices (replaces their earlier ones).
create or replace function public.customer_vote_services(p_services text[], p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  delete from public.service_interest where user_id = auth.uid();
  insert into public.service_interest (user_id, service, note)
  select auth.uid(), s, case when s = 'other' then nullif(left(btrim(coalesce(p_note, '')), 300), '') end
    from (select distinct unnest(coalesce(p_services, '{}')) s) x
   where s in ('taxi', 'food', 'groceries', 'other');
  return jsonb_build_object('ok', true, 'message', 'Thank you for telling us');
end;
$$;
revoke all on function public.customer_vote_services(text[], text) from public, anon;
grant execute on function public.customer_vote_services(text[], text) to authenticated;

commit;

-- Results (run any time):
select service, count(*) as people, max(created_at) as latest
  from public.service_interest group by service order by people desc;
