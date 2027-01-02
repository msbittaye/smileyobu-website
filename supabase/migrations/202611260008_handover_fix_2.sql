-- SmileYobu pilot · Fix 2 for "Post-handover financial change would create an outstanding balance".
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
--
-- Why: an old rule from the first schema fires when a money column (such as final_paid_gmd)
-- is written in the same step as "delivered", and then looks for payments in old finance
-- tables the app does not use.
--
-- What this does:
--   1. "Parcel delivered" no longer writes any money column (the amount paid is already
--      recorded when the cash or payment is confirmed).
--   2. Saves and switches OFF (does not delete) every trigger whose rule contains this
--      message, with a wider search than before.
--   3. Lists every trigger on the deliveries table, so we can see what is still active.
-- Nothing is deleted, so no "destructive" warning is expected.

begin;

create or replace function public.rider_advance(p_delivery uuid, p_to text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := public.spectrum_require_rider();
  v_o public.delivery_offers;
  v_d public.deliveries;
  v_timing text;
  v_expected text;
begin
  select * into v_o from public.delivery_offers
   where delivery_id = p_delivery and rider_id = v_uid and status = 'accepted'
   for update;
  if not found then
    raise exception 'This delivery is no longer yours. Please contact Dispatch';
  end if;
  select * into v_d from public.deliveries where id = p_delivery for update;
  v_timing := public.spectrum_timing(v_d.payment_timing_preference);

  v_expected := case v_d.status::text
    when 'assigned' then 'heading_to_pickup'
    when 'heading_to_pickup' then 'collected'
    when 'collected' then 'on_the_way'
    when 'on_the_way' then 'delivered'
    else null end;
  if v_expected is null or p_to is distinct from v_expected then
    return jsonb_build_object('ok', false, 'message', 'This step is not possible now. Please refresh',
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;

  if p_to = 'collected' and v_timing in ('Pay now', 'Pay at pickup') and v_d.payment_status <> 'paid' then
    return jsonb_build_object('ok', false, 'message',
      case when v_d.payment_method_preference = 'Cash'
        then 'Collect the cash and tap "Confirm cash received" before taking the parcel'
        else 'The payment has not been confirmed yet. Do not collect the parcel until it shows as paid' end,
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;
  if p_to = 'delivered' and v_d.payment_status <> 'paid' then
    return jsonb_build_object('ok', false, 'message',
      case when v_d.payment_method_preference = 'Cash'
        then 'Collect the cash and tap "Confirm cash received" before handing over the parcel'
        else 'The payment has not been confirmed yet. Do not hand over the parcel until it shows as paid' end,
      'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
  end if;

  update public.deliveries
     set status = p_to::public.delivery_status,
         heading_at = case when p_to = 'heading_to_pickup' then now() else heading_at end,
         collected_at = case when p_to = 'collected' then now() else collected_at end,
         delivery_started_at = case when p_to = 'on_the_way' then now() else delivery_started_at end,
         delivered_at = case when p_to = 'delivered' then now() else delivered_at end,
         updated_at = now()
   where id = p_delivery;
  if p_to = 'delivered' then
    -- The rider is free for the next delivery.
    update public.delivery_offers set status = 'completed', completed_at = now() where id = v_o.id;
  end if;
  perform public.spectrum_log_event(p_delivery, 'stage', v_d.status, p_to::public.delivery_status,
    jsonb_build_object('rider_id', v_uid));
  perform public.spectrum_dispatch_tick();
  return jsonb_build_object('ok', true, 'message', case p_to
      when 'heading_to_pickup' then 'On your way to the pickup'
      when 'collected' then 'Parcel collected'
      when 'on_the_way' then 'On your way to the recipient'
      else 'Delivered. Well done!' end,
    'delivery', public.spectrum_rider_delivery_json(p_delivery, v_o.id));
end;
$$;

revoke all on function public.rider_advance(uuid, text) from public, anon;
grant execute on function public.rider_advance(uuid, text) to authenticated;

create table if not exists public.spectrum_backups (
  id bigint generated always as identity primary key,
  name text not null,
  definition text not null,
  saved_at timestamptz not null default now()
);
alter table public.spectrum_backups enable row level security;
revoke all on table public.spectrum_backups from anon, authenticated;

do $$
declare
  f record;
  t record;
begin
  for f in
    select p.oid, p.proname, pg_get_functiondef(p.oid) as def
      from pg_proc p
      join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.prokind = 'f'
       and (p.prosrc ilike '%outstanding balance%' or p.prosrc ilike '%post-handover%')
  loop
    insert into public.spectrum_backups (name, definition)
    select f.proname || ' (before 26 Nov 2026)', f.def
     where not exists (select 1 from public.spectrum_backups b where b.name = f.proname || ' (before 26 Nov 2026)');
    for t in
      select tg.tgname, c.relname
        from pg_trigger tg
        join pg_class c on c.oid = tg.tgrelid
        join pg_namespace n2 on n2.oid = c.relnamespace
       where tg.tgfoid = f.oid and n2.nspname = 'public' and tg.tgenabled <> 'D'
    loop
      execute format('alter table public.%I disable trigger %I', t.relname, t.tgname);
    end loop;
  end loop;
end $$;

commit;

-- Check: every trigger on deliveries, the rule it runs, and whether it is ON.
-- "mentions_balance" = true marks the old money rule; it should say "switched off".
select tg.tgname as trig,
       p.proname as rule,
       case tg.tgenabled when 'D' then 'switched off' else 'ON' end as state,
       (p.prosrc ilike '%outstanding balance%' or p.prosrc ilike '%post-handover%') as mentions_balance
  from pg_trigger tg
  join pg_class c on c.oid = tg.tgrelid
  join pg_proc p on p.oid = tg.tgfoid
 where c.relname = 'deliveries' and not tg.tgisinternal
 order by tg.tgname;
