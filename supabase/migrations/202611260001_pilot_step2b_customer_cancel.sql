-- SmileYobu pilot · Step 2b: a customer can cancel their own online booking.
-- Run once in the Supabase SQL Editor (Spectrum Delivery Dev). Safe to run again.
-- Adds one function. Nothing is deleted, so no "destructive" warning is expected.
--
-- Free cancellation until the parcel is collected (agreed rule). Any offer with a
-- rider is withdrawn and an accepting rider is freed for the next delivery.

begin;

create or replace function public.customer_cancel_delivery(p_delivery uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.deliveries;
begin
  if auth.uid() is null then
    raise exception 'Please sign in';
  end if;
  if coalesce(btrim(p_reason), '') = '' then
    raise exception 'Please choose a reason';
  end if;
  select * into v_d from public.deliveries
   where id = p_delivery and customer_id = auth.uid()
   for update;
  if not found then
    raise exception 'Delivery not found';
  end if;
  if v_d.status = 'cancelled' then
    return jsonb_build_object('ok', true, 'message', 'This delivery is already cancelled');
  end if;
  if v_d.status not in ('submitted', 'assigned', 'heading_to_pickup') then
    raise exception 'The parcel has already been collected, so this delivery can no longer be cancelled in the app. Please contact SmileYobu Dispatch';
  end if;
  update public.delivery_offers
     set status = 'withdrawn', decided_at = now(), rejection_reason = 'Customer cancelled'
   where delivery_id = p_delivery and status = 'pending';
  update public.delivery_offers
     set status = 'released', released_at = now()
   where delivery_id = p_delivery and status = 'accepted';
  update public.deliveries
     set status = 'cancelled', cancelled_at = now(), updated_at = now()
   where id = p_delivery;
  perform public.spectrum_log_event(p_delivery, 'cancelled_by_customer', v_d.status, 'cancelled',
    jsonb_build_object('reason', left(btrim(p_reason), 300)));
  return jsonb_build_object('ok', true, 'message', 'Delivery cancelled');
end;
$$;

revoke all on function public.customer_cancel_delivery(uuid, text) from public, anon;
grant execute on function public.customer_cancel_delivery(uuid, text) to authenticated;

commit;

-- Check: expect one row, "customer_cancel_delivery".
select p.proname
  from pg_proc p
  join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public' and p.proname = 'customer_cancel_delivery';
