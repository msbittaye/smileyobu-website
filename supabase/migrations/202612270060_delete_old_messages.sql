-- SmileYobu SQL 060 (27 Dec 2026). Needs SQL 056. Safe to run again.
-- Deletes old messages automatically every night at 02:30, as the privacy policy promises:
--   * chat of a delivery:     12 months after the delivery ended or the last message (the later one)
--   * SmileYobu Support:      each message after 12 months
--   * reports about people:   12 months after they were closed
-- Kept longer: everything about a delivery with an open report, or that you mark as a dispute (see below).
-- Deliveries, payments and accounts are not touched.
begin;

-- For a dispute (insurance, police, court):  update public.deliveries set keep_messages = true where reference = 'SY-…';
-- When it is settled, the same line with false.
alter table public.deliveries add column if not exists keep_messages boolean not null default false;

create or replace function public.spectrum_delete_old_messages(p_only_count boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_limit timestamptz := now() - interval '12 months';
  v_deliveries uuid[];
  v_chat int; v_support int; v_reports int;
begin
  select coalesce(array_agg(d.id), '{}') into v_deliveries
    from public.deliveries d
   where not d.keep_messages
     and exists (select 1 from public.delivery_messages m where m.delivery_id = d.id)
     and not exists (select 1 from public.chat_reports r where r.delivery_id = d.id and r.status = 'open')
     -- greatest() ignores empty dates.
     and greatest(d.submitted_at, d.delivered_at, d.returned_at, d.cancelled_at,
                  (select max(m.created_at) from public.delivery_messages m where m.delivery_id = d.id)) < v_limit;
  select count(*) into v_chat from public.delivery_messages where delivery_id = any(v_deliveries);
  select count(*) into v_support from public.support_messages where created_at < v_limit;
  select count(*) into v_reports from public.chat_reports r
   where r.status = 'done' and greatest(r.created_at, r.closed_at) < v_limit
     and not exists (select 1 from public.deliveries d where d.id = r.delivery_id and d.keep_messages);
  if not p_only_count then
    delete from public.delivery_messages where delivery_id = any(v_deliveries);
    delete from public.support_messages where created_at < v_limit;
    delete from public.chat_reports r
     where r.status = 'done' and greatest(r.created_at, r.closed_at) < v_limit
       and not exists (select 1 from public.deliveries d where d.id = r.delivery_id and d.keep_messages);
  end if;
  return jsonb_build_object('chat', v_chat, 'support', v_support, 'reports', v_reports);
end;
$$;
revoke all on function public.spectrum_delete_old_messages(boolean) from public, anon, authenticated;

commit;

-- Every night at 02:30 Gambia time.
select cron.unschedule('smileyobu_old_messages') where exists (select 1 from cron.job where jobname = 'smileyobu_old_messages');
select cron.schedule('smileyobu_old_messages', '30 2 * * *', 'select public.spectrum_delete_old_messages()');

-- Check: nothing is deleted here, it only counts. Expect: OK, and 0 in the other lines (SmileYobu is not 12 months old yet).
select 'Every night at 02:30' as item, case when exists (select 1 from cron.job where jobname = 'smileyobu_old_messages' and schedule = '30 2 * * *')
       then 'OK' else 'PROBLEM' end as result
union all select 'Old chat messages now', public.spectrum_delete_old_messages(true)->>'chat'
union all select 'Old support messages now', public.spectrum_delete_old_messages(true)->>'support'
union all select 'Old reports now', public.spectrum_delete_old_messages(true)->>'reports';
