-- SmileYobu SQL 75 (30 Dec 2026). Needs SQL 74. Safe to run again.
-- Dispatch sees the photo of every rider, and next to the rider that a new photo or document waits.
begin;
do $$
declare
  v text := replace(pg_get_functiondef('public.dispatch_board()'::regprocedure), chr(13), '');
  v_from text := '''user_id'', rd.user_id, ''vehicle'', rd.vehicle,';
  v_to text := '''user_id'', rd.user_id, ''photo_url'', rd.photo_url, ''documents_waiting'', (select count(*) from public.rider_documents w where w.rider_id = rd.user_id and w.status = ''pending''), ''vehicle'', rd.vehicle,';
begin
  if position(v_to in v) > 0 then return; end if;              -- already done
  if position(v_from in v) = 0 then raise exception 'SQL 75: part not found in dispatch_board'; end if;
  execute replace(v, v_from, v_to);
end $$;
commit;
notify pgrst, 'reload schema';

-- Check: expect OK. The second line is only information.
select 'Dispatch sees photos and requests' as "check", case when pg_get_functiondef('public.dispatch_board()'::regprocedure) like '%documents_waiting%' then 'OK' else 'PROBLEM' end as result
union all select 'Requests of riders waiting now', (select count(*) from public.rider_documents where status = 'pending')::text;
