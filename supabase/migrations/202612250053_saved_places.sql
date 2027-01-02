-- SmileYobu · SQL 053: saved places (Home, Work, Shop …) belong to the customer's account (owner, 25 Dec 2026).
-- Run once in the SQL Editor. Safe to run again: saved places are kept. Nothing else changes.
-- Only the person can read or change their own places, through these functions. Deleted together with the account.

begin;

create table if not exists public.saved_places (
  user_id uuid not null references auth.users(id) on delete cascade,
  id text not null check (length(id) between 1 and 40),
  label text not null check (length(btrim(label)) between 1 and 40),
  lat double precision not null check (lat between -90 and 90),
  lng double precision not null check (lng between -180 and 180),
  landmarks text not null default '',
  place_name text not null default '',
  updated_at timestamptz not null default now(),
  primary key (user_id, id)
);
alter table public.saved_places enable row level security;   -- no policies: only through the functions below
revoke all on public.saved_places from public, anon, authenticated;

-- My places, the newest first.
create or replace function public.my_places()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'label', s.label, 'lat', s.lat, 'lng', s.lng,
      'landmarks', s.landmarks, 'placeName', s.place_name) order by s.updated_at desc, s.id)
    from public.saved_places s where s.user_id = auth.uid()), '[]'::jsonb);
end;
$$;

-- Adds or changes one place. There is one "Home" and one "Work".
create or replace function public.save_my_place(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_id text := btrim(coalesce(p->>'id', ''));
  v_label text := left(btrim(coalesce(p->>'label', '')), 40);
begin
  if v_uid is null then raise exception 'Please sign in'; end if;
  if v_id = '' or length(v_id) > 40 or v_label = '' or jsonb_typeof(p->'lat') is distinct from 'number'
     or jsonb_typeof(p->'lng') is distinct from 'number' then
    raise exception 'This place is not complete';
  end if;
  perform pg_advisory_xact_lock(hashtext('saved_places' || v_uid::text));
  if v_label in ('Home', 'Work') then
    delete from public.saved_places where user_id = v_uid and label = v_label and id <> v_id;
  end if;
  -- The app allows 10; a little more here, so that two phones never block each other.
  if (select count(*) from public.saved_places where user_id = v_uid and id <> v_id) >= 30 then
    raise exception 'You have too many saved places. Delete one first';
  end if;
  insert into public.saved_places (user_id, id, label, lat, lng, landmarks, place_name)
  values (v_uid, v_id, v_label, (p->>'lat')::double precision, (p->>'lng')::double precision,
          left(btrim(coalesce(p->>'landmarks', '')), 300), left(btrim(coalesce(p->>'placeName', '')), 200))
  on conflict (user_id, id) do update set label = excluded.label, lat = excluded.lat, lng = excluded.lng,
    landmarks = excluded.landmarks, place_name = excluded.place_name, updated_at = now();
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.delete_my_place(p_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Please sign in'; end if;
  delete from public.saved_places where user_id = auth.uid() and id = p_id;
  return jsonb_build_object('ok', true);
end;
$$;

revoke all on function public.my_places() from public, anon;
revoke all on function public.save_my_place(jsonb) from public, anon;
revoke all on function public.delete_my_place(text) from public, anon;
grant execute on function public.my_places() to authenticated;
grant execute on function public.save_my_place(jsonb) to authenticated;
grant execute on function public.delete_my_place(text) to authenticated;

commit;

select 'SQL 053 saved places' as "check", case when to_regprocedure('public.my_places()') is not null
  and to_regprocedure('public.save_my_place(jsonb)') is not null and to_regprocedure('public.delete_my_place(text)') is not null
  and (select relrowsecurity from pg_class where oid = 'public.saved_places'::regclass)
  and not has_table_privilege('authenticated', 'public.saved_places', 'select') then 'OK' else 'PROBLEM' end as result;
