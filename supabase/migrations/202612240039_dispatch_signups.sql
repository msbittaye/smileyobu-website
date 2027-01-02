-- SmileYobu · SQL 039: "Sign-ups" screen in Dispatch.
-- Dispatch (and admin) can read the website's "Get notified" sign-ups and pre-launch rider applications,
-- with their statistics, and mark a rider as contacted. Nobody else can.
-- Needs SQL 037 and SQL 038 first. Run once in the SQL Editor. Safe to run again.

begin;

-- Everything the screen shows, in one call.
create or replace function public.dispatch_signups()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_launch jsonb; v_launch_areas jsonb; v_launch_list jsonb;
  v_riders jsonb; v_rider_areas jsonb; v_rider_list jsonb;
begin
  perform public.spectrum_require_dispatch();

  select jsonb_build_object(
           'total', count(*),
           'customers_only', count(*) filter (where wants_send and not wants_ride),
           'riders_only', count(*) filter (where wants_ride and not wants_send),
           'both', count(*) filter (where wants_send and wants_ride),
           'with_phone', count(*) filter (where phone is not null),
           'with_email', count(*) filter (where email is not null),
           'last_7_days', count(*) filter (where created_at > now() - interval '7 days'),
           'today', count(*) filter (where created_at::date = (now() at time zone 'Africa/Banjul')::date))
    into v_launch from public.launch_signups;
  select coalesce(jsonb_agg(jsonb_build_object('area', a, 'people', n) order by n desc, a), '[]')
    into v_launch_areas
    from (select coalesce(area, 'Not given') a, count(*) n from public.launch_signups group by 1) x;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'created_at', created_at, 'name', name, 'phone', phone, 'email', email,
           'send', wants_send, 'ride', wants_ride, 'area', area, 'area_typed', area_is_other)
           order by created_at desc), '[]')
    into v_launch_list from public.launch_signups;

  select jsonb_build_object(
           'total', count(*),
           'new', count(*) filter (where status = 'new'),
           'with_licence', count(*) filter (where licence = 'yes'),
           'own_bike', count(*) filter (where bike = 'own'),
           'family_bike', count(*) filter (where bike = 'access'),
           'need_bike', count(*) filter (where bike = 'need'),
           'ready', count(*) filter (where licence = 'yes' and bike in ('own','access')
                                     and phones && array['android','iphone']),
           'smartphone', count(*) filter (where phones && array['android','iphone']),
           'maps_often', count(*) filter (where maps = 'often'),
           'full_time', count(*) filter (where availability = 'full'),
           'part_time', count(*) filter (where availability = 'part'),
           'weekends', count(*) filter (where availability = 'weekends'),
           'non_gambian', count(*) filter (where nationality = 'non_gambian'),
           'whatsapp', count(*) filter (where whatsapp <> 'none'),
           'last_7_days', count(*) filter (where created_at > now() - interval '7 days'))
    into v_riders from public.rider_interest;
  select coalesce(jsonb_agg(jsonb_build_object('area', area, 'riders', n, 'with_bike', b) order by n desc, area), '[]')
    into v_rider_areas
    from (select area, count(*) n, count(*) filter (where bike in ('own','access')) b
            from public.rider_interest group by area) x;
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'created_at', created_at, 'name', name, 'phone', phone, 'phone2', phone2,
           'whatsapp', case whatsapp when 'phone1' then phone when 'phone2' then phone2
                                     when 'both' then phone when 'other' then whatsapp_number end,
           'email', email, 'area', area, 'nationality', nationality, 'docs', docs, 'licence', licence,
           'bike', bike, 'bike_papers', bike_papers, 'experience', experience, 'deliveries', deliveries,
           'phones', phones, 'maps', maps, 'availability', availability, 'times', times, 'note', note,
           'status', status, 'contacted_at', contacted_at, 'admin_note', admin_note)
           order by created_at desc), '[]')
    into v_rider_list from public.rider_interest;

  return jsonb_build_object(
    'launch', v_launch || jsonb_build_object('areas', v_launch_areas, 'list', v_launch_list),
    'riders', v_riders || jsonb_build_object('areas', v_rider_areas, 'list', v_rider_list));
end;
$$;
revoke all on function public.dispatch_signups() from public, anon;
grant execute on function public.dispatch_signups() to authenticated;

-- Dispatch marks a rider applicant: new | contacted | met | invited | not_now, with a note.
create or replace function public.dispatch_rider_interest_update(p_id bigint, p_status text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform public.spectrum_require_dispatch();
  if p_status not in ('new', 'contacted', 'met', 'invited', 'not_now') then
    raise exception 'Choose a status';
  end if;
  update public.rider_interest
     set status = p_status,
         contacted_at = case when p_status = 'new' then null else coalesce(contacted_at, now()) end,
         admin_note = nullif(left(btrim(coalesce(p_note, '')), 500), ''),
         updated_at = now()
   where id = p_id;
  if not found then raise exception 'Application not found'; end if;
  return jsonb_build_object('ok', true);
end;
$$;
revoke all on function public.dispatch_rider_interest_update(bigint, text, text) from public, anon;
grant execute on function public.dispatch_rider_interest_update(bigint, text, text) to authenticated;

commit;

notify pgrst, 'reload schema';
